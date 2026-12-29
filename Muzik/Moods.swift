import Foundation

/// How a song sounds, measured from a piece out of the middle.
struct SongSound: Codable, Equatable, Sendable {
    /// Loudness in decibels.
    var loud: Double
    /// How much is going on: drums and quick changes make this higher.
    var busy: Double
    /// How much of the sound is high.
    var bright: Double
    /// Above 0 for a major key, which usually sounds happier. Below for a minor one.
    var major: Double
    /// Beats a minute, or nil without a clear beat.
    var tempo: Double?
    /// The size of the file when it was measured.
    var size: Int
}

enum SoundMeter {
    /// `samples` come 8000 a second. Nil if there's nothing to hear.
    static func measure(_ samples: [Int16], size: Int) -> SongSound? {
        let hop = 80
        let count = samples.count / hop
        guard count > 500 else { return nil }
        var levels = [Double](repeating: 0, count: count)
        var energy = 0.0, change = 0.0, last = 0.0
        for place in 0..<count {
            var part = 0.0
            for sample in samples[(place * hop)..<((place + 1) * hop)] {
                let value = Double(sample) / 32768
                part += value * value
                change += (value - last) * (value - last)
                last = value
            }
            energy += part
            levels[place] = part / Double(hop)
        }
        let mean = energy / Double(count * hop)
        guard mean > 1e-7 else { return nil }
        let floor = mean * 1e-3
        var rise = 0.0
        for place in 2..<count { rise += max(0, log((levels[place] + floor) / (levels[place - 2] + floor))) }
        return SongSound(loud: 10 * log10(mean), busy: rise / Double(count - 2),
                         bright: log(change / energy + 1e-6), major: majorness(samples),
                         tempo: BeatFinder.edge(samples, from: 0)?.beat?.perMinute, size: size)
    }

    /// Finds how strong each of the twelve notes is, and compares that with what major and minor music looks like.
    private static func majorness(_ samples: [Int16]) -> Double {
        let length = 4096
        var notes = [Double](repeating: 0, count: 12)
        let window = (0..<length).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(length)) }
        var frame = [Double](repeating: 0, count: length)
        for start in stride(from: 0, through: samples.count - length, by: length * 2) {
            for place in 0..<length { frame[place] = Double(samples[start + place]) / 32768 * window[place] }
            for note in 48..<84 {
                let turn = 2 * cos(2 * Double.pi * 440 * pow(2, Double(note - 69) / 12) / BeatFinder.rate)
                var one = 0.0, two = 0.0
                for value in frame {
                    let now = value + turn * one - two
                    two = one
                    one = now
                }
                notes[note % 12] += max(0, one * one + two * two - turn * one * two).squareRoot()
            }
        }
        // How well each note fits a key, from listening tests by Krumhansl and Kessler.
        let major = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        let minor = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        func best(_ pattern: [Double]) -> Double {
            (0..<12).map { key in likeness(notes, (0..<12).map { pattern[($0 - key + 12) % 12] }) }.max() ?? 0
        }
        return best(major) - best(minor)
    }

    private static func likeness(_ a: [Double], _ b: [Double]) -> Double {
        let meanA = a.reduce(0, +) / 12, meanB = b.reduce(0, +) / 12
        var both = 0.0, first = 0.0, second = 0.0
        for place in 0..<12 {
            let x = a[place] - meanA, y = b[place] - meanB
            both += x * y
            first += x * x
            second += y * y
        }
        return first > 0 && second > 0 ? both / (first * second).squareRoot() : 0
    }
}

