import SwiftUI

/// The words of what's playing. They change with the song.
struct LyricsView: View {
    static let key = "showLyrics"

    private enum Stage {
        case loading, found(Lyrics), missing, failed
    }

    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var stage = Stage.loading
    @State private var tries = 0

    private struct Job: Hashable {
        let request: LyricsRequest?
        let tries: Int
    }

    /// Nil when there's no song, such as during adverts on the radio.
    private var request: LyricsRequest? {
        if player.isRadio {
            guard let song = player.radioNow else { return nil }
            return LyricsRequest(title: song.title, artist: song.artist, duration: 0)
        }
        guard !player.isSpoken, !player.isVideo, let song = player.current else { return nil }
        return LyricsRequest(title: song.title, artist: song.artist, duration: song.duration)
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(request?.title ?? "Lyrics")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { player.togglePlay() } label: {
                            Label(player.isPlaying ? "Pause" : "Play",
                                  systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
                }
        }
        .task(id: Job(request: request, tries: tries)) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if request == nil {
            ContentUnavailableView("No song right now", systemImage: "quote.bubble",
                                   description: Text("The words show here when a song is playing."))
        } else {
            switch stage {
            case .loading:
                ProgressView("Looking for the lyrics…")
            case .found(let lyrics) where lyrics.isInstrumental:
                ContentUnavailableView("Instrumental", systemImage: "music.note",
                                       description: Text("This song has no words."))
            case .found(let lyrics):
                LyricsLines(lyrics: lyrics, clock: player.clock) { player.seek(to: $0) }
                    .id(request)
            case .missing:
                ContentUnavailableView("No lyrics found", systemImage: "quote.bubble",
                                       description: Text(player.isRadio
                                           ? "The lyrics library doesn't have this song."
                                           : "The lyrics library doesn't have this song, or its title or artist is written differently. You can change those with Edit info."))
            case .failed:
                ContentUnavailableView {
                    Label("Couldn't get the lyrics", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("Check your connection and try again.")
                } actions: {
                    Button("Try again") { tries += 1 }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func load() async {
        guard let request else { return }
        stage = .loading
        do {
            let lyrics = try await LyricsFinder.find(request)
            // The song may have changed while this was loading.
            guard !Task.isCancelled else { return }
            if let lyrics { stage = .found(lyrics) } else { stage = .missing }
        } catch {
            guard !Task.isCancelled else { return }
            stage = .failed
        }
    }
}

/// With times, the line being sung is highlighted and kept in the middle. Tap a line to go there.
private struct LyricsLines: View {
    let lyrics: Lyrics
    @ObservedObject var clock: PlaybackClock
    let seek: (Double) -> Void
    /// Leaves the page alone for a few seconds after it's been scrolled by hand.
    @State private var lastTouch = Date.distantPast

    /// The position updates twice a second, so look slightly ahead.
    private var current: Int? {
        guard lyrics.isTimed else { return nil }
        return lyrics.lines.lastIndex { ($0.time ?? 0) <= clock.time + 0.25 }
    }

    var body: some View {
        let current = self.current
        ScrollViewReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: lyrics.isTimed ? 18 : 6) {
                    ForEach(lyrics.lines.indices, id: \.self) { number in
                        line(number, isCurrent: number == current).id(number)
                    }
                    Text("Lyrics from LRCLIB")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 20)
                }
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            .simultaneousGesture(DragGesture().onChanged { _ in lastTouch = Date() })
            .onAppear {
                if let current { page.scrollTo(current, anchor: .center) }
            }
            .onChange(of: current) { _, number in
                guard let number, Date().timeIntervalSince(lastTouch) > 4 else { return }
                withAnimation(.easeInOut(duration: 0.35)) { page.scrollTo(number, anchor: .center) }
            }
        }
    }

    @ViewBuilder
    private func line(_ number: Int, isCurrent: Bool) -> some View {
        let line = lyrics.lines[number]
        if let time = line.time {
            Button {
                lastTouch = .distantPast
                seek(time)
            } label: {
                Text(line.text.isEmpty ? "♪" : line.text)
                    .font(.title2.bold())
                    .foregroundStyle(isCurrent ? Color.brand : Color.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
        } else {
            Text(line.text.isEmpty ? " " : line.text).font(.title3)
        }
    }
}
