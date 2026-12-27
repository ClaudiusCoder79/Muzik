import SwiftUI

struct PlaylistView: View {
    let id: UUID

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var playlists: PlaylistStore
    @Environment(\.dismiss) private var dismiss
    @State private var isAddingSongs = false
    @State private var isRenaming = false
    @State private var confirmDelete = false
    @State private var newName = ""

    private var trackIDs: [String] { playlists.playlist(id)?.trackIDs ?? [] }
    private var tracks: [Track] { trackIDs.compactMap { library.byID[$0] } }

    var body: some View {
        let songs = tracks
        List {
            Section {
                HStack(spacing: 12) {
                    Button { player.play(songs) } label: {
                        Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { player.play(songs, shuffled: true) } label: {
                        Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .disabled(songs.isEmpty)
                Button { isAddingSongs = true } label: { Label("Add songs", systemImage: "plus") }
            }
            .listRowSeparator(.hidden)

            ForEach(songs) { song in
                Button {
                    player.play(songs, startAt: songs.firstIndex(of: song) ?? 0)
                } label: {
                    TrackRow(track: song, number: nil, isCurrent: player.current?.id == song.id)
                }
                .buttonStyle(.plain)
                .contextMenu { QueueButtons(tracks: [song]) }
            }
            .onDelete { offsets in
                let removed = Set(offsets.map { songs[$0].id })
                playlists.setTracks(trackIDs.filter { !removed.contains($0) }, of: id)
            }
            .onMove { source, destination in
                var order = songs.map(\.id)
                order.move(fromOffsets: source, toOffset: destination)
                // Keep songs whose files are missing for now, at the end.
                let missing = trackIDs.filter { library.byID[$0] == nil }
                playlists.setTracks(order + missing, of: id)
            }
        }
        .listStyle(.plain)
        .navigationTitle(playlists.playlist(id)?.name ?? "")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        newName = playlists.playlist(id)?.name ?? ""
                        isRenaming = true
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete playlist", systemImage: "trash")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $isAddingSongs) { SongPicker(playlistID: id) }
        .alert("Rename playlist", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Save") { playlists.rename(id, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this playlist?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete playlist", role: .destructive) {
                playlists.delete(id)
                dismiss()
            }
        } message: {
            Text("The songs stay in your library.")
        }
    }
}

/// Choose several songs to add to a playlist.
struct SongPicker: View {
    let playlistID: UUID

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var playlists: PlaylistStore
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: [String] = []
    @State private var search = ""

    private var songs: [Track] {
        let existing = Set(playlists.playlist(playlistID)?.trackIDs ?? [])
        return library.allSongs.filter { song in
            guard !existing.contains(song.id) else { return false }
            return search.isEmpty
                || song.title.localizedStandardContains(search)
                || song.artist.localizedStandardContains(search)
                || song.album.localizedStandardContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            List(songs) { song in
                Button { toggle(song.id) } label: {
                    HStack {
                        Image(systemName: chosen.contains(song.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(chosen.contains(song.id) ? Color.brand : Color.secondary)
                        TrackRow(track: song, number: nil, isCurrent: false)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen.contains(song.id) ? .isSelected : [])
            }
            .listStyle(.plain)
            .searchable(text: $search)
            .navigationTitle(chosen.isEmpty ? "Add songs" : "\(chosen.count) chosen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        playlists.add(chosen, to: playlistID)
                        dismiss()
                    }
                    .disabled(chosen.isEmpty)
                }
            }
        }
    }

    private func toggle(_ id: String) {
        if let position = chosen.firstIndex(of: id) {
            chosen.remove(at: position)
        } else {
            chosen.append(id)
        }
    }
}

/// Choose which playlist to add songs to.
struct AddToPlaylistView: View {
    let trackIDs: [String]

    @EnvironmentObject private var playlists: PlaylistStore
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("New playlist") {
                    HStack {
                        TextField("Name", text: $newName)
                        Button("Create") {
                            playlists.create(newName, trackIDs: trackIDs)
                            dismiss()
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if !playlists.playlists.isEmpty {
                    Section("Your playlists") {
                        ForEach(playlists.playlists) { list in
                            Button(list.name) {
                                playlists.add(trackIDs, to: list.id)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

/// "Play next" and "Play last". They only show while music is playing or paused:
/// with nothing in the player, a tap on the song plays it.
struct QueueButtons: View {
    let tracks: [Track]
    @EnvironmentObject private var player: Player

    var body: some View {
        if player.canQueueSongs, !tracks.isEmpty {
            Button { player.playNext(tracks) } label: { Label("Play next", systemImage: "text.insert") }
            Button { player.playLast(tracks) } label: { Label("Play last", systemImage: "text.append") }
        }
    }
}

/// The menu that opens when you press and hold a song.
struct TrackMenu: ViewModifier {
    let track: Track
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var listening: ListeningStore
    @State private var isAdding = false
    @State private var isEditing = false
    @State private var confirmDelete = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if !track.isBook {
                    QueueButtons(tracks: [track])
                    Button { listening.toggleFavourite(track.id) } label: {
                        Label(listening.isFavourite(track.id) ? "Remove from Favourites" : "Add to Favourites",
                              systemImage: listening.isFavourite(track.id) ? "heart.slash" : "heart")
                    }
                    Button { isAdding = true } label: {
                        Label("Add to playlist", systemImage: "text.badge.plus")
                    }
                }
                Button { isEditing = true } label: { Label("Edit info", systemImage: "pencil") }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
            }
            .confirmationDialog("Delete \"\(track.title)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    player.forget([track])
                    Task {
                        await library.delete([track])
                        playlists.removeTracks([track.id])
                    }
                }
            } message: {
                Text("This removes the file from this device. It can't be undone.")
            }
            .sheet(isPresented: $isAdding) { AddToPlaylistView(trackIDs: [track.id]) }
            .sheet(isPresented: $isEditing) { TrackEditor(track: track) }
    }
}
