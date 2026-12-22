import AVFoundation
import Combine
import MediaPlayer
import UIKit

/// Kept apart from Player so only the time display redraws as a song plays.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
}

enum RepeatMode: String { case off, all, one }

enum SleepMode: Equatable {
    case off
    case at(Date)
    case endOfChapter
}

@MainActor
final class Player: ObservableObject {
    @Published private(set) var queue: [Track] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var bookID: String?
    @Published private(set) var isShuffled = false
    @Published private(set) var repeatMode = RepeatMode.off
    @Published private(set) var speed = 1.0
    @Published private(set) var sleep = SleepMode.off
    @Published private(set) var chapters: [Chapter] = []
    @Published private(set) var progress: [String: BookProgress] = [:]
    @Published var errorMessage: String?

    let clock = PlaybackClock()

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var isBook: Bool { bookID != nil }

    private let player = AVPlayer()
    private var unshuffledQueue: [Track] = []
    private var pendingSeek: Double?
    private var resumeAfterCall = false
    private var sleepStopTime: Double?
    private var lastSave = Date.distantPast
    private var timeObserver: Any?
    private var itemWatcher: AnyCancellable?
    private var watchers: Set<AnyCancellable> = []
    private var chapterTask: Task<Void, Never>?
    private let settings = UserDefaults.standard

    init() {
        if let data = settings.data(forKey: "bookProgress"),
           let saved = try? JSONDecoder().decode([String: BookProgress].self, from: data) {
            progress = saved
        }
        repeatMode = RepeatMode(rawValue: settings.string(forKey: "repeatMode") ?? "") ?? .off
        let savedSpeed = settings.double(forKey: "speed")
        speed = savedSpeed > 0 ? savedSpeed : 1

        watchTime()
        watchSystem()
        setUpLockScreenButtons()
    }

    // MARK: Starting playback

    func play(_ tracks: [Track], startAt start: Int = 0, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        saveState()
        bookID = nil
        unshuffledQueue = tracks
        isShuffled = shuffled
        queue = shuffled ? tracks.shuffled() : tracks
        index = shuffled ? 0 : start
        load(at: 0, autoplay: true)
    }

    /// Plays a book from a chosen file, or from where the listener stopped.
    func playBook(_ book: MediaGroup, startAt start: Int? = nil) {
        guard !book.tracks.isEmpty else { return }
        if bookID == book.id, start == nil, current != nil {
            resume()
            return
        }
        saveState()
        bookID = book.id
        isShuffled = false
        queue = book.tracks
        unshuffledQueue = book.tracks
        if let start {
            index = start
            load(at: 0, autoplay: true)
        } else if let saved = progress[book.id],
                  let position = book.tracks.firstIndex(where: { $0.id == saved.trackID }) {
            index = position
            load(at: saved.time, autoplay: true)
        } else {
            index = 0
            load(at: 0, autoplay: true)
        }
    }

    private func load(at time: Double, autoplay: Bool) {
        guard let track = current else { return }
        if sleep == .endOfChapter { setSleep(.off) }
        chapterTask?.cancel()
        chapters = []
        clock.time = time
        clock.duration = track.duration
        pendingSeek = time
        isPlaying = autoplay

        let asset = AVURLAsset(url: track.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        itemWatcher = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in self?.itemChanged(status) }
        player.pause()
        player.replaceCurrentItem(with: item)
        updateButtons()
        updateLockScreen()
        saveSession()

        chapterTask = Task { [weak self] in
            let found = await Self.readChapters(asset)
            guard !Task.isCancelled else { return }
            self?.chapters = found
        }
    }

    private func itemChanged(_ status: AVPlayerItem.Status) {
        switch status {
        case .readyToPlay:
            guard let start = pendingSeek else { return }
            pendingSeek = nil
            if let length = player.currentItem?.duration, length.isNumeric, length.seconds > 0 {
                clock.duration = length.seconds
            }
            if start > 0 { moveTo(start) }
            if isPlaying { startAudio() }
            updateLockScreen()
        case .failed:
            isPlaying = false
            pendingSeek = nil
            errorMessage = "Can't play \"\(current?.title ?? "this file")\". It may be damaged or copy-protected."
            updateLockScreen()
        default:
            break
        }
    }

