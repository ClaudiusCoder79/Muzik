import Foundation

/// A playlist that fills itself from rules, for example "rock I haven't played for 3 months".
struct RuleList: Codable, Identifiable, Hashable, Sendable {
    enum Order: String, Codable, CaseIterable, Identifiable, Sendable {
        case title, artist, longestAgo, mostPlayed, newest

        var id: String { rawValue }

        var name: String {
            switch self {
            case .title: return "Title"
            case .artist: return "Artist"
            case .longestAgo: return "Longest since played"
            case .mostPlayed: return "Most played"
            case .newest: return "Newest in Muzik"
            }
        }
    }

    var id = UUID()
    var name = ""
    /// Any of these. Empty means every genre.
    var genres: [String] = []
    /// Any of these. Empty means every artist.
    var artists: [String] = []
    /// Not heard for this many days. Songs never heard count too.
    var notPlayedDays: Int?
    /// Came into Muzik in the last so many days.
    var addedDays: Int?
    var onlyFavourites = false
    var onlyNeverPlayed = false
    var order = Order.title
    /// The most songs to show. Nil for all of them.
    var limit: Int?

    func songs(from all: [Track], plays: [String: PlayCount], favourites: Set<String>,
               now: Double = Date().timeIntervalSince1970) -> [Track] {
        let wantedGenres = Set(genres.map(plainName))
        let wantedArtists = Set(artists.map(plainName))
        let day = 86_400.0
        // Many songs share an artist and a genre, so work each name out only once.
        var known: [String: Set<String>] = [:]
        func plainNames(_ text: String, _ names: @autoclosure () -> [String]) -> Set<String> {
            if let done = known[text] { return done }
            let result = Set(names().map(plainName))
            known[text] = result
            return result
        }
        var found = all.filter { song in
            guard !song.isBook else { return false }
            if onlyFavourites, !favourites.contains(song.id) { return false }
            let play = plays[song.id]
            if onlyNeverPlayed, play != nil { return false }
            if let notPlayedDays, let play, now - play.last < Double(notPlayedDays) * day { return false }
            if let addedDays, now - (song.added ?? 0) > Double(addedDays) * day { return false }
            if !wantedGenres.isEmpty {
                let genre = song.genre ?? ""
                if wantedGenres.isDisjoint(with: plainNames("g:" + genre, splitGenres(genre))) { return false }
            }
            if !wantedArtists.isEmpty,
               wantedArtists.isDisjoint(with: plainNames("a:" + song.artist, [song.artist])),
               wantedArtists.isDisjoint(with: plainNames("a:" + song.albumArtist, [song.albumArtist])) { return false }
            return true
        }
        func byTitle(_ a: Track, _ b: Track) -> Bool {
            a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        func sort(_ value: (Track) -> Double) {
            let keyed = found.map { (song: $0, value: value($0)) }
            found = keyed.sorted { $0.value != $1.value ? $0.value < $1.value : byTitle($0.song, $1.song) }.map(\.song)
        }
        switch order {
        case .title:
            found.sort(by: byTitle)
        case .artist:
            found.sort {
                let result = $0.artist.localizedStandardCompare($1.artist)
                return result == .orderedSame ? byTitle($0, $1) : result == .orderedAscending
            }
        case .longestAgo:
            sort { plays[$0.id]?.last ?? 0 }
        case .mostPlayed:
            sort { -Double(plays[$0.id]?.times ?? 0) }
        case .newest:
            sort { -($0.added ?? 0) }
        }
        if let limit { return Array(found.prefix(limit)) }
        return found
    }
}

/// For comparing names: small letters and digits only, without accents, so "Żółć" and "ZOLC" are the same.
func plainName(_ text: String) -> String {
    let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        .replacingOccurrences(of: "ł", with: "l")
        .replacingOccurrences(of: "Ł", with: "l")
    return String(folded.filter { $0.isLetter || $0.isNumber })
}

/// "Rock; Pop" -> ["Rock", "Pop"]
func splitGenres(_ text: String?) -> [String] {
    (text ?? "").components(separatedBy: CharacterSet(charactersIn: ";,/|\u{0}"))
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
}

/// Some old MP3 files give the genre as a number: "(17)" or "17" is Rock. "(17)Rock" is Rock too.
func genreName(_ tag: String) -> String {
    var text = tag.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    var number = Int(text)
    if text.hasPrefix("("), let end = text.firstIndex(of: ")") {
        number = Int(text[text.index(after: text.startIndex)..<end])
        let rest = text[text.index(after: end)...].trimmingCharacters(in: .whitespaces)
        if number != nil, !rest.isEmpty, !rest.hasPrefix("(") { return rest }
        if number == nil { return text }
    }
    if let number { text = oldGenres.indices.contains(number) ? oldGenres[number] : "" }
    return text
}

private let oldGenres = [
    "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal",
    "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial",
    "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk",
    "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
    "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic",
    "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta",
    "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes",
    "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock"
]

@MainActor
final class RuleStore: ObservableObject {
    @Published private(set) var lists: [RuleList] = []

    init() {
        if let data = try? Data(contentsOf: Folders.rules),
           let saved = try? JSONDecoder().decode([RuleList].self, from: data) {
            lists = saved
        }
    }

    func list(_ id: UUID) -> RuleList? { lists.first { $0.id == id } }

    /// Adds a new list, or replaces the one with the same identity.
    func put(_ list: RuleList) {
        lists.removeAll { $0.id == list.id }
        lists.append(list)
        sortAndSave()
    }

    func delete(_ id: UUID) {
        lists.removeAll { $0.id == id }
        sortAndSave()
    }

    /// Adds lists from a backup, replacing any with the same identity.
    func restore(_ saved: [RuleList]) {
        let ids = Set(saved.map(\.id))
        lists.removeAll { ids.contains($0.id) }
        lists += saved
        sortAndSave()
    }

    private func sortAndSave() {
        lists.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if let data = try? JSONEncoder().encode(lists) { try? data.write(to: Folders.rules, options: .atomic) }
    }
}
