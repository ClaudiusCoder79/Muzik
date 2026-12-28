import SwiftUI
import UniformTypeIdentifiers

/// Everything Muzik remembers that isn't in your music files.
struct Backup: Codable {
    var version = 1
    var date = Date()
    var playlists: [Playlist]
    var edits: [String: TrackEdit]
    var artwork: [String: Data]
    var podcasts: [Podcast]
    var episodes: [String: EpisodeState]
    var bookProgress: [String: BookProgress]
    var upNext: [Track]
    /// Missing in backups made before version 1.8.
    var stations: [Station]?
    /// Missing in backups made before version 2.0.
    var listening: ListeningStore.Saved?
    /// Missing in backups made before version 2.3.
    var rules: [RuleList]?
}

struct BackupFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var playlists: PlaylistStore
    @EnvironmentObject private var rules: RuleStore
    @EnvironmentObject private var podcasts: PodcastStore
    @EnvironmentObject private var stations: StationStore
    @EnvironmentObject private var listening: ListeningStore
    @AppStorage(Theme.key) private var theme = Theme.system
    @AppStorage(Player.evenVolumeKey) private var evenVolume = true
    @AppStorage(LyricsView.key) private var lyricsOn = true
    @AppStorage(Player.smartRewindKey) private var smartRewind = true
    @AppStorage(Player.crossfadeKey) private var crossfade = 0
    @AppStorage(Player.skipSilenceKey) private var skipSilence = false
    @AppStorage(Player.bassSwapKey) private var bassSwap = true
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Library.autoArtworkKey) private var autoArtwork = true
    @AppStorage("autoDeleteEpisodes") private var autoDelete = true
    @AppStorage(PodcastStore.autoRefreshKey) private var autoRefresh = true
    @AppStorage("lastBackup") private var lastBackup = 0.0
    @State private var file: BackupFile?
    @State private var isSaving = false
    @State private var isChoosing = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                }
                RenewalSection()
                Section {
                    Picker("Theme", selection: $theme) {
                        ForEach(Theme.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Theme")
                } footer: {
                    Text("System follows your iPhone's own light or dark setting.")
                }
                Section {
                    Toggle("Download missing artwork", isOn: $autoArtwork)
                    Toggle("Even volume", isOn: $evenVolume)
                        .onChange(of: evenVolume) { player.applyVolume() }
                    Picker("Between songs", selection: $crossfade) {
                        Text("Off").tag(0)
                        Text("Mix on the beat").tag(Player.mixValue)
                        ForEach([2, 4, 6, 8, 10, 12], id: \.self) { Text("Crossfade \($0) seconds").tag($0) }
                    }
                    if crossfade == Player.mixValue { Toggle("Swap the bass in mixes", isOn: $bassSwap) }
                    Toggle("Smart rewind in audiobooks", isOn: $smartRewind)
                } header: {
                    Text("Music and audiobooks")
                } footer: {
                    Text("Even volume turns loud songs down to match quiet ones. It only works on files with ReplayGain tags. "
                        + "Mix on the beat joins songs like a DJ: it skips quiet starts and endings, and matches the speed and the beat "
                        + "when the two songs are close enough. If not, you hear a short fade. An album played in order still runs straight on. "
                        + "Smart rewind goes back 10 to 30 seconds when you return to a book after a break.")
                }
                Section {
                    Toggle("Skip silences", isOn: $skipSilence)
                        .onChange(of: skipSilence) { player.skipSilenceChanged() }
                } footer: {
                    Text("Hurries through the pauses in audiobooks and podcasts. Episodes must be downloaded first. It's also in the player's speed menu.")
                }
                Section {
                    Toggle("Lyrics", isOn: $lyricsOn)
                } footer: {
                    Text("Adds a lyrics button to the player. When you open the lyrics, the song's title and artist are sent to LRCLIB, a free lyrics library.")
                }
                Section {
                    Toggle("Look for new episodes when Muzik opens", isOn: $autoRefresh)
                    Toggle("Delete episodes after playing", isOn: $autoDelete)
                } header: {
                    Text("Podcasts")
                } footer: {
                    Text("Only the downloaded file is deleted. You can still play the episode again or download it again.")
                }
                Section {
                    Button { makeBackup() } label: { Label("Back up now", systemImage: "square.and.arrow.up") }
                    Button { isChoosing = true } label: {
                        Label("Restore a backup", systemImage: "arrow.counterclockwise")
                    }
                    .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.json]) { restore($0) }
                    if let message { Text(message).foregroundStyle(.secondary) }
                } header: {
                    Text("Backup")
                } footer: {
                    Text(backupNote)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .fileExporter(isPresented: $isSaving, document: file, contentType: .json,
                          defaultFilename: "Muzik backup " + Date().formatted(.iso8601.year().month().day())) { result in
                switch result {
                case .success:
                    lastBackup = Date().timeIntervalSince1970
                    message = "Backup saved."
                case .failure:
                    message = "The backup wasn't saved. Try again."
                }
                file = nil
            }
        }
    }

    private var backupNote: String {
        let last = lastBackup > 0
            ? "Last backup: " + Date(timeIntervalSince1970: lastBackup).formatted(date: .abbreviated, time: .shortened)
            : "You haven't made a backup yet."
        return "Saves your playlists, favourites, bookmarks, edits, covers, podcasts, radio stations and your place in books and episodes. "
            + "Your music and audiobook files aren't included. Save it in iCloud Drive, so it's safe if Muzik is deleted. "
            + last
    }

    private func makeBackup() {
        message = nil
        player.saveState()
        let edits = library.allEdits
        var artwork: [String: Data] = [:]
        for name in Set(edits.values.compactMap(\.artwork)) {
            artwork[name] = try? Data(contentsOf: Folders.artwork.appendingPathComponent(name))
        }
        // Episode lists load again from the internet, so they aren't needed.
        let shows = podcasts.podcasts.map { show -> Podcast in
            var show = show
            show.episodes = []
            show.artwork = nil
            return show
        }
        let backup = Backup(playlists: playlists.playlists, edits: edits, artwork: artwork, podcasts: shows,
                            episodes: player.episodes, bookProgress: player.progress, upNext: player.upNext,
                            stations: stations.stations, listening: listening.saved, rules: rules.lists)
        guard let data = try? JSONEncoder().encode(backup) else {
            message = "The backup couldn't be made."
            return
        }
        file = BackupFile(data: data)
        isSaving = true
    }

    private func restore(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let backup = try? JSONDecoder().decode(Backup.self, from: data) else {
            message = "That file isn't a Muzik backup."
            return
        }
        library.restore(edits: backup.edits, artwork: backup.artwork)
        playlists.restore(backup.playlists)
        player.restore(progress: backup.bookProgress, episodes: backup.episodes, upNext: backup.upNext)
        podcasts.restore(backup.podcasts)
        if let saved = backup.stations { stations.restore(saved) }
        if let saved = backup.listening { listening.restore(saved) }
        if let saved = backup.rules { rules.restore(saved) }
        message = "Backup restored."
    }
}
