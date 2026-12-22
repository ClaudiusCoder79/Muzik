import Foundation

enum ArtworkKind: Sendable { case album, song, book }

struct CoverCandidate: Identifiable, Sendable {
    let title: String
    let artist: String
    let thumbnail: URL
    let full: URL
    var id: URL { full }
}

/// Finds covers in free, open collections:
/// MusicBrainz and the Cover Art Archive for music, Open Library for books.
enum ArtworkSearch {
    /// The cover for an exact enough match, or nil. Throws if offline or the service is busy.
    static func best(_ kind: ArtworkKind, title: String, artist: String) async throws -> Data? {
        let matches = try await search(kind, title: title, artist: artist).filter {
            isSame($0.title, title) && isSame($0.artist, artist)
        }
        for match in matches.prefix(3) {
            if let data = try await fetch(match.full) { return data }
        }
        return nil
    }

    static func search(_ kind: ArtworkKind, title: String, artist: String) async throws -> [CoverCandidate] {
        let title = words(title), artist = words(artist)
        guard !title.isEmpty else { return [] }
        switch kind {
        case .album: return try await searchAlbums(title, artist)
        case .song: return try await searchSongs(title, artist)
        case .book: return try await searchBooks(title, artist)
        }
    }

    /// Downloads a page or picture. Nil means it doesn't exist.
    static func fetch(_ url: URL) async throws -> Data? {
        // These free services ask for no more than about one request a second.
        try await Task.sleep(for: .seconds(1.1))
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Muzik/1.1 ( https://github.com/ClaudiusCoder79/Muzik )", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard (200..<300).contains(code) else { throw URLError(.badServerResponse) }
        return data
    }

    // MARK: Music

    private struct Credit: Decodable { let name: String }

    private struct ReleaseGroup: Decodable {
        let id: String
        let title: String
        let credits: [Credit]?
        enum CodingKeys: String, CodingKey {
            case id, title
            case credits = "artist-credit"
        }
    }

    private struct AlbumResults: Decodable {
        let groups: [ReleaseGroup]
        enum CodingKeys: String, CodingKey { case groups = "release-groups" }
    }

    private struct Release: Decodable {
        let group: ReleaseGroup?
        enum CodingKeys: String, CodingKey { case group = "release-group" }
    }

    private struct Recording: Decodable {
        let title: String
        let credits: [Credit]?
        let releases: [Release]?
        enum CodingKeys: String, CodingKey {
            case title, releases
            case credits = "artist-credit"
        }
    }

    private struct SongResults: Decodable { let recordings: [Recording] }

    private static func searchAlbums(_ title: String, _ artist: String) async throws -> [CoverCandidate] {
        var query = "releasegroup:(\(title))"
        if !artist.isEmpty { query += " AND artist:(\(artist))" }
        guard let data = try await musicBrainz("release-group", query) else { return [] }
        return try JSONDecoder().decode(AlbumResults.self, from: data).groups.compactMap { group in
            cover(group.id, title: group.title, credits: group.credits)
        }
    }

    private static func searchSongs(_ title: String, _ artist: String) async throws -> [CoverCandidate] {
        var query = "recording:(\(title))"
        if !artist.isEmpty { query += " AND artist:(\(artist))" }
        guard let data = try await musicBrainz("recording", query) else { return [] }
        var seen = Set<String>()
        var found: [CoverCandidate] = []
        for recording in try JSONDecoder().decode(SongResults.self, from: data).recordings {
            for release in recording.releases ?? [] {
                guard let group = release.group, seen.insert(group.id).inserted,
                      let item = cover(group.id, title: recording.title, credits: recording.credits) else { continue }
                found.append(item)
            }
        }
        return Array(found.prefix(12))
    }

    private static func musicBrainz(_ type: String, _ query: String) async throws -> Data? {
        guard let url = address("https://musicbrainz.org/ws/2/\(type)/",
                                ["query": query, "fmt": "json", "limit": "12"]) else { return nil }
        return try await fetch(url)
    }

    private static func cover(_ id: String, title: String, credits: [Credit]?) -> CoverCandidate? {
        let base = "https://coverartarchive.org/release-group/\(id)/front-"
        guard let small = URL(string: base + "250"), let full = URL(string: base + "500") else { return nil }
        return CoverCandidate(title: title, artist: (credits ?? []).map(\.name).joined(separator: ", "),
                              thumbnail: small, full: full)
    }

    // MARK: Books

    private struct Book: Decodable {
        let title: String
        let authors: [String]?
        let cover: Int?
        enum CodingKeys: String, CodingKey {
            case title
            case authors = "author_name"
            case cover = "cover_i"
        }
    }

    private struct BookResults: Decodable { let docs: [Book] }

    private static func searchBooks(_ title: String, _ artist: String) async throws -> [CoverCandidate] {
        var parts = ["title": title, "limit": "12", "fields": "title,author_name,cover_i"]
        if !artist.isEmpty { parts["author"] = artist }
        guard let url = address("https://openlibrary.org/search.json", parts),
              let data = try await fetch(url) else { return [] }
        return try JSONDecoder().decode(BookResults.self, from: data).docs.compactMap { book in
            guard let cover = book.cover, cover > 0,
                  let small = URL(string: "https://covers.openlibrary.org/b/id/\(cover)-M.jpg"),
                  let full = URL(string: "https://covers.openlibrary.org/b/id/\(cover)-L.jpg") else { return nil }
            return CoverCandidate(title: book.title, artist: (book.authors ?? []).joined(separator: ", "),
                                  thumbnail: small, full: full)
        }
    }

    // MARK: Helpers

    private static func address(_ base: String, _ parts: [String: String]) -> URL? {
        var components = URLComponents(string: base)
        components?.queryItems = parts.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components?.url
    }

    /// Letters and numbers only, in lower case, without anything in brackets.
    private static func words(_ text: String) -> String {
        let withoutBrackets = text.replacingOccurrences(of: "[\\(\\[][^\\)\\]]*[\\)\\]]", with: " ",
                                                        options: .regularExpression)
        let source = withoutBrackets.contains(where: { $0.isLetter || $0.isNumber }) ? withoutBrackets : text
        return source.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }

    /// True if the names are equal, or one is the start of the other
    /// ("Arrival" and "Arrival Deluxe Edition").
    private static func isSame(_ first: String, _ second: String) -> Bool {
        let a = words(first).folding(options: .diacriticInsensitive, locale: nil)
        let b = words(second).folding(options: .diacriticInsensitive, locale: nil)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        return min(a.count, b.count) >= 4 && (a.hasPrefix(b + " ") || b.hasPrefix(a + " "))
    }
}
