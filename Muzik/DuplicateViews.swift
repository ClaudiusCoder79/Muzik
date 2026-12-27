import SwiftUI

/// Finds songs that are in Muzik more than once. Nothing is deleted until you choose it.
struct DuplicatesView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var listening: ListeningStore
    @Environment(\.dismiss) private var dismiss
    @State private var groups: [DuplicateGroup]?
    @State private var chosen: Set<String> = []
    @State private var confirmDelete = false
    @State private var isDeleting = false

    var body: some View {
        NavigationStack {
            Group {
                if isDeleting {
                    ProgressView("Deleting…")
                } else if let groups {
                    if groups.isEmpty {
                        ContentUnavailableView("No duplicates", systemImage: "checkmark.circle",
                                               description: Text("Every song is in Muzik only once."))
                    } else {
                        list(groups)
                    }
                } else {
                    ProgressView("Looking for duplicates…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Duplicates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Delete (\(chosen.count))", role: .destructive) { confirmDelete = true }
                        .tint(.red)
                        .disabled(chosen.isEmpty || isDeleting)
                }
            }
            .confirmationDialog("Delete \(chosen.count) file(s)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { deleteChosen() }
            } message: {
                Text("This removes the files from this device. It can't be undone. Playlists and favourites will use the copy you keep.")
            }
            .task { await look() }
        }
    }

    private func list(_ groups: [DuplicateGroup]) -> some View {
        List {
            Section {
                Button("Choose all the extra copies") {
                    chosen = Set(groups.flatMap { $0.songs.dropFirst().map(\.id) })
                }
                if !chosen.isEmpty { Button("Choose none") { chosen = [] } }
            } footer: {
                Text("The best copy is first: FLAC, WAV or AIFF, then the biggest file. One copy of each song is always kept. "
                    + "A song can be on two albums on purpose, so check before you delete.")
            }
            ForEach(groups) { group in
                Section(group.isExact ? "Same file" : "Same title, artist and length") {
                    ForEach(group.songs) { song in
                        Button { toggle(song, in: group) } label: { row(song) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(chosen.contains(song.id) ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func row(_ song: Track) -> some View {
        HStack(spacing: 12) {
            Image(systemName: chosen.contains(song.id) ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(chosen.contains(song.id) ? Color.red : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).lineLimit(1)
                Text([song.artist, song.album].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(details(song)).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func details(_ song: Track) -> String {
        [(song.id as NSString).pathExtension.uppercased(),
         Int64(song.size).formatted(.byteCount(style: .file)),
         clockText(song.duration), song.folder].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func toggle(_ song: Track, in group: DuplicateGroup) {
        if chosen.contains(song.id) {
            chosen.remove(song.id)
            return
        }
        // The last copy can't be chosen.
        guard group.songs.contains(where: { $0.id != song.id && !chosen.contains($0.id) }) else { return }
        chosen.insert(song.id)
    }

    private func look() async {
        guard groups == nil else { return }
        let songs = library.allSongs
        groups = await Task.detached(priority: .userInitiated) {
            DuplicateFinder.find(in: songs, print: DuplicateFinder.check)
        }.value
    }

    private func deleteChosen() {
        guard let groups else { return }
        var kept: [String: String] = [:]
        var files: [Track] = []
        for group in groups {
            guard let keeper = group.songs.first(where: { !chosen.contains($0.id) }) else { continue }
            for song in group.songs where chosen.contains(song.id) {
                kept[song.id] = keeper.id
                files.append(song)
            }
        }
        isDeleting = true
        chosen = []
        player.forget(files)
        Task {
            await library.delete(files)
            // A file that couldn't be deleted is still in the library, so leave its playlists alone.
            let gone = kept.filter { library.byID[$0.key] == nil }
            playlists.replaceTracks(gone)
            listening.replaceTracks(gone)
            self.groups = nil
            isDeleting = false
            await look()
        }
    }
}
