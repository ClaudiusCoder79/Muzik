import Foundation

/// Everything in the library by one artist.
struct ArtistGroup: Identifiable, Hashable, Sendable {
    /// The name without capitals, accents and spaces, so "Ania Dąbrowska" and "Ania Dabrowska" are one.
    let id: String
    let name: String
    /// By title.
    let songs: [Track]
    /// Albums of their own. Songs on a compilation are only in `songs`.
    let albums: [MediaGroup]

    var artwork: String? { albums.lazy.compactMap(\.artwork).first ?? songs.lazy.compactMap(\.artwork).first }
}

enum ArtistSorter {
    static let unknown = "unknown"
    private static let various: Set<String> = ["variousartists", "various", "va", "rozniwykonawcy", "rozniartysci", "skladanka"]
    private static let guest = "(?i)[\\s(\\[]+(feat|ft|featuring|gosc|gość|gościnnie)\\b\\.?\\s*"
    private static let joiners = "(?i)\\s*(?:;|/|,|&|\\+)\\s*|\\s+(?:x|vs\\.?|and|with|i|oraz)\\s+"

    static func group(_ songs: [Track], albums: [MediaGroup]) -> [ArtistGroup] {
        // Every name that stands on its own somewhere. Only these are looked for in duets,
        // so "AC/DC" and "Earth, Wind & Fire" stay whole.
        var known = Set<String>()
        for name in Set(songs.map(\.artist) + songs.map(\.albumArtist)) { known.insert(plainName(main(name))) }
        known.subtract(various)
        known.remove("")

        var found: [String: [(name: String, key: String)]] = [:]
        func artists(_ text: String) -> [(name: String, key: String)] {
            if let done = found[text] { return done }
            let result = split(text, known)
            found[text] = result
            return result
        }

        var members: [String: [Track]] = [:]
        var spellings: [String: [String: Int]] = [:]
        for song in songs {
            var seen = Set<String>()
            var all = artists(song.artist)
            if !various.contains(plainName(song.albumArtist)) { all += artists(song.albumArtist) }
            if all.isEmpty { all = [("Unknown artist", unknown)] }
            for artist in all where seen.insert(artist.key).inserted {
                members[artist.key, default: []].append(song)
                spellings[artist.key, default: [:]][artist.name, default: 0] += 1
            }
        }
        var owned: [String: [MediaGroup]] = [:]
        for album in albums {
            for artist in artists(album.artist) { owned[artist.key, default: []].append(album) }
        }

        return members.map { key, songs in
            // The spelling used most. If equal, the one with more accents is usually the right one.
            let name = spellings[key]?.max {
                $0.value != $1.value ? $0.value < $1.value : ($0.key.utf8.count, $1.key) < ($1.key.utf8.count, $0.key)
            }?.key ?? key
            return ArtistGroup(id: key, name: name, songs: songs, albums: owned[key] ?? [])
        }
        .sorted { a, b in
            // Unknown comes last.
            if (a.id == unknown) != (b.id == unknown) { return b.id == unknown }
            return order(a.name).localizedStandardCompare(order(b.name)) == .orderedAscending
        }
    }

    /// "The Beatles" goes under B.
    private static func order(_ name: String) -> String {
        name.lowercased().hasPrefix("the ") && name.count > 4 ? String(name.dropFirst(4)) : name
    }

    /// The name without any guests.
    private static func main(_ text: String) -> String {
        guard let range = text.range(of: guest, options: .regularExpression) else { return tidy(text) }
        let name = tidy(String(text[..<range.lowerBound]))
        return name.isEmpty ? tidy(text) : name
    }

    private static func tidy(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "([")))
    }

    private static func split(_ text: String, _ known: Set<String>) -> [(name: String, key: String)] {
        let whole = main(text)
        // Names in other alphabets or only signs, like "!!!", still need a key.
        func key(_ name: String) -> String {
            let plain = plainName(name)
            return plain.isEmpty ? name.lowercased() : plain
        }
        guard !whole.isEmpty, !various.contains(key(whole)) else { return [] }
        func parts(_ text: String) -> [String] {
            text.replacingOccurrences(of: joiners, with: "\u{1F}", options: .regularExpression)
                .components(separatedBy: "\u{1F}")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]"))) }
                .filter { !$0.isEmpty }
        }
        var result = parts(whole).filter { known.contains(key($0)) }
        if result.isEmpty { result = [whole] }
        if let range = text.range(of: guest, options: .regularExpression) {
            result += parts(String(text[range.upperBound...])).filter { known.contains(key($0)) }
        }
        var seen = Set<String>()
        return result.map { ($0, key($0)) }.filter { seen.insert($0.1).inserted }
    }
}
