import SwiftUI

/// Where the moods are, on the iPhone.
struct MoodsPage: Hashable {}

extension Mood {
    fileprivate var colours: [Color] {
        switch self {
        case .love: return [.pink, .red]
        case .morning: return [.yellow, .orange]
        case .happy: return [.orange, .pink]
        case .evening: return [.purple, .orange]
        case .night: return [.indigo, .black]
        case .chill: return [.mint, .teal]
        case .holidays: return [.cyan, .blue]
        case .christmas: return [.red, .green]
        }
    }
}

struct MoodsView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var moods: MoodStore

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(Mood.allCases) { mood in
                        NavigationLink(value: mood) { tile(mood) }.buttonStyle(.plain)
                    }
                }
                MoodProgress()
                Text("Muzik listens to a little of each song and also looks at titles and genres. It's a good guess, not a perfect one. "
                    + "Nothing leaves this device.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle("Moods")
        .onAppear { moods.start(library.allSongs) }
    }

    private func tile(_ mood: Mood) -> some View {
        VStack(alignment: .leading) {
            Image(systemName: mood.icon).font(.title)
            Spacer(minLength: 20)
            Text(mood.name).font(.headline)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
        .background(LinearGradient(colors: mood.colours, startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// Shows how far Muzik is with listening to the library.
private struct MoodProgress: View {
    @EnvironmentObject private var moods: MoodStore

    var body: some View {
        if let progress = moods.progress {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
                Text("Listening to your songs: \(progress.done) of \(progress.total). The playlists get better as it goes. "
                    + "Keep Muzik open, or play some music.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct MoodView: View {
    let mood: Mood

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var moods: MoodStore
    @State private var songs: [Track] = []
    @State private var isReady = false
    @State private var isSaved = false

    var body: some View {
        List {
            HStack(spacing: 12) {
                Button { player.play(songs) } label: {
                    Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button { change() } label: {
                    Label("New songs", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .disabled(songs.isEmpty)
            .listRowSeparator(.hidden)
            if moods.progress != nil { MoodProgress().listRowSeparator(.hidden) }
            if isReady, songs.isEmpty {
                Text(emptyText).foregroundStyle(.secondary).listRowSeparator(.hidden)
            }
            ForEach(songs) { song in
                Button {
                    player.play(songs, startAt: songs.firstIndex(of: song) ?? 0)
                } label: {
                    TrackRow(track: song, number: nil, isCurrent: player.current?.id == song.id)
                }
                .buttonStyle(.plain)
                .modifier(TrackMenu(track: song))
                .swipeActions {
                    Button("Not " + mood.name) { hide(song) }.tint(.orange)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(mood.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    playlists.create(mood.name, trackIDs: songs.map(\.id))
                    isSaved = true
                } label: {
                    Label("Save as playlist", systemImage: "square.and.arrow.down")
                }
                .disabled(songs.isEmpty)
            }
        }
        .alert("Saved", isPresented: $isSaved) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("These songs are now an ordinary playlist called \"\(mood.name)\". You can change it as you like, and it won't change by itself.")
        }
        .task {
            moods.start(library.allSongs)
            if !isReady { await refresh() }
        }
        .onChange(of: moods.progress?.done) { _, done in
            // Leave a good list alone while someone is looking at it.
            if done == nil || songs.count < 15 { Task { await refresh() } }
        }
    }

    private var emptyText: String {
        if moods.progress != nil { return "Muzik is still listening to your songs. Some will show here soon." }
        switch mood {
        case .love: return "Love songs are found by their title or genre, and none were found."
        case .christmas: return "Christmas songs are found by their title, album or genre, and none were found."
        default: return "Add some music first."
        }
    }

    private func refresh() async {
        songs = await moods.songs(for: mood, from: library.allSongs)
        isReady = true
    }

    private func change() {
        moods.newSelection(mood)
        Task { await refresh() }
    }

    private func hide(_ song: Track) {
        moods.hide(song.id, from: mood)
        songs.removeAll { $0.id == song.id }
    }
}