    // MARK: Controls

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        isPlaying = true
        if player.currentItem?.status == .failed {
            load(at: clock.time, autoplay: true)
        } else if pendingSeek == nil {
            startAudio()
        }
        updateLockScreen()
    }

    func pause() {
        player.pause()
        isPlaying = false
        saveState()
        updateLockScreen()
    }

    private func startAudio() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: isBook ? .spokenAudio : .default)
            try session.setActive(true)
        } catch {
            isPlaying = false
            errorMessage = "The iPhone's sound is in use by another app. Try again in a moment."
            return
        }
        player.rate = Float(isBook ? speed : 1)
    }

    func seek(to time: Double) {
        let target = min(max(0, time), max(0, clock.duration - 0.5))
        clock.time = target
        sleepStopTime = nil
        if pendingSeek != nil {
            pendingSeek = target
        } else {
            moveTo(target)
        }
        if sleep == .endOfChapter { setSleep(.endOfChapter) }
        updateLockScreen()
    }

    private func moveTo(_ time: Double) {
        player.seek(to: CMTime(seconds: time, preferredTimescale: 1000),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Jumps by a number of seconds, moving into the next or previous file of a book if needed.
    func skip(_ seconds: Double) {
        let target = clock.time + seconds
        if target < 0, isBook, index > 0 {
            index -= 1
            load(at: max(0, (current?.duration ?? 0) + target), autoplay: isPlaying)
        } else if target >= clock.duration, clock.duration > 0, index + 1 < queue.count {
            index += 1
            load(at: 0, autoplay: isPlaying)
        } else {
            seek(to: target)
        }
    }

    func next() {
        if index + 1 < queue.count {
            index += 1
        } else if repeatMode == .all, !isBook {
            index = 0
        } else {
            return
        }
        load(at: 0, autoplay: isPlaying)
    }

    func previous() {
        if clock.time > 3 || index == 0 {
            seek(to: 0)
        } else {
            index -= 1
            load(at: 0, autoplay: isPlaying)
        }
    }

    func jump(to newIndex: Int) {
        guard queue.indices.contains(newIndex) else { return }
        index = newIndex
        load(at: 0, autoplay: true)
    }

    func toggleShuffle() {
        guard !isBook, let playing = current else { return }
        isShuffled.toggle()
        if isShuffled {
            var rest = queue
            rest.remove(at: index)
            queue = [playing] + rest.shuffled()
            index = 0
        } else {
            queue = unshuffledQueue
            index = queue.firstIndex(of: playing) ?? 0
        }
        saveSession()
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
        settings.set(repeatMode.rawValue, forKey: "repeatMode")
    }

    func setSpeed(_ value: Double) {
        speed = value
        settings.set(value, forKey: "speed")
        if isPlaying, isBook, pendingSeek == nil { player.rate = Float(value) }
        updateLockScreen()
    }

    func setSleep(_ mode: SleepMode) {
        sleep = mode
        sleepStopTime = nil
        if mode == .endOfChapter,
           let chapter = chapters.last(where: { $0.start <= clock.time + 0.5 }),
           chapter.id != chapters.last?.id {
            sleepStopTime = chapter.end
        }
    }

    /// Shows new titles and artwork after an edit, without stopping the music.
    func refresh(from library: [Track]) {
        guard !queue.isEmpty else { return }
        let known = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let updated = queue.map { known[$0.id] ?? $0 }
        guard updated != queue else { return }
        queue = updated
        unshuffledQueue = unshuffledQueue.map { known[$0.id] ?? $0 }
        updateLockScreen()
    }

    /// Call before files are moved or deleted.
    func forget(_ tracks: [Track]) {
        let ids = Set(tracks.map(\.id))
        guard queue.contains(where: { ids.contains($0.id) }) else { return }
        player.pause()
        player.replaceCurrentItem(with: nil)
        itemWatcher = nil
        chapterTask?.cancel()
        isPlaying = false
        pendingSeek = nil
        queue = []
        unshuffledQueue = []
        index = 0
        bookID = nil
        chapters = []
        clock.time = 0
        clock.duration = 0
        setSleep(.off)
        saveSession()
        updateLockScreen()
    }

    // MARK: While playing

    private func watchTime() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
    }

    private func tick() {
        guard isPlaying, pendingSeek == nil else { return }
        let now = player.currentTime().seconds
        guard now.isFinite else { return }
        clock.time = now

        if case .at(let date) = sleep, Date() >= date {
            setSleep(.off)
            pause()
        } else if let stop = sleepStopTime, now >= stop {
            setSleep(.off)
            pause()
        } else if Date().timeIntervalSince(lastSave) > 5 {
            saveState()
        }
    }

    private func trackEnded() {
        let stopNow = sleep == .endOfChapter
        if stopNow { setSleep(.off) }

        if repeatMode == .one, !isBook, !stopNow {
            seek(to: 0)
            startAudio()
        } else if index + 1 < queue.count {
            index += 1
            load(at: 0, autoplay: !stopNow)
        } else if repeatMode == .all, !isBook, !stopNow {
            index = 0
            load(at: 0, autoplay: true)
        } else {
            // The end of the album or book. Get ready to start again.
            index = 0
            load(at: 0, autoplay: false)
            if let bookID {
                progress[bookID] = nil
                writeProgress()
            }
        }
    }

    private func watchSystem() {
        let center = NotificationCenter.default

        center.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let item = note.object as? AVPlayerItem,
                      item === self.player.currentItem else { return }
                self.trackEnded()
            }
            .store(in: &watchers)

        // Phone calls, alarms and other apps.
        center.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .began {
                    self.resumeAfterCall = self.isPlaying
                    if self.isPlaying { self.pause() }
                } else {
                    let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                    if self.resumeAfterCall, options.contains(.shouldResume) { self.resume() }
                    self.resumeAfterCall = false
                }
            }
            .store(in: &watchers)

        // Headphones unplugged or switched off.
        center.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable,
                      self.isPlaying else { return }
                self.pause()
            }
            .store(in: &watchers)
    }

    private nonisolated static func readChapters(_ asset: AVURLAsset) async -> [Chapter] {
        let groups = (try? await asset.loadChapterMetadataGroups(
            bestMatchingPreferredLanguages: Locale.preferredLanguages)) ?? []
        var chapters: [Chapter] = []
        for (number, group) in groups.enumerated() {
            var title = ""
            if let item = AVMetadataItem.metadataItems(from: group.items,
                                                       filteredByIdentifier: .commonIdentifierTitle).first,
               let text = try? await item.load(.stringValue) {
                title = text
            }
            chapters.append(Chapter(id: number,
                                    title: title.isEmpty ? "Chapter \(number + 1)" : title,
                                    start: group.timeRange.start.seconds,
                                    end: group.timeRange.end.seconds))
        }
        return chapters.count > 1 ? chapters : []
    }

    // MARK: Remembering

    func saveState() {
        lastSave = Date()
        guard let current else { return }
        if let bookID {
            // Still at the very start counts as not started.
            let hasStarted = index > 0 || clock.time > 1
            progress[bookID] = hasStarted ? BookProgress(trackID: current.id, time: clock.time) : nil
            writeProgress()
        }
        settings.set(clock.time, forKey: "session.time")
    }

    private func writeProgress() {
        if let data = try? JSONEncoder().encode(progress) { settings.set(data, forKey: "bookProgress") }
    }

    private func saveSession() {
        settings.set(queue.map(\.id), forKey: "session.queue")
        settings.set(index, forKey: "session.index")
        settings.set(bookID, forKey: "session.book")
        settings.set(clock.time, forKey: "session.time")
    }

    /// Puts back what was playing last time, paused.
    func restoreSession(from library: [Track]) {
        guard queue.isEmpty, let ids = settings.stringArray(forKey: "session.queue"), !ids.isEmpty else { return }
        let known = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tracks = ids.compactMap { known[$0] }
        let savedIndex = settings.integer(forKey: "session.index")
        guard tracks.count == ids.count, tracks.indices.contains(savedIndex),
              FileManager.default.fileExists(atPath: tracks[savedIndex].url.path) else { return }
        let time = settings.double(forKey: "session.time")
        queue = tracks
        unshuffledQueue = tracks
        index = savedIndex
        bookID = settings.string(forKey: "session.book")
        load(at: time, autoplay: false)
    }

    /// 0 to 1, or nil if the book hasn't been started.
    func fraction(of book: MediaGroup) -> Double? {
        guard let saved = progress[book.id], book.duration > 0,
              let position = book.tracks.firstIndex(where: { $0.id == saved.trackID }) else { return nil }
        let before = book.tracks[..<position].reduce(0) { $0 + $1.duration }
        return min(1, max(0, (before + saved.time) / book.duration))
    }

    // MARK: Lock Screen

    private func setUpLockScreenButtons() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.togglePlay() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.previous() }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [30]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.skip(-30) }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.skip(30) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor [weak self] in self?.seek(to: position) }
            return .success
        }
    }

    /// Books get 30-second skip buttons, music gets next and previous.
    private func updateButtons() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.isEnabled = isBook
        center.skipForwardCommand.isEnabled = isBook
        center.nextTrackCommand.isEnabled = !isBook
        center.previousTrackCommand.isEnabled = !isBook
    }

    private func updateLockScreen() {
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: clock.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? (isBook ? speed : 1) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: isBook ? speed : 1
        ]
        if let name = track.artwork, let image = ArtworkStore.image(name) {
            info[MPMediaItemPropertyArtwork] = lockScreenArtwork(image)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

/// Outside the class because iOS asks for the picture on a background thread.
private func lockScreenArtwork(_ image: UIImage) -> MPMediaItemArtwork {
    MPMediaItemArtwork(boundsSize: image.size) { _ in image }
}
