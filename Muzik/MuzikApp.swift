import SwiftUI

/// The app's parts. Kept outside the screens, so Siri and Shortcuts can use them
/// even when no screen is open.
@MainActor
final class Services {
    static let shared = Services()

    let library = Library()
    let player = Player()
    let playlists = PlaylistStore()
    let rules = RuleStore()
    let moods = MoodStore()
    let podcasts = PodcastStore()
    let stations = StationStore()
    let downloads = EpisodeDownloads()
    let listening = ListeningStore()

    private init() {
        player.onHeard = { [listening] id in listening.heard(id) }
    }
}

@main
struct MuzikApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var library = Services.shared.library
    @StateObject private var player = Services.shared.player
    @StateObject private var playlists = Services.shared.playlists
    @StateObject private var rules = Services.shared.rules
    @StateObject private var moods = Services.shared.moods
    @StateObject private var podcasts = Services.shared.podcasts
    @StateObject private var stations = Services.shared.stations
    @StateObject private var downloads = Services.shared.downloads
    @StateObject private var listening = Services.shared.listening
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Theme.key) private var theme = Theme.system

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(playlists)
                .environmentObject(rules)
                .environmentObject(moods)
                .environmentObject(podcasts)
                .environmentObject(downloads)
                .environmentObject(stations)
                .environmentObject(listening)
                .tint(Color.brand)
                .background(ThemeSetter(theme: theme))
                .modifier(RenewalReminder())
                .onChange(of: library.tracks) { _, tracks in player.refresh(from: tracks) }
                // Siri needs to know the names of your stations and playlists.
                .onChange(of: stations.stations.map(\.name)) { MuzikShortcuts.updateAppShortcutParameters() }
                .onChange(of: playlists.playlists.map(\.name)) { MuzikShortcuts.updateAppShortcutParameters() }
                .task {
                    MuzikShortcuts.updateAppShortcutParameters()
                    player.restoreSession(from: library.tracks)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                podcasts.appShown()
                // Pick up any files copied over since last time.
                Task {
                    await library.scan()
                    moods.continueIfStarted(library.allSongs)
                }
                Task { await podcasts.refreshIfNeeded() }
            } else {
                player.saveState()
                if phase == .background { podcasts.appHidden() }
            }
        }
    }
}

extension Color {
    static let brand = Color(red: 0.05, green: 0.58, blue: 0.56)
}
