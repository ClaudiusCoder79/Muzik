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

/// Fetches a podcast's feed. It's saved to a file first, so even a very large feed never has
/// to fit in the phone's memory, and nothing is waited for for longer than three minutes.
enum FeedLoader {
    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 30
        settings.timeoutIntervalForResource = 180
        return URLSession(configuration: settings)
    }()

    /// Nil if the address isn't a podcast feed. Throws if it couldn't be fetched.
    static func load(_ url: URL, address: String) async throws -> Podcast? {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Muzik/1.5 (iPhone podcast player)", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw URLError(.badServerResponse) }
        // A real feed is a few megabytes. Anything enormous is something else.
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= 80_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
        return await Task.detached { () -> Podcast? in
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
            return FeedReader.read(data, address: address)
        }.value
    }
}

/// Reads a podcast's RSS feed. However long the feed is, only a set amount of work is done
/// for each episode and only the newest episodes are kept.
final class FeedReader: NSObject, XMLParserDelegate {
    private let address: String
    private var path: [String] = []
    private var text = ""
    private var channel: [String: String] = [:]
    private var item: [String: String] = [:]
    private var episodes: [Episode] = []
    private var itemCount = 0
    /// Reading stops here, however long the feed is. What's been read by then is kept.
    private let deadline = Date().addingTimeInterval(60)

    /// The most text kept from one part of the feed, in bytes.
    private static let textLimit = 100_000
    private static let notesLimit = 20_000
    private static let keptEpisodes = 500

    private init(address: String) { self.address = address }

    /// Nil if this isn't a podcast feed.
    static func read(_ data: Data, address: String) -> Podcast? {
        let reader = FeedReader(address: address)
        // An empty line before the start makes the parser refuse the whole feed.
        let start = data.firstIndex { ![9, 10, 13, 32].contains($0) } ?? data.endIndex
        let parser = XMLParser(data: start == data.startIndex ? data : data.subdata(in: start..<data.endIndex))
        parser.delegate = reader
        // Never let a feed pull in other files or addresses.
        parser.shouldResolveExternalEntities = false
        // A small mistake late in a feed shouldn't lose the episodes already read.
        _ = parser.parse()
        guard let title = reader.channel["title"], !reader.episodes.isEmpty else { return nil }

        return Podcast(id: address, title: title, author: reader.channel["itunes:author"] ?? "",
                       about: plainText(reader.channel["description"] ?? reader.channel["itunes:summary"] ?? ""),
                       artworkURL: reader.channel["artwork"], artwork: nil, followedAt: Date(),
                       episodes: newest(reader.episodes))
    }

    /// The newest episodes, newest first, each only once.
    private static func newest(_ episodes: [Episode]) -> [Episode] {
        var seen = Set<String>()
        let sorted = episodes
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return Array(sorted.prefix(keptEpisodes))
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

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if text.utf8.count < Self.textLimit { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        if text.utf8.count < Self.textLimit { text += String(decoding: block.prefix(Self.textLimit), as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if path.last == name { path.removeLast() }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""

        if name == "item" {
            // Text made along the way is cleared out after every episode, not at the end of the feed.
            autoreleasepool { finishItem() }
            itemCount += 1
            // Far more than any real podcast has. Stop here and keep what's been read.
            if itemCount >= 30_000 || Date() > deadline { parser.abortParsing() }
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
        let notes = Self.shortened(item["content:encoded"] ?? item["description"] ?? item["itunes:summary"] ?? "")
        episodes.append(Episode(
            id: "podcast:" + address + "|" + (item["guid"] ?? audio),
            title: item["title"] ?? "Untitled episode",
            date: Self.date(item["pubDate"] ?? ""),
            duration: Self.seconds(item["itunes:duration"] ?? ""),
            audio: audio,
            notes: Self.plainText(notes),
            isVideo: isVideo
        ))
        // A long-running podcast can list thousands of episodes. The old ones are dropped as it goes.
        if episodes.count >= Self.keptEpisodes * 3 { episodes = Self.newest(episodes) }
    }

    /// Episode notes can be whole web pages. The start is enough.
    private static func shortened(_ html: String) -> String {
        guard html.utf8.count > notesLimit else { return html }
        var short = String(decoding: html.utf8.prefix(notesLimit), as: UTF8.self)
        // Don't leave half a tag at the end.
        if let open = short.lastIndex(of: "<"), !short[open...].contains(">") { short = String(short[..<open]) }
        return short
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
