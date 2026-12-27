import Foundation

@MainActor
final class PlaylistStore: ObservableObject {
    @Published private(set) var playlists: [Playlist] = []

    init() {
        if let data = try? Data(contentsOf: Folders.playlists),
           let saved = try? JSONDecoder().decode([Playlist].self, from: data) {
            playlists = saved
        }
    }

    func playlist(_ id: UUID) -> Playlist? { playlists.first { $0.id == id } }

    func create(_ name: String, trackIDs: [String] = []) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        playlists.append(Playlist(name: trimmed.isEmpty ? "New playlist" : trimmed, trackIDs: trackIDs))
        sortAndSave()
    }

    /// Songs already in the playlist aren't added twice.
    func add(_ trackIDs: [String], to id: UUID) {
        change(id) { list in
            let existing = Set(list.trackIDs)
            list.trackIDs += trackIDs.filter { !existing.contains($0) }
        }
    }

    func setTracks(_ trackIDs: [String], of id: UUID) {
        change(id) { $0.trackIDs = trackIDs }
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        change(id) { $0.name = trimmed }
    }

    func delete(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        sortAndSave()
    }

    /// Keeps playlists right when files move to another folder.
    func renameTracks(_ moved: [String: String]) {
        guard !moved.isEmpty else { return }
        for position in playlists.indices {
            playlists[position].trackIDs = playlists[position].trackIDs.map { moved[$0] ?? $0 }
        }
        sortAndSave()
    }

    /// Uses the copy that was kept in place of deleted duplicates, once in each playlist.
    func replaceTracks(_ kept: [String: String]) {
        guard !kept.isEmpty else { return }
        for position in playlists.indices {
            var seen = Set<String>()
            playlists[position].trackIDs = playlists[position].trackIDs.map { kept[$0] ?? $0 }
                .filter { seen.insert($0).inserted }
        }
        sortAndSave()
    }

    func removeTracks(_ ids: Set<String>) {
        for position in playlists.indices {
            playlists[position].trackIDs.removeAll { ids.contains($0) }
        }
        sortAndSave()
    }

    /// Adds playlists from a backup, replacing any with the same identity.
    func restore(_ saved: [Playlist]) {
        let ids = Set(saved.map(\.id))
        playlists.removeAll { ids.contains($0.id) }
        playlists += saved
        sortAndSave()
    }

    private func change(_ id: UUID, _ edit: (inout Playlist) -> Void) {
        guard let position = playlists.firstIndex(where: { $0.id == id }) else { return }
        edit(&playlists[position])
        sortAndSave()
    }

    private func sortAndSave() {
        playlists.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if let data = try? JSONEncoder().encode(playlists) {
            try? data.write(to: Folders.playlists, options: .atomic)
        }
    }
}
