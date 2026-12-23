import AppIntents

// What Siri and the Shortcuts app can ask Muzik to do.
// These run without opening the app, so they work from an automation too.

struct StationEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Radio station"
    static var defaultQuery = StationQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct StationQuery: EntityStringQuery {
    @MainActor
    private var all: [StationEntity] {
        Services.shared.stations.stations.map { StationEntity(id: $0.id, name: $0.name) }
    }

    @MainActor
    func entities(for identifiers: [String]) async throws -> [StationEntity] {
        all.filter { identifiers.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [StationEntity] {
        all.filter { $0.name.localizedStandardContains(string) }
    }

    @MainActor
    func suggestedEntities() async throws -> [StationEntity] { all }
}

struct PlaylistEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static var defaultQuery = PlaylistQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct PlaylistQuery: EntityStringQuery {
    /// Smart lists first, then the user's own.
    @MainActor
    private var all: [PlaylistEntity] {
        SmartList.allCases.map { PlaylistEntity(id: $0.rawValue, name: $0.name) }
            + Services.shared.playlists.playlists.map { PlaylistEntity(id: $0.id.uuidString, name: $0.name) }
    }

    @MainActor
    func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
        all.filter { identifiers.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlaylistEntity] {
        all.filter { $0.name.localizedStandardContains(string) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PlaylistEntity] { all }
}

enum MuzikIntentError: Error, CustomLocalizedStringResourceConvertible {
    case noStation, noSongs, noBook, notPlaying

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noStation: return "That station isn't in Muzik any more."
        case .noSongs: return "There are no songs in that playlist."
        case .noBook: return "You haven't started a book in Muzik yet."
        case .notPlaying: return "Muzik couldn't start playing. Check the internet connection."
        }
    }
}

/// Waits until sound has started, so iOS doesn't put Muzik to sleep before then.
@MainActor
private func waitForSound(seconds: Int) async throws {
    let player = Services.shared.player
    for _ in 0..<(seconds * 2) {
        try await Task.sleep(for: .milliseconds(500))
        if !player.isPlaying { break }
        if !player.isConnecting { return }
    }
    if !player.isPlaying { throw MuzikIntentError.notPlaying }
}

struct PlayStationIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play a radio station"
    static var description = IntentDescription("Starts one of your radio stations in Muzik.")

    @Parameter(title: "Station")
    var station: StationEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$station)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let services = Services.shared
        guard let found = services.stations.stations.first(where: { $0.id == station.id }) else {
            throw MuzikIntentError.noStation
        }
        services.player.playRadio(found.track)
        try await waitForSound(seconds: 20)
        return .result()
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play a playlist"
    static var description = IntentDescription("Plays a playlist or a smart list in Muzik.")

    @Parameter(title: "Playlist")
    var playlist: PlaylistEntity

    @Parameter(title: "Shuffle", default: false)
    var isShuffled: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$playlist)") { \.$isShuffled }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let services = Services.shared
        let songs: [Track]
        if let smart = SmartList(rawValue: playlist.id) {
            songs = smart.songs(library: services.library, listening: services.listening)
        } else {
            let own = UUID(uuidString: playlist.id).flatMap { services.playlists.playlist($0) }
            songs = (own?.trackIDs ?? []).compactMap { services.library.byID[$0] }
        }
        guard !songs.isEmpty else { throw MuzikIntentError.noSongs }
        services.player.play(songs, shuffled: isShuffled)
        try await waitForSound(seconds: 2)
        return .result()
    }
}

struct ContinueBookIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Continue my book"
    static var description = IntentDescription("Carries on with the audiobook you listened to last.")

    @MainActor
    func perform() async throws -> some IntentResult {
        let services = Services.shared
        guard let book = services.player.lastBook(in: services.library.books) else { throw MuzikIntentError.noBook }
        services.player.playBook(book)
        try await waitForSound(seconds: 2)
        return .result()
    }
}

struct StopIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Stop playing"
    static var description = IntentDescription("Stops whatever Muzik is playing.")

    @MainActor
    func perform() async throws -> some IntentResult {
        if Services.shared.player.isPlaying { Services.shared.player.pause() }
        return .result()
    }
}

struct MuzikShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayStationIntent(),
                    phrases: ["Play \(\.$station) in \(.applicationName)",
                              "Start \(\.$station) in \(.applicationName)",
                              "Play the radio in \(.applicationName)"],
                    shortTitle: "Play radio", systemImageName: "radio")
        AppShortcut(intent: PlayPlaylistIntent(),
                    phrases: ["Play \(\.$playlist) in \(.applicationName)",
                              "Play my \(\.$playlist) in \(.applicationName)",
                              "Play a playlist in \(.applicationName)"],
                    shortTitle: "Play playlist", systemImageName: "music.note.list")
        AppShortcut(intent: ContinueBookIntent(),
                    phrases: ["Continue my book in \(.applicationName)",
                              "Play my book in \(.applicationName)"],
                    shortTitle: "Continue book", systemImageName: "book")
        AppShortcut(intent: StopIntent(),
                    phrases: ["Stop \(.applicationName)"],
                    shortTitle: "Stop", systemImageName: "stop.fill")
    }
}
