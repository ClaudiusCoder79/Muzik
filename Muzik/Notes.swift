import Foundation

/// A piece of an episode's notes.
enum NotePiece: Equatable, Sendable {
    case text(String)
    case link(String, URL)
    /// A time in the episode, in seconds.
    case time(String, Double)
}

/// Podcast notes come as web pages. They're kept as plain text, with marks around the links.
enum Notes {
    private static let open: Character = "\u{E000}", middle: Character = "\u{E001}", close: Character = "\u{E002}"

    /// Turns web page text into text that `pieces` understands.
    static func clean(_ html: String, limit: Int = 12_000) -> String {
        var result = String(html.unicodeScalars.filter { !(0xE000...0xE002).contains($0.value) })
        let steps: [(String, String)] = [
            ("(?is)<!--.*?-->", ""),
            ("(?is)<(script|style)[^>]*>.*?</\\1>", ""),
            ("(?is)<a\\s[^>]*?href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>", "\(open)$1\(middle)$2\(close)"),
            ("(?i)<br\\s*/?>", "\n"),
            ("(?i)</(p|div|h[1-6]|ul|ol)>", "\n\n"),
            ("(?i)<li[^>]*>", "\n• "),
            ("<[^>]+>", "")
        ]
        for (pattern, replacement) in steps {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        result = letters(result)
        for (pattern, replacement) in [("[ \\t\\u00A0]+", " "), (" ?\\r?\\n ?", "\n"), ("\\n{3,}", "\n\n")] {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return String(result.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }

    /// The notes cut into text, links and times. Times past the end of the episode are ordinary text.
    static func pieces(_ notes: String, duration: Double = 0) -> [NotePiece] {
        var result: [NotePiece] = []
        var rest = Substring(notes)
        while let start = rest.firstIndex(of: open) {
            result += plain(String(rest[..<start]), duration)
            let inside = rest[rest.index(after: start)...]
            guard let split = inside.firstIndex(of: middle), let end = inside[split...].firstIndex(of: close) else {
                // The notes were cut off inside a link.
                return result
            }
            let address = inside[..<split].trimmingCharacters(in: .whitespacesAndNewlines)
            let name = inside[inside.index(after: split)..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                if let url = webURL(address) { result.append(.link(name, url)) } else { result += plain(name, duration) }
            }
            rest = inside[inside.index(after: end)...]
        }
        result += plain(String(rest), duration)
        return result
    }

    /// Only ordinary web and mail addresses can be opened from notes.
    private static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text) ?? URL(string: text.replacingOccurrences(of: " ", with: "%20")),
              ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private static let addresses = try? NSRegularExpression(
        pattern: "\\b(?:https?://|www\\.)[^\\s<>\"\u{E000}-\u{E002}]+", options: .caseInsensitive)
    private static let times = try? NSRegularExpression(
        pattern: "(?<![\\d:.,/-])(?:\\d{1,2}:)?[0-5]?\\d:[0-5]\\d(?![\\d:])")

    /// Text without marked links. It can still have addresses and times written out.
    private static func plain(_ text: String, _ duration: Double) -> [NotePiece] {
        let whole = text as NSString
        let all = NSRange(location: 0, length: whole.length)
        var found: [(range: NSRange, piece: NotePiece)] = []
        for match in addresses?.matches(in: text, range: all) ?? [] {
            var address = whole.substring(with: match.range)
            // A full stop or bracket after an address isn't part of it.
            while let last = address.last, ".,;:!?'”’)]".contains(last),
                  last != ")" || address.filter({ $0 == ")" }).count > address.filter({ $0 == "(" }).count {
                address.removeLast()
            }
            let full = address.lowercased().hasPrefix("www.") ? "https://" + address : address
            guard let url = webURL(full) else { continue }
            found.append((NSRange(location: match.range.location, length: (address as NSString).length), .link(address, url)))
        }
        for match in times?.matches(in: text, range: all) ?? [] {
            let range = match.range
            guard !found.contains(where: { NSIntersectionRange($0.range, range).length > 0 }),
                  isMarker(range, in: whole) else { continue }
            let name = whole.substring(with: range)
            let seconds = name.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            guard duration <= 0 || seconds < duration else { continue }
            found.append((range, .time(name, seconds)))
        }
        var result: [NotePiece] = []
        var place = 0
        for item in found.sorted(by: { $0.range.location < $1.range.location }) {
            if item.range.location > place {
                result.append(.text(whole.substring(with: NSRange(location: place, length: item.range.location - place))))
            }
            result.append(item.piece)
            place = item.range.location + item.range.length
        }
        if place < whole.length { result.append(.text(whole.substring(from: place))) }
        return result
    }

    /// Times that point into an episode start or end a line, or stand in brackets.
    /// Others are often the time of day: "live at 20:00 on Friday".
    private static func isMarker(_ range: NSRange, in text: NSString) -> Bool {
        let line = text.lineRange(for: range)
        let before = text.substring(with: NSRange(location: line.location, length: range.location - line.location))
        let end = range.location + range.length
        let after = text.substring(with: NSRange(location: end, length: line.location + line.length - end))
        let blank = CharacterSet.whitespacesAndNewlines
        if before.trimmingCharacters(in: blank.union(CharacterSet(charactersIn: "•-–—*([#"))).isEmpty { return true }
        if after.trimmingCharacters(in: blank.union(CharacterSet(charactersIn: ")]"))).isEmpty { return true }
        return (before.hasSuffix("(") && after.hasPrefix(")")) || (before.hasSuffix("[") && after.hasPrefix("]"))
    }

    // MARK: Letters written as codes

    private static let names: [String: String] = [
        "nbsp": " ", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "amp": "&",
        "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“", "bdquo": "„", "sbquo": "‚",
        "laquo": "«", "raquo": "»", "ndash": "–", "mdash": "—", "hellip": "…", "bull": "•", "middot": "·",
        "copy": "©", "reg": "®", "trade": "™", "deg": "°", "euro": "€", "pound": "£", "times": "×",
        "oacute": "ó", "Oacute": "Ó", "eacute": "é", "Eacute": "É", "aacute": "á", "iacute": "í", "uacute": "ú",
        "agrave": "à", "egrave": "è", "ecirc": "ê", "acirc": "â", "ocirc": "ô", "icirc": "î", "ccedil": "ç",
        "ouml": "ö", "Ouml": "Ö", "uuml": "ü", "Uuml": "Ü", "auml": "ä", "Auml": "Ä", "szlig": "ß", "ntilde": "ñ"
    ]
    private static let codes = try? NSRegularExpression(pattern: "&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z]{2,8});")

    private static func letters(_ text: String) -> String {
        guard text.contains("&"), let codes else { return text }
        let whole = text as NSString
        var result = ""
        var place = 0
        for match in codes.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            result += whole.substring(with: NSRange(location: place, length: match.range.location - place))
            let code = whole.substring(with: match.range(at: 1))
            result += letter(code) ?? whole.substring(with: match.range)
            place = match.range.location + match.range.length
        }
        return result + whole.substring(from: place)
    }

    private static func letter(_ code: String) -> String? {
        guard code.hasPrefix("#") else { return names[code] }
        let number = code.dropFirst()
        let value = number.first == "x" || number.first == "X" ? UInt32(number.dropFirst(), radix: 16) : UInt32(number)
        guard let value, value >= 32 || value == 10, !(0xE000...0xE002).contains(value),
              let scalar = Unicode.Scalar(value) else { return "" }
        return String(Character(scalar))
    }
}
