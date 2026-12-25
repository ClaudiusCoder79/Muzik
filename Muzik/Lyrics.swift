import CryptoKit
import Foundation

struct Lyrics: Codable, Sendable {
    struct Line: Codable, Sendable {
        /// Seconds from the start of the song. Nil if the words have no times.
        let time: Double?
        let text: String
    }

    var lines: [Line] = []
    var isInstrumental = false

    var isTimed: Bool { lines.first?.time != nil }
}

/// The song to find words for.
struct LyricsRequest: Hashable, Sendable {
    let title: String
    let artist: String
    /// Zero if it isn't known, as on the radio.
    let duration: Double
}

/// Looks for words in LRCLIB, a free library that needs no account.
/// Only the title and artist are sent.
enum LyricsFinder {
    private struct Entry: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    /// Nil if the library doesn't have the song. Throws if it couldn't be reached.
    static func find(_ request: LyricsRequest) async throws -> Lyrics? {
        let file = savedFile(request)
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Lyrics.self, from: data) {
            return saved
        }
        // First exactly as written, then without "(Remastered)", "feat. somebody" and the like.
        var tries = [(request.title, request.artist)]
        let short = (shortTitle(request.title), firstArtist(request.artist))
        if short != tries[0] { tries.append(short) }

        for (title, artist) in tries where !title.isEmpty {
            let entries = try await search(title: title, artist: artist)
            guard let lyrics = best(entries, title: title, artist: artist, duration: request.duration) else { continue }
            if let data = try? JSONEncoder().encode(lyrics) { try? data.write(to: file, options: .atomic) }
            return lyrics
        }
        return nil
    }

    // MARK: Searching

    private static func search(title: String, artist: String) async throws -> [Entry] {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        var items = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: artist)) }
        components?.queryItems = items
        // A plus sign would be read as a space.
        let query = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components?.percentEncodedQuery = query
        guard let url = components?.url else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Muzik/2.1 (https://github.com/ClaudiusCoder79/Muzik)", forHTTPHeaderField: "User-Agent")

        var (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 503 {
            // The library is busy and asks for a second's wait.
            try await Task.sleep(for: .seconds(1.5))
            (data, response) = try await URLSession.shared.data(for: request)
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode([Entry].self, from: data)
    }

    private static func best(_ entries: [Entry], title: String, artist: String, duration: Double) -> Lyrics? {
        let same = entries.filter { entry in
            matches(entry.trackName ?? "", title) && (artist.isEmpty || matches(entry.artistName ?? "", artist))
        }
        func distance(_ entry: Entry) -> Double {
            guard duration > 0 else { return 0 }
            guard let length = entry.duration else { return 1000 }
            return abs(length - duration)
        }
        // The same title counts for more than one that only contains it.
        func rank(_ entry: Entry) -> Double {
            distance(entry) + (plain(entry.trackName ?? "") == plain(title) ? 0 : 2)
        }
        let sorted = same.sorted { rank($0) < rank($1) }

        // Times only fit a recording of the same length.
        if duration > 0 {
            for entry in sorted where distance(entry) <= 3 {
                let lines = timedLines(entry.syncedLyrics ?? "")
                if !lines.isEmpty { return Lyrics(lines: lines) }
            }
        }
        // With no artist to go by, the length is the only sign that it's the right song.
        let sure = artist.isEmpty ? sorted.filter { duration > 0 && distance($0) <= 3 } : sorted
        for entry in sure {
            var lines = (entry.plainLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: .newlines)
                .map { Lyrics.Line(time: nil, text: $0.trimmingCharacters(in: .whitespaces)) }
            if lines.allSatisfy({ $0.text.isEmpty }) {
                lines = timedLines(entry.syncedLyrics ?? "").map { Lyrics.Line(time: nil, text: $0.text) }
            }
            if !lines.isEmpty { return Lyrics(lines: lines) }
        }
        return sure.contains { $0.instrumental == true } ? Lyrics(isInstrumental: true) : nil
    }

    // MARK: Reading

    /// Reads lines like "[01:23.45] words". One line can have several times.
    private static func timedLines(_ text: String) -> [Lyrics.Line] {
        guard let stamp = try? NSRegularExpression(pattern: "\\[(\\d+):(\\d+(?:[.:]\\d+)?)\\]") else { return [] }
        var lines: [Lyrics.Line] = []
        for line in text.components(separatedBy: .newlines) {
            let all = NSRange(line.startIndex..., in: line)
            let found = stamp.matches(in: line, range: all)
            guard !found.isEmpty else { continue }
            let words = stamp.stringByReplacingMatches(in: line, range: all, withTemplate: "")
                .trimmingCharacters(in: .whitespaces)
            for match in found {
                guard let first = Range(match.range(at: 1), in: line), let second = Range(match.range(at: 2), in: line),
                      let minutes = Double(line[first]),
                      let seconds = Double(line[second].replacingOccurrences(of: ":", with: ".")) else { continue }
                lines.append(Lyrics.Line(time: minutes * 60 + seconds, text: words))
            }
        }
        guard lines.contains(where: { !$0.text.isEmpty }) else { return [] }
        return lines.sorted { ($0.time ?? 0) < ($1.time ?? 0) }
    }

    // MARK: Comparing names

    private static func matches(_ first: String, _ second: String) -> Bool {
        let a = plain(first), b = plain(second)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.contains(b) || b.contains(a)
    }

    /// Only the letters and numbers, without accents, so "Żółć" and "ZOLC" are the same.
    private static func plain(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "Ł", with: "l")
        return String(folded.filter { $0.isLetter || $0.isNumber })
    }

    private static func shortTitle(_ title: String) -> String {
        var short = title
        for pattern in ["\\s*[\\(\\[][^\\)\\]]*[\\)\\]]", "(?i)\\s+(feat|ft)\\.?\\s.*$",
                        "(?i)\\s+-\\s+[^-]*(remaster|live|version|edit|mix|mono|stereo)[^-]*$"] {
            short = short.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        short = short.trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? title : short
    }

    private static func firstArtist(_ artist: String) -> String {
        let short = artist.replacingOccurrences(of: "(?i)\\s*([,;&]|\\s(feat|ft|x|vs)\\.?\\s).*$", with: "",
                                                options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? artist : short
    }

    /// Words already found are kept, so they also show without the internet. iOS clears them if it needs the space.
    private static func savedFile(_ request: LyricsRequest) -> URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = "\(request.title)|\(request.artist)|\(Int(request.duration.rounded()))"
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(hash + ".json")
    }
}
