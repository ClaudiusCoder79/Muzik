import SwiftUI

@main
struct MuzikApp: App {
    @StateObject private var library = Library()
    @StateObject private var player = Player()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .tint(Color.brand)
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
