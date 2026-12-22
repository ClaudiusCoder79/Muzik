import SwiftUI
import UIKit

enum Stations {
    /// Made once, when it's first needed.
    @MainActor static let voxFM = Track(
        id: "radio:voxfm", size: 0, modified: 0, title: "VOX FM", artist: "Live radio",
        albumArtist: "", album: "", trackNumber: 0, discNumber: 0, duration: 0,
        artwork: drawCover("VOX FM"), isBook: false,
        streamURL: "https://ic2.smcdn.pl/3990-1.mp3", isLive: true)

    /// A plain cover with the station's name, for the player and the Lock Screen.
    @MainActor private static func drawCover(_ name: String) -> String? {
        let size = CGSize(width: 800, height: 800)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor(red: 0.05, green: 0.36, blue: 0.42, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let text = name as NSString
            let style: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 150, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            let area = text.size(withAttributes: style)
            text.draw(at: CGPoint(x: (size.width - area.width) / 2, y: (size.height - area.height) / 2),
                      withAttributes: style)
        }
        return LibraryScanner.saveArtwork(data)
    }
}

struct RadioTab: View {
    let openPlayer: () -> Void
    @EnvironmentObject private var player: Player

    private var isOn: Bool { player.isRadio && player.isPlaying }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    ArtworkView(name: Stations.voxFM.artwork, corner: 20)
                        .frame(maxWidth: 280)
                    VStack(spacing: 4) {
                        Text("VOX FM").font(.title2.bold())
                        Text(isOn ? (player.radioSong ?? "Playing live") : "Live radio")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    Button {
                        if player.isRadio { player.togglePlay() } else { player.playRadio(Stations.voxFM) }
                    } label: {
                        Label(isOn ? "Stop" : "Listen", systemImage: isOn ? "stop.fill" : "play.fill")
                            .frame(maxWidth: 240)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .padding()
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Radio")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.current != nil { MiniPlayer(open: openPlayer) }
        }
    }
}
