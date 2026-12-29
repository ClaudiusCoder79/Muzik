import AVFoundation

/// Listens to the songs in the library, a little of each, and keeps the mood playlists.
/// Everything happens on this device.
@MainActor
final class MoodStore: ObservableObject {
    private struct Saved: Codable {
        /// Songs taken out of a mood by hand.
        var hidden: [String: [String]] = [:]
        /// Goes up each time a new selection is asked for.
        var turns: [String: Int] = [:]
    }

    /// How many songs are done, and how many there are. Nil when there's nothing to do.
    @Published private(set) var progress: (done: Int, total: Int)?

    private static let startedKey = "moodsStarted"
    private var sounds: [String: SongSound] = [:]
    private var saved = Saved()
    private var failed: Set<String> = []
    private var work: Task<Void, Never>?

    init() {
        Folders.createAll()
        if let data = try? Data(contentsOf: Folders.sounds),
           let stored = try? JSONDecoder().decode([String: SongSound].self, from: data) { sounds = stored }
        if let data = try? Data(contentsOf: Folders.moods),
           let stored = try? JSONDecoder().decode(Saved.self, from: data) { saved = stored }
    }

    // MARK: Listening

    /// Called when Muzik opens. Does nothing until the moods have been looked at once.
    func continueIfStarted(_ songs: [Track]) {
        guard UserDefaults.standard.bool(forKey: Self.startedKey), !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        listen(to: songs)
    }

    func start(_ songs: [Track]) {
        UserDefaults.standard.set(true, forKey: Self.startedKey)
        listen(to: songs)
    }

    private func listen(to songs: [Track]) {
        guard work == nil else { return }
        let waiting = songs.filter { sounds[$0.id]?.size != $0.size && !failed.contains($0.id) }
        guard !waiting.isEmpty else { return }
        let before = songs.count - waiting.count
        progress = (before, songs.count)
        work = Task {
            for (number, song) in waiting.enumerated() {
                let url = song.url, size = song.size, duration = song.duration
                let sound = await Task.detached(priority: .utility) { () -> SongSound? in
                    // From the middle, past any quiet start.
                    let length = 40.0
                    let start = max(0, min(duration * 0.35, duration - length))
                    var samples: [Int16] = []
                    guard await SoundReader.read(AVURLAsset(url: url), from: start, length: length,
                                                 use: { samples += $0 }) != nil else { return nil }
                    return SoundMeter.measure(samples, size: size)
                }.value
                if let sound { sounds[song.id] = sound } else { failed.insert(song.id) }
                if number % 5 == 4 { progress = (before + number + 1, songs.count) }
                if number % 50 == 49 { saveSounds() }
            }
            // Forget songs that are gone.
            let ids = Set(songs.map(\.id))
            sounds = sounds.filter { ids.contains($0.key) }
            saveSounds()
            work = nil
            progress = nil
        }
    }

    // MARK: Choosing

    /// The songs for a mood. They change every day, and when a new selection is asked for.
    func songs(for mood: Mood, from songs: [Track]) async -> [Track] {
        let sounds = sounds
        let hidden = Set(saved.hidden[mood.rawValue] ?? [])
        let day = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 / 86_400)
        let place = Mood.allCases.firstIndex(of: mood) ?? 0
        let seed = UInt64(truncatingIfNeeded: day * 100_000 + (saved.turns[mood.rawValue] ?? 0) * 100 + place)
        return await Task.detached(priority: .userInitiated) {
            MoodPicker(songs: songs, sounds: sounds).songs(for: mood, without: hidden, seed: seed)
        }.value
    }

    func newSelection(_ mood: Mood) {
        saved.turns[mood.rawValue, default: 0] += 1
        save()
    }

    func hide(_ id: String, from mood: Mood) {
        saved.hidden[mood.rawValue, default: []].append(id)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: Folders.moods, options: .atomic) }
    }

    private func saveSounds() {
        let copy = sounds
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(copy) { try? data.write(to: Folders.sounds, options: .atomic) }
        }
    }
}