enum Mood: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case love, morning, happy, evening, night, chill, holidays, christmas

    var id: String { rawValue }

    var name: String {
        switch self {
        case .love: return "Love"
        case .morning: return "Morning"
        case .happy: return "Happy day"
        case .evening: return "Evening"
        case .night: return "Night"
        case .chill: return "Chill out"
        case .holidays: return "Holidays"
        case .christmas: return "Christmas"
        }
    }

    var icon: String {
        switch self {
        case .love: return "heart.fill"
        case .morning: return "sunrise.fill"
        case .happy: return "sun.max.fill"
        case .evening: return "sunset.fill"
        case .night: return "moon.stars.fill"
        case .chill: return "leaf.fill"
        case .holidays: return "beach.umbrella.fill"
        case .christmas: return "gift.fill"
        }
    }

    /// Beginnings of words that give a mood away, in English and Polish, without accents.
    fileprivate var words: [String] {
        switch self {
        case .love: return ["love", "loving", "heart", "kiss", "romanc", "valentin", "darling", "amor", "amour",
                            "kocha", "zakocha", "milosc", "milosn", "serc", "calus"]
        case .morning: return ["morning", "sunrise", "breakfast", "coffee", "poran", "swit"]
        case .happy: return ["happy", "happi", "smile", "joy", "party", "celebrat", "szczesliw", "rados", "usmiech"]
        case .evening: return ["evening", "sunset", "tonight", "twilight", "wieczor", "zachod"]
        case .night: return ["night", "midnight", "moon", "dark", "noc", "polnoc", "ksiezyc"]
        case .chill: return ["chill", "relax", "calm", "lazy", "breeze", "spokoj", "cisza"]
        case .holidays: return ["summer", "sunshine", "beach", "holiday", "vacation", "tropic", "paradise", "island",
                                "wakac", "lato", "letni", "plaza", "slonc", "slonecz", "verano", "playa", "ibiza"]
        case .christmas: return ["christmas", "xmas", "santa", "jingle", "reindeer", "snowman", "sleigh", "noel",
                                 "koled", "swieta", "swiatecz", "mikolaj", "betlejem", "bethlehem", "choink"]
        }
    }

    fileprivate var genres: [String] {
        switch self {
        case .love: return ["love", "ballad", "romantic", "rnb", "soul", "slowjam"]
        case .morning: return ["acoustic", "folk", "singersongwriter", "indie"]
        case .happy: return ["pop", "disco", "funk", "dance", "ska"]
        case .evening: return ["jazz", "soul", "blues", "acoustic"]
        case .night: return ["triphop", "darkwave", "electronic", "synthwave", "deephouse", "ambient"]
        case .chill: return ["chill", "ambient", "lounge", "downtempo", "easylistening", "newage", "lofi", "jazz", "classical"]
        case .holidays: return ["reggae", "latin", "dance", "disco", "house", "tropical", "salsa", "samba"]
        case .christmas: return ["christmas", "holiday"]
        }
    }
}

/// Decides which songs suit a mood.
struct MoodPicker {
    private struct Entry {
        let song: Track
        let words: Set<String>
        let genre: String
        /// Compared with the rest of the library, from 0 to 1. Nil if the song hasn't been measured.
        var sound: (energy: Double, bright: Double, major: Double, tempo: Double?)?
    }

    private var entries: [Entry]

