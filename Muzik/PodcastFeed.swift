import Foundation

struct Episode: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let date: Date?
    let duration: Double
    let audio: String
    let notes: String
    var isVideo: Bool? = nil
}

struct Podcast: Codable, Identifiable, Hashable, Sendable {
    /// The address of the podcast's feed.
    let id: String
    var title: String
    var author: String
    var about: String
    var artworkURL: String?
    var artwork: String?
    var followedAt: Date
    /// Newest first.
    var episodes: [Episode]

    /// The form the player understands.
    func track(_ episode: Episode) -> Track {
        Track(id: episode.id, size: 0, modified: 0, title: episode.title, artist: title,
              albumArtist: "", album: "", trackNumber: 0, discNumber: 0,
              duration: episode.duration, artwork: artwork, isBook: false, streamURL: episode.audio,
              isVideo: episode.isVideo)
    }
}

/// Finds podcast addresses in a file: an OPML export from another podcast app,
/// or a plain list with one address on each line.
final class PodcastListReader: NSObject, XMLParserDelegate {
    struct Entry: Sendable {
        let address: String
        let title: String
    }

    private var found: [Entry] = []

    static func entries(in data: Data) -> [Entry] {
        let reader = PodcastListReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        let isWhole = parser.parse()
        var entries = reader.found

        if !isWhole {
            let text = String(decoding: data, as: UTF8.self)
            let isXML = text.range(of: "<outline", options: .caseInsensitive) != nil
            // A mistake in the file stops the reader there, so pick out the rest by hand.
            let addresses = isXML ? quotedAddresses(in: text)
                : text.components(separatedBy: CharacterSet(charactersIn: " ,;\"\t\r\n"))
            entries += addresses.map { Entry(address: $0, title: "") }
        }
        var seen = Set<String>()
        return entries.compactMap { entry in
            let address = webAddress(entry.address)
            guard isWebAddress(address), seen.insert(address).inserted else { return nil }
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return Entry(address: address, title: title.isEmpty ? URL(string: address)?.host() ?? address : title)
        }
    }

    /// Everything written as xmlUrl="…"
    private static func quotedAddresses(in text: String) -> [String] {
        guard let pattern = try? NSRegularExpression(pattern: "xmlurl\\s*=\\s*[\"']([^\"']+)[\"']",
                                                     options: .caseInsensitive) else { return [] }
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { text[$0].replacingOccurrences(of: "&amp;", with: "&") }
        }
    }

    /// Some apps write feed:// or pcast:// in place of http://
    private static func webAddress(_ text: String) -> String {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = address.lowercased()
        for start in ["feed://", "pcast://", "itpc://"] where lower.hasPrefix(start) {
            return "http://" + address.dropFirst(start.count)
        }
        if lower.hasPrefix("feed:http") { return String(address.dropFirst(5)) }
        return address
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard name.lowercased() == "outline" else { return }
        var values: [String: String] = [:]
        for (key, value) in attributes { values[key.lowercased()] = value }
        if let address = values["xmlurl"] {
            found.append(Entry(address: address, title: values["text"] ?? values["title"] ?? ""))
        }
    }
}

/// Reads a podcast's RSS feed.
final class FeedReader: NSObject, XMLParserDelegate {
    private let address: String
    private var path: [String] = []
    private var text = ""
    private var channel: [String: String] = [:]
    private var item: [String: String] = [:]
    private var episodes: [Episode] = []

    private init(address: String) { self.address = address }

