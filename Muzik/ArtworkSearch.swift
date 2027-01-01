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
        return try await firstCover(matches.prefix(3).map(\.full))
    }

    /// Tries each picture. One that won't load doesn't spoil the others.
    private static func firstCover(_ addresses: [URL]) async throws -> Data? {
        var problem: Error?
        for address in addresses {
            do {
                if let data = try await fetch(address) { return data }
            } catch {
                if isOffline(error) { throw error }
                problem = error
            }
        }
        if let problem { throw problem }
        return nil
    }

    /// True if the trouble is this device's connection, not the service or the album.
    static func isOffline(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        guard let code = (error as? URLError)?.code else { return false }
        return [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive, .cancelled].contains(code)
    }

    /// The cover for a book, using its tags, folder name and file name.
    static func bestForBook(title: String, artist: String, names: [String]) async throws -> Data? {
        for query in bookQueries(title: title, artist: artist, names: names) {
            let found = try await search(.book, title: query, artist: "")
            let ranked = found
                .compactMap { item in score(item, for: query).map { (item: item, score: $0) } }
                .sorted { $0.score > $1.score }
            if let data = try await firstCover(ranked.prefix(2).map(\.item.full)) { return data }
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
        guard isWebAddress(url.absoluteString) else { return nil }
        // These free services ask for no more than about one request a second.
        try await Task.sleep(for: .seconds(1.1))
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Muzik/1.1 ( https://github.com/ClaudiusCoder79/Muzik )", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Anything from 400 to 499 means asking again won't help, except "too slow" and "too many requests".
        if (400..<500).contains(code), code != 408, code != 429 { return nil }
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
        // One search over title and author copes with names in any order.
        let parts = ["q": artist.isEmpty ? title : title + " " + artist,
                     "limit": "20", "fields": "title,author_name,cover_i"]
        guard let url = address("https://openlibrary.org/search.json", parts),
              let data = try await fetch(url) else { return [] }
        return try JSONDecoder().decode(BookResults.self, from: data).docs.compactMap { book in
            guard let cover = book.cover, cover > 0,
                  let small = URL(string: "https://covers.openlibrary.org/b/id/\(cover)-M.jpg"),
                  let full = URL(string: "https://covers.openlibrary.org/b/id/\(cover)-L.jpg?default=false") else { return nil }
            return CoverCandidate(title: book.title, artist: (book.authors ?? []).joined(separator: ", "),
                                  thumbnail: small, full: full)
        }
    }

    /// What to search for, best guess first. "01 - Mróz_Kasacja (czyta K. Gosztyła)" becomes "mróz kasacja".
    private static func bookQueries(title: String, artist: String, names: [String]) -> [String] {
        var queries: [String] = []
        func add(_ text: String) {
            let query = words(text)
            if query.count >= 3, !queries.contains(query) { queries.append(query) }
        }
        if !artist.isEmpty { add(tidyName(title) + " " + artist) }
        for name in names {
            let tidy = tidyName(name)
            add(tidy)
            // "Author - Series 2 - Title": try without the part in the middle.
            let parts = tidy.components(separatedBy: " - ")
            if parts.count > 2, let first = parts.first, let last = parts.last { add(first + " " + last) }
            // Try without years and volume numbers.
            add(remove(#"\b((tom|vol|volume|book|księga|ksiega)\s*\d+|(19|20)\d\d)\b"#, from: tidy))
        }
        add(tidyName(title))
        return Array(queries.prefix(6))
    }

    /// Takes out track numbers, narrators, file types and similar extras.
    private static func tidyName(_ name: String) -> String {
        var text = name.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "–", with: "-")
        let extras = [
            #"[\(\[][^\)\]]*[\)\]]"#,
            #"\b(czyta|czytają|czytaja|lektor|read by|narrated by|narrator)\b.*$"#,
            #"\b(audiobook|audio book|unabridged|abridged|mp3|m4b|m4a|flac|\d+ ?kbps)\b"#,
            #"\b(cd|cz|część|czesc|part|disc|disk|rozdział|rozdzial|chapter)\s*\d+\b"#,
            #"^\s*\d{1,3}\s*[- ]\s*"#,
            #"(\s0\d{1,2}|\s-\s*\d{1,3})\s*$"#
        ]
        for pattern in extras { text = remove(pattern, from: text) }
        return text
    }

    private static func remove(_ pattern: String, from text: String) -> String {
        text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
    }

    /// How well a book fits the searched words, or nil if it's probably a different book.
    private static func score(_ item: CoverCandidate, for query: String) -> Double? {
        let wanted = wordSet(query), title = wordSet(item.title)
        let author = wordSet(item.artist).filter { $0.count >= 3 }
        guard !title.isEmpty else { return nil }

        let isMatch: Bool
        if author.isDisjoint(with: wanted) {
            // No author in the name, so be strict about the title.
            isMatch = wanted.count >= 3 ? wanted.isSubset(of: title) : (wanted.count == 2 && wanted == title)
        } else {
            let rest = wanted.subtracting(author)
            isMatch = !rest.isEmpty
                && (rest.isSubset(of: title) || (title.isSubset(of: wanted) && !title.isDisjoint(with: rest)))
        }
        guard isMatch else { return nil }
        return Double(title.intersection(wanted).count) - 0.1 * Double(title.subtracting(wanted).count)
    }

    private static func wordSet(_ text: String) -> Set<String> {
        Set(plain(text).split(separator: " ").map(String.init))
    }

    // MARK: Helpers

    /// Without accents, so "Bolesław" and "Boleslaw" are the same.
    private static func plain(_ text: String) -> String {
        words(text).folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "ł", with: "l")
    }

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
        let a = plain(first)
        let b = plain(second)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        return min(a.count, b.count) >= 4 && (a.hasPrefix(b + " ") || b.hasPrefix(a + " "))
    }
}
