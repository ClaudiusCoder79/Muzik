import SwiftUI

@main
struct MuzikApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var library = Library()
    @StateObject private var player = Player()
    @StateObject private var playlists = PlaylistStore()
    @StateObject private var podcasts = PodcastStore()
    @StateObject private var stations = StationStore()
    @StateObject private var downloads = EpisodeDownloads()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(playlists)
                .environmentObject(podcasts)
                .environmentObject(downloads)
                .environmentObject(stations)
                .tint(Color.brand)
                .onChange(of: library.tracks) { _, tracks in player.refresh(from: tracks) }
                .task {
                    player.restoreSession(from: library.tracks)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                // Pick up any files copied over since last time.
                Task { await library.scan() }
                Task { await podcasts.refreshIfNeeded() }
            } else {
                player.saveState()
            }
        }
    }
}

extension Color {
    static let brand = Color(red: 0.05, green: 0.58, blue: 0.56)
}
