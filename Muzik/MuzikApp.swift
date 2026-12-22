import SwiftUI

@main
struct MuzikApp: App {
    @StateObject private var library = Library()
    @StateObject private var player = Player()
    @StateObject private var playlists = PlaylistStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(playlists)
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
            } else {
                player.saveState()
            }
        }
    }
}

extension Color {
    static let brand = Color(red: 0.05, green: 0.58, blue: 0.56)
}
