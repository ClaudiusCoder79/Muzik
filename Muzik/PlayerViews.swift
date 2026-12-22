import AVKit
import SwiftUI

/// The small bar above the tabs.
struct MiniPlayer: View {
    let open: () -> Void
    @EnvironmentObject private var player: Player

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 12) {
                    ArtworkView(name: player.current?.artwork, isBook: player.isBook, corner: 6)
                        .frame(width: 42, height: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(player.current?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(player.current?.artist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the player")

            Button { player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Button { player.isSpoken ? player.skip(30) : player.next() } label: {
                Image(systemName: player.isSpoken ? "goforward.30" : "forward.fill")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(player.isSpoken ? "Forward 30 seconds" : "Next")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }
}

/// The full-size player.
struct PlayerView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var showList = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 0)
            ArtworkView(name: player.current?.artwork, isBook: player.isBook, corner: 20)
                .frame(maxWidth: 380)
                .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
            VStack(spacing: 4) {
                Text(player.current?.title ?? "")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
            }
            TimeBar(clock: player.clock, seek: { player.seek(to: $0) })
            mainButtons
            extraButtons
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showList) { UpNextView() }
        .onChange(of: player.queue.isEmpty) { _, isEmpty in
            if isEmpty { dismiss() }
        }
    }

    private var subtitle: String {
        guard let track = player.current else { return "" }
        return [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var mainButtons: some View {
        HStack {
            Button { player.previous() } label: {
                Image(systemName: "backward.end.fill").font(.title2).frame(width: 48, height: 48)
            }
            .accessibilityLabel("Previous")
            Spacer()
            if player.isSpoken {
                Button { player.skip(-30) } label: {
                    Image(systemName: "gobackward.30").font(.title).frame(width: 48, height: 48)
                }
                .accessibilityLabel("Back 30 seconds")
                Spacer()
            }
            Button { player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 72))
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            if player.isSpoken {
                Spacer()
                Button { player.skip(30) } label: {
                    Image(systemName: "goforward.30").font(.title).frame(width: 48, height: 48)
                }
                .accessibilityLabel("Forward 30 seconds")
            }
            Spacer()
            Button { player.next() } label: {
                Image(systemName: "forward.end.fill").font(.title2).frame(width: 48, height: 48)
            }
            .accessibilityLabel("Next")
        }
    }

    private var extraButtons: some View {
        HStack {
            if player.isSpoken {
                speedMenu
            } else {
                Button { player.toggleShuffle() } label: {
                    Image(systemName: "shuffle").frame(width: 44, height: 44)
                }
                .foregroundStyle(player.isShuffled ? Color.brand : Color.secondary)
                .accessibilityLabel("Shuffle")
                .accessibilityValue(player.isShuffled ? "On" : "Off")
                Spacer()
                Button { player.cycleRepeat() } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").frame(width: 44, height: 44)
                }
                .foregroundStyle(player.repeatMode == .off ? Color.secondary : Color.brand)
                .accessibilityLabel("Repeat")
                .accessibilityValue(player.repeatMode.rawValue)
            }
            Spacer()
            sleepMenu
            Spacer()
            RoutePicker().frame(width: 44, height: 44)
            Spacer()
            Button { showList = true } label: {
                Image(systemName: "list.bullet").frame(width: 44, height: 44)
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel(player.isBook ? "Chapters" : "Up next")
        }
        .font(.title3)
    }

    private var speedMenu: some View {
        Menu {
            ForEach([0.75, 1.0, 1.15, 1.25, 1.5, 1.75, 2.0], id: \.self) { value in
                Button { player.setSpeed(value) } label: {
                    if value == player.speed {
                        Label(speedText(value), systemImage: "checkmark")
                    } else {
                        Text(speedText(value))
                    }
                }
            }
        } label: {
            Text(speedText(player.speed)).font(.headline).frame(minWidth: 52, minHeight: 44)
        }
        .foregroundStyle(player.speed == 1 ? Color.secondary : Color.brand)
        .accessibilityLabel("Speed")
    }

    private func speedText(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    private var sleepMenu: some View {
        Menu {
            Section(sleepTitle) {
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button("\(minutes) minutes") {
                        player.setSleep(.at(Date().addingTimeInterval(Double(minutes) * 60)))
                    }
                }
                Button("End of " + partName) { player.setSleep(.endOfChapter) }
                if player.sleep != .off {
                    Button("Turn off", role: .destructive) { player.setSleep(.off) }
                }
            }
        } label: {
            Image(systemName: player.sleep == .off ? "moon" : "moon.fill").frame(width: 44, height: 44)
        }
        .foregroundStyle(player.sleep == .off ? Color.secondary : Color.brand)
        .accessibilityLabel("Sleep timer")
    }

    private var partName: String {
        player.isPodcast ? "episode" : (player.isBook ? "chapter" : "song")
    }

    private var sleepTitle: String {
        switch player.sleep {
        case .off: return "Sleep timer"
        case .at(let date): return "Stops at " + date.formatted(date: .omitted, time: .shortened)
        case .endOfChapter: return "Stops at end of " + partName
        }
    }
}

/// The position slider with times under it.
struct TimeBar: View {
    @ObservedObject var clock: PlaybackClock
    let seek: (Double) -> Void
    @State private var dragTime: Double?

    var body: some View {
        let length = max(clock.duration, 1)
        let shown = min(dragTime ?? clock.time, length)
        VStack(spacing: 2) {
            Slider(value: Binding(get: { shown }, set: { dragTime = $0 }), in: 0...length) { isDragging in
                if !isDragging, let target = dragTime {
                    seek(target)
                    dragTime = nil
                }
            }
            .accessibilityLabel("Position")
            .accessibilityValue(clockText(shown))
            HStack {
                Text(clockText(shown))
                Spacer()
                Text("-" + clockText(length - shown))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

/// Chapters inside the file, then the files or songs in the queue.
struct UpNextView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                List {
                    if !player.chapters.isEmpty {
                        Section("Chapters") {
                            ForEach(player.chapters) { chapter in
                                Button {
                                    player.seek(to: chapter.start)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Text(chapter.title)
                                        Spacer()
                                        Text(clockText(chapter.start))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Section(player.isPodcast ? "Episodes" : (player.isBook ? "Files" : "Songs")) {
                        ForEach(Array(player.queue.enumerated()), id: \.offset) { position, track in
                            Button {
                                player.jump(to: position)
                                dismiss()
                            } label: {
                                TrackRow(track: track, number: position + 1, isCurrent: position == player.index)
                            }
                            .buttonStyle(.plain)
                            .id("queue-\(position)")
                            .swipeActions {
                                if player.isPodcast, position > 0 {
                                    Button("Remove", role: .destructive) { player.removeFromUpNext([track.id]) }
                                }
                            }
                        }
                    }
                }
                .onAppear {
                    if player.chapters.isEmpty {
                        reader.scrollTo("queue-\(player.index)", anchor: .center)
                    }
                }
            }
            .navigationTitle(player.isBook ? "Chapters" : "Up next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// Apple's AirPlay / Bluetooth button.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .secondaryLabel
        view.activeTintColor = UIColor(Color.brand)
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
