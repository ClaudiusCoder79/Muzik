import Foundation

struct PlayCount: Codable, Equatable, Sendable {
    var times = 0
    var last = 0.0
}

struct Bookmark: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    let bookID: String
    let trackID: String
    /// The name of the chapter or file it's in.
    let trackTitle: String
    let time: Double
    var note: String
    var created = Date()
}

/// A song heard on the radio, kept to look for later.
struct SavedSong: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    let title: String
    let artist: String
    let station: String
    let image: URL?
    var saved = Date()

    var name: String { artist.isEmpty ? title : artist + " - " + title }
}

/// Favourites, what's been played, bookmarks and songs saved from the radio.
@MainActor
final class ListeningStore: ObservableObject {
    struct Saved: Codable, Sendable {
        /// Newest first.
        var favourites: [String] = []
        var plays: [String: PlayCount] = [:]
        var bookmarks: [Bookmark] = []
        var songs: [SavedSong] = []
    }

    @Published private(set) var saved = Saved()

    init() {
        Folders.createAll()
        if let data = try? Data(contentsOf: Folders.listening),
           let stored = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = stored
        }
    }

    // MARK: Favourites and plays

    func isFavourite(_ id: String) -> Bool { saved.favourites.contains(id) }

    func toggleFavourite(_ id: String) {
        if isFavourite(id) {
            saved.favourites.removeAll { $0 == id }
        } else {
            saved.favourites.insert(id, at: 0)
        }
        save()
    }

    func heard(_ id: String) {
        var count = saved.plays[id] ?? PlayCount()
        count.times += 1
        count.last = Date().timeIntervalSince1970
        saved.plays[id] = count
        save()
    }

    /// Keeps everything right when files move to another folder.
    func renameTracks(_ moved: [String: String]) {
        guard !moved.isEmpty else { return }
        saved.favourites = saved.favourites.map { moved[$0] ?? $0 }
        for (old, new) in moved {
            if let count = saved.plays.removeValue(forKey: old) { saved.plays[new] = count }
        }
        save()
    }

    /// Moves favourites and play counts from deleted duplicates to the copy that was kept.
    func replaceTracks(_ kept: [String: String]) {
        guard !kept.isEmpty else { return }
        var seen = Set<String>()
        saved.favourites = saved.favourites.map { kept[$0] ?? $0 }.filter { seen.insert($0).inserted }
        for (old, new) in kept {
            guard let count = saved.plays.removeValue(forKey: old) else { continue }
            var total = saved.plays[new] ?? PlayCount()
            total.times += count.times
            total.last = max(total.last, count.last)
            saved.plays[new] = total
        }
        save()
    }

    // MARK: Bookmarks

    func bookmarks(in bookID: String) -> [Bookmark] { saved.bookmarks.filter { $0.bookID == bookID } }

    func add(_ bookmark: Bookmark) {
        saved.bookmarks.append(bookmark)
        save()
    }

    func setNote(_ note: String, of id: UUID) {
        guard let position = saved.bookmarks.firstIndex(where: { $0.id == id }) else { return }
        saved.bookmarks[position].note = note
        save()
    }

    func removeBookmark(_ id: UUID) {
        saved.bookmarks.removeAll { $0.id == id }
        save()
    }

    // MARK: Songs from the radio

    func isSaved(_ song: RadioSong) -> Bool { saved.songs.contains { $0.name == song.name } }

    func toggle(_ song: RadioSong, station: String) {
        if isSaved(song) {
            saved.songs.removeAll { $0.name == song.name }
        } else {
            saved.songs.insert(SavedSong(title: song.title, artist: song.artist, station: station, image: song.image), at: 0)
        }
        save()
    }

    func removeSong(_ id: UUID) {
        saved.songs.removeAll { $0.id == id }
        save()
    }

    // MARK: Saving

    /// Adds what a backup holds to what's here.
    func restore(_ backup: Saved) {
        saved.favourites += backup.favourites.filter { !saved.favourites.contains($0) }
        saved.plays.merge(backup.plays) { here, there in here.times >= there.times ? here : there }
        let marks = Set(saved.bookmarks.map(\.id))
        saved.bookmarks += backup.bookmarks.filter { !marks.contains($0.id) }
        let names = Set(saved.songs.map(\.name))
        saved.songs += backup.songs.filter { !names.contains($0.name) }.map { song in
            guard let image = song.image, !isWebAddress(image.absoluteString) else { return song }
            return SavedSong(title: song.title, artist: song.artist, station: song.station, image: nil, saved: song.saved)
        }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: Folders.listening, options: .atomic)
        }
    }
}

/// Lists that fill themselves.
enum SmartList: String, CaseIterable, Identifiable, Hashable {
    case favourites, recentlyAdded, mostPlayed, recentlyPlayed

    var id: String { rawValue }

    var name: String {
        switch self {
        case .favourites: return "Favourites"
        case .recentlyAdded: return "Recently added"
        case .mostPlayed: return "Most played"
        case .recentlyPlayed: return "Recently played"
        }
    }

    var icon: String {
        switch self {
        case .favourites: return "heart.fill"
        case .recentlyAdded: return "clock.badge.checkmark"
        case .mostPlayed: return "chart.bar.fill"
        case .recentlyPlayed: return "clock.arrow.circlepath"
        }
    }

    var emptyText: String {
        switch self {
        case .favourites: return "Tap the heart in the player, or press and hold a song."
        case .recentlyAdded: return "Songs you add show here, newest first."
        case .mostPlayed, .recentlyPlayed: return "Songs show here once you've listened to them for half a minute."
        }
    }

    @MainActor
    func songs(library: Library, listening: ListeningStore) -> [Track] {
        let plays = listening.saved.plays
        let songs: [Track]
        switch self {
        case .favourites:
            // Every favourite, however many there are.
            return listening.saved.favourites.compactMap { library.byID[$0] }.filter { !$0.isBook }
        case .recentlyAdded:
            songs = library.allSongs.sorted { first, second in
                // Files copied together arrive within seconds, so keep those in folder order.
                let a = Int((first.added ?? 0) / 600), b = Int((second.added ?? 0) / 600)
                if a != b { return a > b }
                return first.id.localizedStandardCompare(second.id) == .orderedAscending
            }
        case .mostPlayed:
            songs = library.allSongs.filter { plays[$0.id] != nil }
                .sorted { (plays[$0.id]?.times ?? 0) > (plays[$1.id]?.times ?? 0) }
        case .recentlyPlayed:
            songs = library.allSongs.filter { plays[$0.id] != nil }
                .sorted { (plays[$0.id]?.last ?? 0) > (plays[$1.id]?.last ?? 0) }
        }
        return Array(songs.prefix(100))
    }
}
