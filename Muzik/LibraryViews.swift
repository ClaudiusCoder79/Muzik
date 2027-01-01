import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var podcasts: PodcastStore
    @EnvironmentObject private var downloads: EpisodeDownloads
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var rules: RuleStore
    @Environment(\.horizontalSizeClass) private var width
    @State private var showPlayer = false
    @State private var place: Place? = .music
    @State private var tab = 0
    /// Songs or folders sent to Muzik from the Share menu, waiting for you to say where they go.
    @State private var incoming: [URL] = []
    @State private var incomingHasFolder = false
    @State private var askIncoming = false

    /// What the iPad's sidebar can show.
    enum Place: Hashable {
        case music, books, podcasts, radio, smart(SmartList), mood(Mood), rules(UUID), playlist(UUID)
    }

    var body: some View {
        Group {
            if width == .regular { sidebar } else { tabs }
        }
        .onChange(of: player.episodes) { old, new in
            downloads.episodesChanged(from: old, to: new, playing: player.current?.id)
        }
        .onChange(of: player.current?.id) { _, playing in
            downloads.deleteFinished(except: playing)
        }
        .sheet(isPresented: $showPlayer) {
            PlayerView()
        }
        .alert("Something went wrong", isPresented: hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(currentError ?? "")
        }
        .onOpenURL { received($0) }
        .alert(incomingTitle, isPresented: $askIncoming) {
            if incomingHasFolder {
                Button("Album") { addIncoming(asBooks: false, asSingles: false) }
                Button("Single songs") { addIncoming(asBooks: false, asSingles: true) }
                Button("Audiobook") { addIncoming(asBooks: true, asSingles: false) }
            } else {
                Button("Music") { addIncoming(asBooks: false, asSingles: false) }
                Button("Audiobooks") { addIncoming(asBooks: true, asSingles: false) }
            }
            Button("Cancel", role: .cancel) { forgetIncoming() }
        } message: {
            Text(incomingHasFolder
                 ? "An album keeps the folder together under Albums. Single songs go to the Songs list."
                 : "Where should it go?")
        }
    }

    private func openPlayer() { showPlayer = true }

    private var incomingTitle: String {
        if incoming.count == 1, let only = incoming.first { return "Add \"\(only.lastPathComponent)\" to Muzik?" }
        return "Add \(incoming.count) items to Muzik?"
    }

    /// A song or a folder was sent to Muzik from the Share menu, or opened with it in the Files app.
    private func received(_ url: URL) {
        guard url.isFileURL else { return }
        // Leave alone what is already in Muzik's own folders.
        let own = Folders.documents.resolvingSymlinksInPath().path
        if url.resolvingSymlinksInPath().path.hasPrefix(own + "/"), !isInInbox(url) { return }
        let hasAccess = url.startAccessingSecurityScopedResource()
        let isFolder = url.hasDirectoryPath
            || (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        if hasAccess { url.stopAccessingSecurityScopedResource() }
        incoming.append(url)
        if isFolder { incomingHasFolder = true }
        guard !askIncoming else { return }
        if showPlayer {
            // Let the player slide away first.
            showPlayer = false
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 700_000_000)
                askIncoming = true
            }
        } else {
            askIncoming = true
        }
    }

    private func addIncoming(asBooks: Bool, asSingles: Bool) {
        let urls = incoming
        incoming = []
        incomingHasFolder = false
        // Show the screen where the progress is.
        tab = asBooks ? 1 : 0
        place = asBooks ? Place.books : Place.music
        Task { await library.importItems(urls, asBooks: asBooks, asSingles: asSingles) }
    }

    private func forgetIncoming() {
        // Clear away the copies iOS made for this.
        for url in incoming where isInInbox(url) { try? FileManager.default.removeItem(at: url) }
        incoming = []
        incomingHasFolder = false
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            LibraryTab(isBooks: false, openPlayer: openPlayer)
                .tabItem { Label("Music", systemImage: "music.note") }
                .tag(0)
            LibraryTab(isBooks: true, openPlayer: openPlayer)
                .tabItem { Label("Audiobooks", systemImage: "book.closed") }
                .tag(1)
            PodcastsTab(openPlayer: openPlayer)
                .tabItem { Label("Podcasts", systemImage: "antenna.radiowaves.left.and.right") }
                .tag(2)
            RadioTab(openPlayer: openPlayer)
                .tabItem { Label("Radio", systemImage: "radio") }
                .tag(3)
        }
    }

    private var sidebar: some View {
        NavigationSplitView {
            List(selection: $place) {
                Section {
                    Label("Music", systemImage: "music.note").tag(Place.music)
                    Label("Audiobooks", systemImage: "book.closed").tag(Place.books)
                    Label("Podcasts", systemImage: "antenna.radiowaves.left.and.right").tag(Place.podcasts)
                    Label("Radio", systemImage: "radio").tag(Place.radio)
                }
                Section("Smart lists") {
                    ForEach(SmartList.allCases) { list in
                        Label(list.name, systemImage: list.icon).tag(Place.smart(list))
                    }
                    ForEach(rules.lists) { list in
                        Label(list.name, systemImage: "wand.and.stars").tag(Place.rules(list.id))
                    }
                }
                Section("Moods") {
                    ForEach(Mood.allCases) { mood in
                        Label(mood.name, systemImage: mood.icon).tag(Place.mood(mood))
                    }
                }
                if !playlists.playlists.isEmpty {
                    Section("Playlists") {
                        ForEach(playlists.playlists) { list in
                            Label(list.name, systemImage: "music.note.list").tag(Place.playlist(list.id))
                        }
                    }
                }
            }
            .navigationTitle("Muzik")
        } detail: {
            detail
        }
        .onChange(of: playlists.playlists.map(\.id)) { _, ids in
            // The open playlist was deleted.
            if case .playlist(let id) = place, !ids.contains(id) { place = .music }
        }
        .onChange(of: rules.lists.map(\.id)) { _, ids in
            if case .rules(let id) = place, !ids.contains(id) { place = .music }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch place ?? .music {
        case .music: LibraryTab(isBooks: false, openPlayer: openPlayer).id("music")
        case .books: LibraryTab(isBooks: true, openPlayer: openPlayer).id("books")
        case .podcasts: PodcastsTab(openPlayer: openPlayer)
        case .radio: RadioTab(openPlayer: openPlayer)
        case .smart(let list): withBar(SmartListView(list: list).id(list))
        case .mood(let mood): withBar(MoodView(mood: mood).id(mood))
        case .rules(let id): withBar(RuleListView(id: id).id(id))
        case .playlist(let id): withBar(PlaylistView(id: id).id(id))
        }
    }

    private func withBar(_ content: some View) -> some View {
        NavigationStack { content }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if player.showsBar { MiniPlayer(open: openPlayer) }
            }
    }

    private var currentError: String? {
        library.errorMessage ?? player.errorMessage ?? podcasts.errorMessage ?? downloads.errorMessage
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { !showPlayer && currentError != nil },
            set: { isShown in
                if !isShown {
                    library.errorMessage = nil
                    player.errorMessage = nil
                    podcasts.errorMessage = nil
                    downloads.errorMessage = nil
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
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var rules: RuleStore
    @State private var isMakingRules = false
    @State private var showDuplicates = false
    @State private var search = ""
    @State private var show = MusicSection.albums
    @State private var isNamingPlaylist = false
    @State private var newName = ""
    @State private var showSettings = false
    @State private var isSelecting = false
    @State private var chosen: Set<String> = []
    @State private var toDelete: [MediaGroup] = []
    @State private var songsToDelete: [Track] = []
    @State private var confirmDelete = false
    @State private var isImporting = false
    @AppStorage("listMusic") private var listMusic = false
    @AppStorage("listBooks") private var listBooks = false

    private var isList: Bool { isBooks ? listBooks : listMusic }
    private var columns: [GridItem] {
        isList ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)]
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(isBooks ? "Audiobooks" : "Music")
                .navigationDestination(for: MediaGroup.self) { CollectionView(start: $0) }
                .navigationDestination(for: ArtistID.self) { ArtistView(id: $0.id) }
                .navigationDestination(for: UUID.self) { PlaylistView(id: $0) }
                .navigationDestination(for: SmartList.self) { SmartListView(list: $0) }
                .navigationDestination(for: RuleListID.self) { RuleListView(id: $0.id) }
                .navigationDestination(for: MoodsPage.self) { _ in MoodsView() }
                .navigationDestination(for: Mood.self) { MoodView(mood: $0) }
                .searchable(text: $search)
                .refreshable { await library.scan() }
                .toolbar { tools }
                .confirmationDialog(deleteTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { deleteChosen() }
                } message: {
                    Text("This removes the files from this device. It can't be undone.")
                }
                .sheet(isPresented: $showSettings) { SettingsView() }
                .sheet(isPresented: $isMakingRules) { RuleEditor(start: RuleList()) }
                .sheet(isPresented: $showDuplicates) { DuplicatesView() }
                .alert("New playlist", isPresented: $isNamingPlaylist) {
                    TextField("Name", text: $newName)
                    Button("Create") { playlists.create(newName) }
                    Button("Cancel", role: .cancel) {}
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.showsBar { MiniPlayer(open: openPlayer) }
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
        if isBooks ? library.books.isEmpty : library.hasNoMusic, show != .playlists {
            ScrollView {
                EmptyLibrary(isBooks: isBooks, status: library.status)
                    .containerRelativeFrame(.vertical)
            }
        } else if show == .artists && !isBooks {
            artistList
        } else if show == .songs && !isBooks {
            songList
        } else if show == .playlists && !isBooks {
            playlistList
        } else {
            grid
        }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !isBooks { songPicker }
                scanStatus
                if !isBooks, library.albums.isEmpty {
                    Text("No albums yet. Songs that aren't in an album are under Songs.")
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: columns, spacing: isList ? 10 : 20) {
                    ForEach(collections) { item in
                        if isSelecting {
                            Button { toggle(item.id) } label: {
                                cell(item)
                                    .overlay(alignment: isList ? .trailing : .topTrailing) {
                                        checkmark(chosen.contains(item.id))
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(chosen.contains(item.id) ? .isSelected : [])
                        } else {
                            NavigationLink(value: item) { cell(item) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    if !item.isBook { QueueButtons(tracks: item.tracks) }
                                    Button(role: .destructive) { ask([item]) } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    @ToolbarContentBuilder
    private var tools: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button("Delete (\(chosen.count))", role: .destructive) { askChosen() }
                    .tint(.red)
                    .disabled(chosen.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { stopSelecting() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(hasChosenAll ? "None" : "All") {
                    chosen = hasChosenAll ? [] : Set(selectable)
                }
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                // Songs and playlists are always lists.
                if isBooks || show == .albums {
                    LayoutButton(isList: isBooks ? $listBooks : $listMusic)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { isImporting = true } label: { Label("Add files", systemImage: "plus") }
            }
            ToolbarItem(placement: .topBarTrailing) { optionsMenu }
        }
    }

    @ViewBuilder
    private func cell(_ item: MediaGroup) -> some View {
        if isList { CollectionRow(item: item) } else { CollectionTile(item: item) }
    }

    private var optionsMenu: some View {
        Menu {
            if selectsSongs {
                Button { isSelecting = true } label: {
                    Label("Select songs to delete", systemImage: "checkmark.circle")
                }
            } else {
                Button {
                    show = .albums
                    isSelecting = true
                } label: {
                    Label(isBooks ? "Select books to delete" : "Select albums to delete", systemImage: "checkmark.circle")
                }
            }
            Button { library.findMissingArtwork(again: true) } label: {
                Label("Look for artwork now", systemImage: "photo.badge.arrow.down")
            }
            if !isBooks {
                Button { showDuplicates = true } label: {
                    Label("Find duplicates", systemImage: "square.on.square")
                }
            }
            Button { showSettings = true } label: { Label("Settings and backup", systemImage: "gearshape") }
        } label: {
            Label("Options", systemImage: "ellipsis.circle")
        }
    }

    private func checkmark(_ isChosen: Bool) -> some View {
        Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
            .font(.title2)
            .symbolRenderingMode(.palette)
            .foregroundStyle(isList && !isChosen ? Color.secondary : Color.white, isChosen ? Color.brand : (isList ? Color.secondary : Color.white))
            .shadow(radius: isList ? 0 : 3)
            .padding(8)
    }

    private var deleteTitle: String {
        if songsToDelete.count == 1, let only = songsToDelete.first { return "Delete \"\(only.title)\"?" }
        if !songsToDelete.isEmpty { return "Delete \(songsToDelete.count) songs?" }
        if toDelete.count == 1, let only = toDelete.first { return "Delete \"\(only.title)\"?" }
        return "Delete \(toDelete.count) \(isBooks ? "books" : "albums")?"
    }

    /// On the Songs list you choose songs. Everywhere else you choose albums or books.
    private var selectsSongs: Bool { !isBooks && show == .songs }

    /// Everything that can be chosen on the list that is showing.
    private var selectable: [String] {
        selectsSongs ? matchingSongs.map(\.id) : collections.map(\.id)
    }

    private var hasChosenAll: Bool { !selectable.isEmpty && chosen.count >= selectable.count }

    private func askChosen() {
        if selectsSongs {
            toDelete = []
            songsToDelete = library.songs.filter { chosen.contains($0.id) }
            confirmDelete = true
        } else {
            ask(collections.filter { chosen.contains($0.id) })
        }
    }

    private func toggle(_ id: String) {
        if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) }
    }

    private func ask(_ groups: [MediaGroup]) {
        songsToDelete = []
        toDelete = groups
        confirmDelete = true
    }

    private func stopSelecting() {
        isSelecting = false
        chosen = []
    }

    private func deleteChosen() {
        let tracks = songsToDelete.isEmpty ? toDelete.flatMap(\.tracks) : songsToDelete
        songsToDelete = []
        stopSelecting()
        player.forget(tracks)
        Task {
            await library.delete(tracks)
            playlists.removeTracks(Set(tracks.map(\.id)))
        }
    }

    private var artistList: some View {
        let artists = library.artists.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
        return List {
            Section {
                songPicker
                scanStatus
                if artists.isEmpty, !search.isEmpty {
                    Text("No artists found.").foregroundStyle(.secondary)
                }
            }
            .listRowSeparator(.hidden)
            ForEach(artists) { artist in
                NavigationLink(value: ArtistID(id: artist.id)) { ArtistRow(artist: artist) }
                    .contextMenu { QueueButtons(tracks: artist.songs) }
            }
        }
        .listStyle(.plain)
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
                if library.songs.isEmpty {
                    Text("Songs that aren't in an album show here. Albums keep their own songs.")
                        .foregroundStyle(.secondary)
                }
            }
            .listRowSeparator(.hidden)
            ForEach(songs) { song in
                if isSelecting {
                    Button { toggle(song.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: chosen.contains(song.id) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(chosen.contains(song.id) ? Color.brand : Color.secondary)
                            TrackRow(track: song, number: nil, isCurrent: false)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen.contains(song.id) ? .isSelected : [])
                } else {
                    Button {
                        player.play(songs, startAt: songs.firstIndex(of: song) ?? 0)
                    } label: {
                        TrackRow(track: song, number: nil, isCurrent: player.current?.id == song.id)
                    }
                    .buttonStyle(.plain)
                    .modifier(TrackMenu(track: song))
                }
            }
        }
        .listStyle(.plain)
    }

    private var playlistList: some View {
        List {
            Section {
                songPicker
                Button {
                    newName = ""
                    isNamingPlaylist = true
                } label: {
                    Label("New playlist", systemImage: "plus")
                }
                Button { isMakingRules = true } label: {
                    Label("New smart playlist", systemImage: "wand.and.stars")
                }
            }
            .listRowSeparator(.hidden)
            if search.isEmpty {
                NavigationLink(value: MoodsPage()) {
                    HStack(spacing: 12) {
                        Image(systemName: "face.smiling")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(LinearGradient(colors: [.pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Moods")
                            Text("Love, Morning, Happy day, Chill out…").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                ForEach(SmartList.allCases) { list in
                    NavigationLink(value: list) {
                        HStack(spacing: 12) {
                            Image(systemName: list.icon)
                                .font(.title3)
                                .foregroundStyle(Color.brand)
                                .frame(width: 52, height: 52)
                                .background(Color(.secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Text(list.name)
                        }
                    }
                }
            }
            ForEach(rules.lists.filter { search.isEmpty || $0.name.localizedStandardContains(search) }) { list in
                NavigationLink(value: RuleListID(id: list.id)) {
                    HStack(spacing: 12) {
                        Image(systemName: "wand.and.stars")
                            .font(.title3)
                            .foregroundStyle(Color.brand)
                            .frame(width: 52, height: 52)
                            .background(Color(.secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text(list.name).lineLimit(1)
                    }
                }
            }
            ForEach(playlists.playlists.filter { search.isEmpty || $0.name.localizedStandardContains(search) }) { list in
                NavigationLink(value: list.id) {
                    HStack(spacing: 12) {
                        ArtworkView(name: list.trackIDs.lazy.compactMap { library.byID[$0]?.artwork }.first, corner: 6)
                            .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(list.name).lineLimit(1)
                            Text("\(list.trackIDs.count) songs").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private var songPicker: some View {
        Picker("Show", selection: $show) {
            Text("Albums").tag(MusicSection.albums)
            Text("Artists").tag(MusicSection.artists)
            Text("Songs").tag(MusicSection.songs)
            Text("Playlists").tag(MusicSection.playlists)
        }
        .pickerStyle(.segmented)
        // Finish choosing what to delete before changing lists.
        .disabled(isSelecting)
    }

    @ViewBuilder
    private var scanStatus: some View {
        if let status = library.status ?? library.artworkStatus {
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

enum MusicSection { case albums, artists, songs, playlists }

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
                Text("Tap + to add files, share a folder to Muzik from the Files app, or copy them into the \(isBooks ? "Audiobooks" : "Music") folder from your computer.")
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

/// The same album or book as one line.
struct CollectionRow: View {
    let item: MediaGroup
    @EnvironmentObject private var player: Player

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(name: item.artwork, isBook: item.isBook, corner: 8).frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.body.weight(.semibold)).lineLimit(1)
                if !item.artist.isEmpty {
                    Text(item.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if item.isBook, let fraction = player.fraction(of: item) {
                    ProgressView(value: fraction).accessibilityLabel("Listened")
                } else {
                    Text(details).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var details: String {
        let length = lengthText(item.duration)
        if item.isBook { return length }
        return (item.tracks.count == 1 ? "1 song" : "\(item.tracks.count) songs") + " · " + length
    }
}

/// Switches between tiles and a list.
struct LayoutButton: View {
    @Binding var isList: Bool

    var body: some View {
        Button { isList.toggle() } label: {
            Label(isList ? "Show as tiles" : "Show as a list", systemImage: isList ? "square.grid.2x2" : "list.bullet")
        }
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
    let start: MediaGroup

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var playlists: PlaylistStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var isAdding = false
    @State private var isEditing = false
    @State private var isChoosingArtwork = false
    @State private var showBookmarks = false
    @EnvironmentObject private var listening: ListeningStore

    /// The latest version, so edits show straight away.
    private var collection: MediaGroup { library.group(containing: start.tracks.first?.id) ?? start }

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
                .modifier(TrackMenu(track: track))
            }
        }
        .listStyle(.plain)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isAdding) { AddToPlaylistView(trackIDs: collection.tracks.map(\.id)) }
        .sheet(isPresented: $isEditing) { GroupEditor(group: collection) }
        .sheet(isPresented: $showBookmarks) {
            BookmarksView(bookID: collection.id, place: nil) { mark in
                player.playBook(collection, trackID: mark.trackID, time: mark.time)
            }
        }
        .sheet(isPresented: $isChoosingArtwork) { ArtworkChooser(group: collection) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                moreMenu
            }
        }
        .confirmationDialog("Delete \"\(collection.title)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(collection.tracks.count) file(s)", role: .destructive) {
                let group = collection
                change(group) {
                    await library.delete(group.tracks)
                    playlists.removeTracks(Set(group.tracks.map(\.id)))
                }
            }
        } message: {
            Text("This removes the files from this device. It can't be undone.")
        }
    }

    private var moreMenu: some View {
        Menu {
            if !collection.isBook {
                QueueButtons(tracks: collection.tracks)
                Button { isAdding = true } label: {
                    Label("Add to playlist", systemImage: "text.badge.plus")
                }
            } else {
                Button { showBookmarks = true } label: { Label("Bookmarks", systemImage: "bookmark") }
            }
            Button { isEditing = true } label: { Label("Edit info", systemImage: "pencil") }
            Button { isChoosingArtwork = true } label: { Label("Change artwork", systemImage: "photo") }
            Button {
                let group = collection
                change(group) {
                    let moved = await library.move(group, toBooks: !group.isBook)
                    playlists.renameTracks(moved)
                    listening.renameTracks(moved)
                }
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

    private func change(_ group: MediaGroup, _ work: @escaping @MainActor () async -> Void) {
        player.forget(group.tracks)
        dismiss()
        Task { await work() }
    }
}
