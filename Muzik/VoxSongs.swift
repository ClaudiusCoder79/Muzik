import Foundation

struct RadioSong: Hashable, Identifiable, Sendable {
    let title: String
    let artist: String
    let time: String?
    let image: URL?

    var name: String { artist.isEmpty ? title : artist + " - " + title }
    var id: String { name + "|" + (time ?? "") }
}

/// Reads VOX FM's public "what was played" page.
/// If the station changes that page, this finds nothing and the radio simply plays on.
struct VoxSongs: Sendable {
    var current: RadioSong?
    var recent: [RadioSong] = []

    static func load() async -> VoxSongs? {
        guard let url = URL(string: "https://www.voxfm.pl/co-bylo-grane/") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Muzik/1.8", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return read(String(decoding: data, as: UTF8.self))
    }

    /// Goes by the words on the page, not its layout, so small redesigns don't matter.
    static func read(_ page: String) -> VoxSongs {
        let html = page.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: "",
                                             options: .regularExpression)
        let text = html as NSString
        var songs = VoxSongs()

        // Each song ends with "Graliśmy o 19:07".
        var start = 0
        for match in matches("Graliśmy\\s+o(?:\\s|<[^>]*>)*(\\d{1,2}:\\d{2})", in: html) {
            let block = text.substring(with: NSRange(location: start, length: match.range.location - start))
            start = match.range.location + match.range.length
            if let found = song(in: block, time: text.substring(with: match.range(at: 1))) {
                songs.recent.append(found)
            }
        }

        if let label = matches("(?i)teraz\\s+gramy", in: html).first {
            let from = label.range.location + label.range.length
            let rest = text.substring(with: NSRange(location: from, length: min(3000, text.length - from)))
            // The box is a link, so it ends where the link does.
            let box = rest.components(separatedBy: "</a>")[0]
            let lines = box.replacingOccurrences(of: "<[^>]*>", with: "\n", options: .regularExpression)
                .components(separatedBy: "\n")
                .map(plain)
                .filter { !$0.isEmpty }
            if box.count < rest.count, lines.count == 2 {
                songs.current = RadioSong(title: lines[0], artist: lines[1], time: nil, image: nil)
            }
        }
        return songs
    }

    private static func song(in block: String, time: String) -> RadioSong? {
        guard let picture = matches("<img\\b[^>]*>", in: block).last else { return nil }
        let text = block as NSString
        let tag = text.substring(with: picture.range)
        let title = plain(first("\\balt\\s*=\\s*\"([^\"]*)\"", in: tag) ?? "")
        guard !title.isEmpty else { return nil }

        let after = text.substring(from: picture.range.location + picture.range.length)
        let artists = matches("(?is)<li\\b[^>]*>(.*?)</li>", in: after).map { match in
            plain((after as NSString).substring(with: match.range(at: 1))
                .replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression))
        }

        var image: URL?
        for name in ["data-src", "data-original", "src"] {
            guard var address = first("\\s\(name)\\s*=\\s*\"([^\"]+)\"", in: tag), !address.hasPrefix("data:") else { continue }
            address = plain(address)
            if address.hasPrefix("//") { address = "https:" + address }
            if address.hasPrefix("/") { address = "https://www.voxfm.pl" + address }
            image = URL(string: address)
            if image != nil { break }
        }
        return RadioSong(title: title, artist: artists.filter { !$0.isEmpty }.joined(separator: ", "),
                         time: time, image: image)
    }

    private static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        guard let match = matches(pattern, in: text).first else { return nil }
        return (text as NSString).substring(with: match.range(at: 1))
    }

    private static func plain(_ text: String) -> String {
        var result = text
        for (code, character) in [("&nbsp;", " "), ("&quot;", "\""), ("&#34;", "\""), ("&#39;", "'"), ("&#x27;", "'"),
                                  ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: code, with: character)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
