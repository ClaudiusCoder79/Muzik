import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @State private var showPlayer = false

    var body: some View {
        TabView {
            LibraryTab(isBooks: false, openPlayer: { showPlayer = true })
                .tabItem { Label("Music", systemImage: "music.note") }
            LibraryTab(isBooks: true, openPlayer: { showPlayer = true })
                .tabItem { Label("Audiobooks", systemImage: "book.closed") }
        }
        .sheet(isPresented: $showPlayer) {
            PlayerView()
        }
        .alert("Something went wrong", isPresented: hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.errorMessage ?? player.errorMessage ?? "")
        }
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { library.errorMessage != nil || player.errorMessage != nil },
            set: { isShown in
                if !isShown {
                    library.errorMessage = nil
                    player.errorMessage = nil
                }
            }
        )
    }
}

/// The Music tab and the Audiobooks tab share this screen.
struct LibraryTab: View {
    let isBooks: Bool
    let openPlayer: () -> Void

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @State private var search = ""
    @State private var showSongs = false
    @State private var isImporting = false

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)]

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(isBooks ? "Audiobooks" : "Music")
                .navigationDestination(for: MediaGroup.self) { CollectionView(collection: $0) }
                .searchable(text: $search)
                .refreshable { await library.scan() }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { isImporting = true } label: { Label("Add files", systemImage: "plus") }
                    }
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.current != nil { MiniPlayer(open: openPlayer) }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.audio, .folder],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                Task { await library.importItems(urls, asBooks: isBooks) }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if (isBooks ? library.books : library.albums).isEmpty {
            ScrollView {
                EmptyLibrary(isBooks: isBooks, status: library.status)
                    .containerRelativeFrame(.vertical)
            }
        } else if showSongs && !isBooks {
            songList
        } else {
            grid
        }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !isBooks { songPicker }
                scanStatus
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(collections) { item in
                        NavigationLink(value: item) { CollectionTile(item: item) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    private var songList: some View {
        let songs = matchingSongs
        return List {
            Section {
                songPicker
                scanStatus
                Button { player.play(songs, shuffled: true) } label: {
                    Label("Shuffle all", systemImage: "shuffle")
                }
                .disabled(songs.isEmpty)
            }
            .listRowSeparator(.hidden)
            ForEach(songs) { song in
                Button {
                    player.play(songs, startAt: songs.firstIndex(of: song) ?? 0)
                } label: {
                    TrackRow(track: song, number: nil, isCurrent: player.current?.id == song.id)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
    }

    private var songPicker: some View {
        Picker("Show", selection: $showSongs) {
            Text("Albums").tag(false)
            Text("Songs").tag(true)
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private var scanStatus: some View {
        if let status = library.status {
            HStack(spacing: 8) {
                ProgressView()
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var collections: [MediaGroup] {
        let all = isBooks ? library.books : library.albums
        guard !search.isEmpty else { return all }
        return all.filter { item in
            item.title.localizedStandardContains(search)
                || item.artist.localizedStandardContains(search)
                || item.tracks.contains { $0.title.localizedStandardContains(search) }
        }
    }

    private var matchingSongs: [Track] {
        guard !search.isEmpty else { return library.songs }
        return library.songs.filter {
            $0.title.localizedStandardContains(search)
                || $0.artist.localizedStandardContains(search)
                || $0.album.localizedStandardContains(search)
        }
    }
}

struct EmptyLibrary: View {
    let isBooks: Bool
    let status: String?

    var body: some View {
        if let status {
            ProgressView(status)
        } else {
            ContentUnavailableView {
                Label(isBooks ? "No audiobooks yet" : "No music yet",
                      systemImage: isBooks ? "book.closed" : "music.note")
            } description: {
                Text("Tap + to add files, or copy them into the \(isBooks ? "Audiobooks" : "Music") folder from your computer.")
            }
        }
    }
}

struct CollectionTile: View {
    let item: MediaGroup
    @EnvironmentObject private var player: Player

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ArtworkView(name: item.artwork, isBook: item.isBook)
            if item.isBook, let fraction = player.fraction(of: item) {
                ProgressView(value: fraction)
                    .accessibilityLabel("Listened")
            }
            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            if !item.artist.isEmpty {
                Text(item.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

struct TrackRow: View {
    let track: Track
    let number: Int?
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 12) {
            if let number {
                Text("\(number)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 24)
            } else {
                ArtworkView(name: track.artwork, corner: 6).frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .lineLimit(1)
                    .foregroundStyle(isCurrent ? Color.brand : Color.primary)
                if !track.artist.isEmpty {
                    Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(clockText(track.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

/// One album or one book.
struct CollectionView: View {
    let collection: MediaGroup

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        List {
            header
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
            ForEach(Array(collection.tracks.enumerated()), id: \.element.id) { position, track in
                Button { play(position) } label: {
                    TrackRow(track: track, number: position + 1, isCurrent: player.current?.id == track.id)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        change { await library.move(collection, toBooks: !collection.isBook) }
                    } label: {
                        Label(collection.isBook ? "Move to Music" : "Move to Audiobooks", systemImage: "folder")
                    }
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Delete \"\(collection.title)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(collection.tracks.count) file(s)", role: .destructive) {
                change { await library.delete(collection.tracks) }
            }
        } message: {
            Text("This removes the files from this device. It can't be undone.")
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            ArtworkView(name: collection.artwork, isBook: collection.isBook, corner: 14)
                .frame(maxWidth: 240)
            VStack(spacing: 4) {
                Text(collection.title).font(.title2.bold()).multilineTextAlignment(.center)
                if !collection.artist.isEmpty {
                    Text(collection.artist).foregroundStyle(.secondary)
                }
                Text(lengthText(collection.duration)).font(.footnote).foregroundStyle(.secondary)
            }
            if collection.isBook {
                Button { player.playBook(collection) } label: {
                    Label(player.progress[collection.id] == nil ? "Start listening" : "Continue",
                          systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else {
                HStack(spacing: 12) {
                    Button { player.play(collection.tracks) } label: {
                        Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { player.play(collection.tracks, shuffled: true) } label: {
                        Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .controlSize(.large)
        .frame(maxWidth: 420)
        .padding(.vertical, 8)
    }

    private func play(_ position: Int) {
        if collection.isBook {
            player.playBook(collection, startAt: position)
        } else {
            player.play(collection.tracks, startAt: position)
        }
    }

    private func change(_ work: @escaping @MainActor () async -> Void) {
        player.forget(collection.tracks)
        dismiss()
        Task { await work() }
    }
}