    /// Nil if this isn't a podcast feed.
    static func read(_ data: Data, address: String) -> Podcast? {
        let reader = FeedReader(address: address)
        // An empty line before the start makes the parser refuse the whole feed.
        let parser = XMLParser(data: Data(data.drop { [9, 10, 13, 32].contains($0) }))
        parser.delegate = reader
        // Never let a feed pull in other files or addresses.
        parser.shouldResolveExternalEntities = false
        // A small mistake late in a feed shouldn't lose the episodes already read.
        _ = parser.parse()
        guard let title = reader.channel["title"], !reader.episodes.isEmpty else { return nil }

        var seen = Set<String>()
        let episodes = reader.episodes
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return Podcast(id: address, title: title, author: reader.channel["itunes:author"] ?? "",
                       about: plainText(reader.channel["description"] ?? reader.channel["itunes:summary"] ?? ""),
                       artworkURL: reader.channel["artwork"], artwork: nil, followedAt: Date(),
                       episodes: Array(episodes.prefix(500)))
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        let parent = path.last
        path.append(name)
        text = ""
        if name == "item" {
            item = [:]
        } else if name == "enclosure", parent == "item" {
            let type = attributes["type"] ?? ""
            let address = attributes["url"] ?? ""
            let ending = URL(string: address)?.pathExtension.lowercased() ?? ""
            if type.hasPrefix("video") || (!type.hasPrefix("audio") && ["mp4", "m4v", "mov"].contains(ending)) {
                if item["video"] == nil { item["video"] = address }
            } else if item["audio"] == nil, !type.hasPrefix("image") {
                item["audio"] = address
            }
        } else if name == "itunes:image", parent == "channel" {
            channel["artwork"] = attributes["href"]
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        text += String(decoding: block, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if path.last == name { path.removeLast() }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""

        if name == "item" {
            finishItem()
        } else if path.last == "item", !value.isEmpty {
            item[name] = value
        } else if path.last == "channel", !value.isEmpty {
            channel[name] = value
        } else if name == "url", path.last == "image", channel["artwork"] == nil, !value.isEmpty {
            channel["artwork"] = value
        }
    }

    private func finishItem() {
        // If an episode comes as both, the video is the one to keep.
        let isVideo = item["video"] != nil
        guard let audio = (item["video"] ?? item["audio"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: audio), url.scheme?.hasPrefix("http") == true else { return }
        let notes = item["content:encoded"] ?? item["description"] ?? item["itunes:summary"] ?? ""
        episodes.append(Episode(
            id: "podcast:" + address + "|" + (item["guid"] ?? audio),
            title: item["title"] ?? "Untitled episode",
            date: Self.date(item["pubDate"] ?? ""),
            duration: Self.seconds(item["itunes:duration"] ?? ""),
            audio: audio,
            notes: Self.plainText(notes),
            isVideo: isVideo
        ))
    }

    // MARK: Reading values

    private static let dateReaders: [DateFormatter] = [
        "EEE, d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss zzz", "d MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm Z", "yyyy-MM-dd'T'HH:mm:ssZ"
    ].map { format in
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.dateFormat = format
        return reader
    }

    private static func date(_ value: String) -> Date? {
        for reader in dateReaders {
            if let date = reader.date(from: value) { return date }
        }
        return nil
    }

    /// "3600", "60:00" and "1:00:00" are all one hour.
    private static func seconds(_ value: String) -> Double {
        value.split(separator: ":").reduce(0) { total, part in total * 60 + (Double(part) ?? 0) }
    }

    /// Turns web page text into plain text.
    private static func plainText(_ html: String) -> String {
        var result = html
        let steps: [(String, String)] = [
            ("(?is)<(script|style)[^>]*>.*?</\\1>", ""),
            ("(?i)<br\\s*/?>", "\n"),
            ("(?i)</(p|div|h[1-6]|ul|ol)>", "\n\n"),
            ("(?i)<li[^>]*>", "\n• "),
            ("<[^>]+>", ""),
            ("&nbsp;|&#160;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;|&#34;", "\""),
            ("&#39;|&apos;|&rsquo;|&#8217;", "'"), ("&ndash;|&#8211;", "–"), ("&amp;", "&"),
            ("[ \\t]+", " "), (" ?\\n ?", "\n"), ("\\n{3,}", "\n\n")
        ]
        for (pattern, replacement) in steps {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return String(result.trimmingCharacters(in: .whitespacesAndNewlines).prefix(6000))
    }
}
