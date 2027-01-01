import SwiftUI

/// The identity of an artist, for opening their page.
struct ArtistID: Hashable { let id: String }

struct ArtistRow: View {
    let artist: ArtistGroup

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(name: artist.artwork, corner: 6)
                .frame(width: 52, height: 52)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(artist.name).lineLimit(1)
                Text(details).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var details: String {
        let songs = artist.songs.count == 1 ? "1 song" : "\(artist.songs.count) songs"
        guard !artist.albums.isEmpty else { return songs }
        return (artist.albums.count == 1 ? "1 album" : "\(artist.albums.count) albums") + " · " + songs
    }
}

/// One artist: their albums, then every song, also those on compilations.
struct ArtistView: View {
    let id: String

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @State private var isAdding = false

    private var artist: ArtistGroup? { library.artists.first { $0.id == id } }

    var body: some View {
        let songs = artist?.songs ?? []
        List {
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
            .listRowSeparator(.hidden)
            if songs.isEmpty {
                Text("There are no songs by this artist any more.").foregroundStyle(.secondary)
            }
            if let albums = artist?.albums, !albums.isEmpty {
                Section("Albums") {
                    ForEach(albums) { album in
                        NavigationLink(value: album) { CollectionRow(item: album) }
                            .contextMenu { QueueButtons(tracks: album.tracks) }
                    }
                }
            }
            if !songs.isEmpty {
                Section("Songs") {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { position, song in
                        Button { player.play(songs, startAt: position) } label: { row(song) }
                            .buttonStyle(.plain)
                            .modifier(TrackMenu(track: song))
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(artist?.name ?? "")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    QueueButtons(tracks: songs)
                    Button { isAdding = true } label: { Label("Add to playlist", systemImage: "text.badge.plus") }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .disabled(songs.isEmpty)
            }
        }
        .sheet(isPresented: $isAdding) { AddToPlaylistView(trackIDs: songs.map(\.id)) }
    }

    /// The artist is known here, so the album is more use under the title.
    private func row(_ song: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkView(name: song.artwork, corner: 6).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .lineLimit(1)
                    .foregroundStyle(player.current?.id == song.id ? Color.brand : Color.primary)
                let more = subtitle(song)
                if !more.isEmpty { Text(more).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Text(clockText(song.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    /// The full artist name too if it's a duet.
    private func subtitle(_ song: Track) -> String {
        let isDuet = id != ArtistSorter.unknown && plainName(song.artist) != id
        return [isDuet ? song.artist : "", song.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
