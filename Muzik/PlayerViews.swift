import AVKit
import SwiftUI

/// The small bar above the tabs.
struct MiniPlayer: View {
    let open: () -> Void
    @EnvironmentObject private var player: Player
    @State private var isVisible = false

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 12) {
                    if player.isVideo {
                        SmallVideo(player: isVisible && !player.isBigVideoOpen ? player.player : nil)
                            .frame(width: 107, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityLabel("Video")
                    } else {
                        ArtworkView(name: player.artworkName, isBook: player.isBook, corner: 6)
                            .frame(width: 42, height: 42)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(player.titleText).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(player.artistText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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

            if !player.isPlaying {
                Button { player.close() } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close player")
            } else if !player.isRadio {
                Button { player.isSpoken ? player.skip(30) : player.next() } label: {
                    Image(systemName: player.isSpoken ? "goforward.30" : "forward.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(player.isSpoken ? "Forward 30 seconds" : "Next")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }
}

/// The full-size player.
struct PlayerView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var height
    @State private var showList = false
    @State private var showBookmarks = false
    @State private var showEpisode = false
    @EnvironmentObject private var podcasts: PodcastStore
    @State private var showLyrics = false
    @AppStorage(LyricsView.key) private var lyricsOn = true
    @AppStorage(Player.skipSilenceKey) private var skipSilence = false
    @EnvironmentObject private var listening: ListeningStore

    var body: some View {
        content
        .onAppear { updateVideo() }
        .onChange(of: player.isVideo) { updateVideo() }
        .onDisappear {
            player.isBigVideoOpen = false
            AppDelegate.allowSideways(false)
        }
        .sheet(isPresented: $showList) { UpNextView() }
        .sheet(isPresented: $showLyrics) { LyricsView() }
        .sheet(isPresented: $showBookmarks) {
            if let bookID = player.bookID {
                BookmarksView(bookID: bookID, place: bookPlace) { mark in
                    player.goTo(trackID: mark.trackID, time: mark.time)
                }
            } else if player.isPodcast, let episode = player.current {
                BookmarksView(bookID: episode.id, place: bookPlace, kind: "episode") { mark in
                    player.playEpisode(episode, at: mark.time)
                }
            }
        }
        .sheet(isPresented: $showEpisode) {
            if player.isPodcast, let episode = player.current {
                EpisodeView(item: EpisodeItem(episode, in: podcasts.podcasts))
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { player.errorMessage != nil },
            set: { isShown in if !isShown { player.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.errorMessage ?? "")
        }
        .onChange(of: player.queue.isEmpty) { _, isEmpty in
            if isEmpty { dismiss() }
        }
    }

    private func updateVideo() {
        player.isBigVideoOpen = player.isVideo
        AppDelegate.allowSideways(player.isVideo)
    }

    /// A video with the phone on its side: show only the picture.
    private var isSideways: Bool { player.isVideo && height == .compact }

    // The video stays in one place in this stack, so turning the phone doesn't restart it.
    private var content: some View {
        VStack(spacing: 24) {
            if !isSideways { Spacer(minLength: 0) }
            if player.isVideo {
                BigVideo(player: player.player)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: isSideways ? 0 : 14, style: .continuous))
                    .padding(.horizontal, isSideways ? 0 : -16)
            } else {
                ArtworkView(name: player.artworkName, isBook: player.isBook, corner: 20)
                    .frame(maxWidth: 380)
                    .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
            }
            if !isSideways {
                VStack(spacing: 4) {
                    Text(player.titleText)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    if player.isPodcast, !player.isRadio {
                        Button { showEpisode = true } label: {
                            HStack(spacing: 5) {
                                Text(subtitle).lineLimit(1)
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            }
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityHint("Shows the episode's notes")
                    } else {
                        Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if isSong, let id = player.current?.id {
                        HStack(spacing: 24) {
                            HeartButton(isOn: listening.isFavourite(id)) { listening.toggleFavourite(id) }
                            if lyricsOn { lyricsButton }
                        }
                    }
                }
                if player.isRadio {
                    Label("Live", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.brand)
                    playButton
                    HStack(spacing: 28) {
                        sleepMenu
                        if let song = player.radioNow {
                            SaveSongButton(song: song, station: player.current?.title ?? "")
                            if lyricsOn { lyricsButton }
                        }
                        RoutePicker().frame(width: 44, height: 44)
                    }
                    .font(.title3)
                } else {
                    TimeBar(clock: player.clock, seek: { player.seek(to: $0) })
                    mainButtons
                    extraButtons
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, isSideways ? 0 : 28)
        .padding(.top, isSideways ? 0 : 20)
        .frame(maxWidth: isSideways ? .infinity : 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isSideways ? Color.black : Color.clear)
        .ignoresSafeArea(edges: isSideways ? .all : [])
        .presentationDragIndicator(.visible)
    }

    private var isSong: Bool { !player.isSpoken && !player.isRadio && !player.isVideo }

    /// Where the listener is now, for a new bookmark.
    private var bookPlace: BookmarksView.Spot? {
        guard let track = player.current else { return nil }
        return BookmarksView.Spot(trackID: track.id, title: track.title, time: player.clock.time)
    }

    private var subtitle: String {
        guard let track = player.current else { return "" }
        if player.isRadio || player.isConnecting { return player.artistText }
        return [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var lyricsButton: some View {
        Button { showLyrics = true } label: {
            Image(systemName: "quote.bubble").font(.title3).frame(width: 44, height: 44)
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel("Lyrics")
    }

    private var playButton: some View {
        Button { player.togglePlay() } label: {
            Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                .font(.system(size: 72))
        }
        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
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
            playButton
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
            if player.isPodcast {
                Spacer()
                Button { showEpisode = true } label: {
                    Image(systemName: "doc.text").frame(width: 44, height: 44)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Episode notes")
            }
            if player.isSpoken {
                Spacer()
                Button { showBookmarks = true } label: {
                    Image(systemName: "bookmark").frame(width: 44, height: 44)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Bookmarks")
            }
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
            Toggle("Skip silences", isOn: $skipSilence)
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
        .onChange(of: skipSilence) { player.skipSilenceChanged() }
        .foregroundStyle(player.speed == 1 && !skipSilence ? Color.secondary : Color.brand)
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
                if !player.isRadio {
                    Button("End of " + partName) { player.setSleep(.endOfChapter) }
                }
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
    /// Where the finger is, while there is one on the bar.
    @State private var dragTime: Double?

    private var isKnown: Bool { clock.duration > 0 }

    var body: some View {
        let length = max(clock.duration, 1)
        let shown = min(max(0, dragTime ?? clock.time), isKnown ? length : clock.time)
        let fraction = isKnown ? shown / length : 0
        VStack(spacing: 2) {
            GeometryReader { area in
                let width = max(area.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.3)).frame(height: 6)
                    Capsule().fill(Color.brand).frame(width: width * fraction, height: 6)
                    Circle()
                        .fill(Color.brand)
                        .frame(width: 20, height: 20)
                        .scaleEffect(dragTime == nil ? 1 : 1.4)
                        .offset(x: (width - 20) * fraction)
                        .opacity(isKnown ? 1 : 0)
                }
                .frame(maxHeight: .infinity)
                .overlay {
                    TouchStrip(isEnabled: isKnown) { x in
                        dragTime = place(x, width, length)
                    } onEnd: { x in
                        dragTime = nil
                        seek(place(x, width, length))
                    }
                }
            }
            .frame(height: 44)
            .disabled(!isKnown)
            .accessibilityElement()
            .accessibilityLabel("Position")
            .accessibilityValue(clockText(shown))
            .accessibilityAdjustableAction { direction in
                seek(clock.time + (direction == .increment ? 15 : -15))
            }
            HStack {
                Text(clockText(shown))
                Spacer()
                Text(isKnown ? "-" + clockText(length - shown) : "--:--")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func place(_ x: CGFloat, _ width: CGFloat, _ length: Double) -> Double {
        Double(min(max(0, x / width), 1)) * length
    }
}

/// Follows a finger on the position bar. The player slides away when you drag it down, and that
/// used to steal the drag from the bar. An iOS control can say no to that, as Apple's own sliders do.
private struct TouchStrip: UIViewRepresentable {
    let isEnabled: Bool
    let onMove: (CGFloat) -> Void
    let onEnd: (CGFloat) -> Void

    func makeUIView(context: Context) -> Strip {
        let strip = Strip()
        strip.backgroundColor = .clear
        strip.isExclusiveTouch = true
        // The bar around it already speaks to VoiceOver.
        strip.isAccessibilityElement = false
        return strip
    }

    func updateUIView(_ strip: Strip, context: Context) {
        strip.isEnabled = isEnabled
        strip.onMove = onMove
        strip.onEnd = onEnd
    }

    final class Strip: UIControl {
        var onMove: ((CGFloat) -> Void)?
        var onEnd: ((CGFloat) -> Void)?
        private var lastX: CGFloat?

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            follow(touch)
            return true
        }

        override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            follow(touch)
            return true
        }

        override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
            super.endTracking(touch, with: event)
            if let touch { follow(touch) }
            finish()
        }

        /// iOS took the touch away. Go to where the finger was, rather than jumping back.
        override func cancelTracking(with event: UIEvent?) {
            super.cancelTracking(with: event)
            finish()
        }

        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            !(gesture is UIPanGestureRecognizer)
        }

        private func follow(_ touch: UITouch) {
            let x = touch.location(in: self).x
            lastX = x
            onMove?(x)
        }

        private func finish() {
            guard let x = lastX else { return }
            lastX = nil
            onEnd?(x)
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
                                } else if player.canQueueSongs, position != player.index {
                                    Button("Remove", role: .destructive) { player.removeFromQueue(at: position) }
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