    init(songs: [Track], sounds: [String: SongSound]) {
        entries = songs.filter { !$0.isBook }.map { song in
            Entry(song: song, words: Self.words(song.title), genre: plainName(song.genre ?? ""))
        }
        // Places in a line-up rather than the numbers themselves, so it works for any collection.
        let measured = entries.indices.filter { sounds[entries[$0].song.id] != nil }
        func ranks(_ value: (SongSound) -> Double) -> [Int: Double] {
            let ordered = measured.map { ($0, sounds[entries[$0].song.id].map(value) ?? 0) }.sorted { $0.1 < $1.1 }
            let last = Double(max(1, ordered.count - 1))
            return Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1.0, Double($0) / last) })
        }
        let loud = ranks(\.loud), busy = ranks(\.busy), bright = ranks(\.bright), major = ranks(\.major)
        for place in measured {
            entries[place].sound = (energy: (loud[place] ?? 0) * 0.45 + (busy[place] ?? 0) * 0.55,
                                    bright: bright[place] ?? 0, major: major[place] ?? 0,
                                    tempo: sounds[entries[place].song.id]?.tempo)
        }
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.components(separatedBy: CharacterSet.alphanumerics.inverted).map(plainName).filter { !$0.isEmpty })
    }

    private static func has(_ entry: Entry, _ mood: Mood) -> (word: Bool, genre: Bool) {
        (entry.words.contains { word in mood.words.contains { word.hasPrefix($0) } },
         !entry.genre.isEmpty && mood.genres.contains { entry.genre.contains($0) })
    }

    /// Higher suits better. Nil if it doesn't belong.
    private static func score(_ entry: Entry, _ mood: Mood) -> Double? {
        let hint = has(entry, mood)
        let isChristmas = has(entry, .christmas)
        if mood == .christmas {
            return hint.word || hint.genre || words(entry.song.album).contains(where: { $0.hasPrefix("christmas") }) ? 1 : nil
        }
        // Nobody wants sleigh bells on the beach.
        if isChristmas.word || isChristmas.genre { return nil }
        var total = (hint.word ? 0.5 : 0) + (hint.genre ? 0.4 : 0)
        if mood == .love, !hint.word, !hint.genre { return nil }
        guard let sound = entry.sound else { return hint.word ? total : nil }
        let energy = sound.energy, calm = 1 - energy, bright = sound.bright, major = sound.major
        /// 1 if the energy is just right, less the further away it is.
        func near(_ wanted: Double) -> Double { 1 - abs(energy - wanted) * 2 }
        switch mood {
        case .love: total += (hint.word ? 0.7 : 0) + calm * 0.5 + major * 0.2
        case .morning: total += near(0.4) + major * 0.6 + bright * 0.3
        case .happy:
            total += energy * 0.8 + major * 0.9 + bright * 0.3
            if let tempo = sound.tempo, (95...145).contains(tempo) { total += 0.3 }
        case .evening: total += near(0.3) + (1 - bright) * 0.6 + major * 0.2
        case .night: total += near(0.45) * 0.7 + (1 - major) * 0.8 + (1 - bright) * 0.6
        case .chill: total += calm * 1.6 + (sound.tempo == nil ? 0.1 : 0)
        case .holidays: total += (hint.word ? 0.7 : 0) + energy * 0.6 + major * 0.6 + bright * 0.4
        case .christmas: break
        }
        if [.morning, .evening, .chill, .love].contains(mood),
           ["metal", "punk", "hardcore", "industrial"].contains(where: { entry.genre.contains($0) }) { total -= 1 }
        return total
    }

    /// Up to `count` songs. The same `seed` gives the same songs; another gives a new choice from the best ones.
    func songs(for mood: Mood, without hidden: Set<String> = [], count: Int = 40, seed: UInt64) -> [Track] {
        let scored = entries.compactMap { entry -> (song: Track, score: Double)? in
            guard !hidden.contains(entry.song.id), let score = Self.score(entry, mood) else { return nil }
            return (entry.song, score)
        }
        .sorted { $0.score != $1.score ? $0.score > $1.score : $0.song.id < $1.song.id }
        // The best fifth of the library, but enough to choose from in a small one.
        let isByWord = mood == .christmas || mood == .love
        let room = isByWord ? 200 : max(15, min(200, entries.count / 5))
        var random = SeededRandom(state: seed)
        let pool = scored.prefix(room).map(\.song).shuffled(using: &random)
        // No more than three by one artist, unless there's too little else.
        var perArtist: [String: Int] = [:]
        var chosen: [Track] = [], spare: [Track] = []
        for song in pool {
            let artist = plainName(song.artist)
            if !artist.isEmpty, perArtist[artist, default: 0] >= 3 {
                spare.append(song)
            } else {
                perArtist[artist, default: 0] += 1
                chosen.append(song)
            }
        }
        if chosen.count < 15 { chosen += spare.prefix(15 - chosen.count) }
        return Array(chosen.prefix(count))
    }
}

/// Random numbers that come out the same each time for the same start.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
