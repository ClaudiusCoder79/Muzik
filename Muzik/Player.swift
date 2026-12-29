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
    @Published private(set) var isPodcast = false
    /// Podcast episodes waiting to play, not counting the one playing now.
    @Published private(set) var upNext: [Track] = []
    @Published private(set) var episodes: [String: EpisodeState] = [:]
    @Published private(set) var isShuffled = false
    @Published private(set) var repeatMode = RepeatMode.off
    @Published private(set) var speed = 1.0
    @Published private(set) var sleep = SleepMode.off
    @Published private(set) var chapters: [Chapter] = []
    @Published private(set) var progress: [String: BookProgress] = [:]
    @Published var errorMessage: String?

    let clock = PlaybackClock()

    /// The song on the radio now, if the station says so.
    @Published private(set) var radioNow: RadioSong?
    @Published private(set) var radioCover: String?
    /// True while the radio or a streamed episode is joining, or getting its connection back.
    @Published private(set) var isConnecting = false

    var radioStatus: String { isConnecting ? "Connecting…" : (radioNow?.name ?? "Playing live") }
    /// Newest first.
    @Published private(set) var recentSongs: [RadioSong] = []

    var artworkName: String? { isRadio ? (radioCover ?? current?.artwork) : current?.artwork }

    var titleText: String { radioNow?.title ?? current?.title ?? "" }
    var artistText: String {
        if isConnecting { return "Connecting…" }
        guard let radioNow else { return current?.artist ?? "" }
        return [radioNow.artist, current?.title ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var isBook: Bool { bookID != nil }
    /// The bar goes away when the radio is stopped, or when it's closed.
    var showsBar: Bool { current != nil && (isPlaying || !isRadio) }
    var isRadio: Bool { current?.isLive == true }
    var isVideo: Bool { current?.isVideo == true }
    /// Books and podcasts get skip buttons and speed.
    var isSpoken: Bool { isBook || isPodcast }

    /// Plays everything except the radio. Swapped for a new one when a stream is left behind.
    @Published private(set) var player = AVQueuePlayer()
    /// True while the big player shows the video, so the small one doesn't.
    @Published var isBigVideoOpen = false
    private var unshuffledQueue: [Track] = []
    /// What the main player is playing now, and what's lined up behind it so there's no gap.
    private var loadedItem: AVPlayerItem?
    private var preparedItem: AVPlayerItem?
    private var preparedTrackID: String?
    /// Told about each song that has been listened to for long enough to count.
    var onHeard: (@MainActor (String) -> Void)?
    private var playedTicks = 0
    private var hasCounted = false
    /// 1 is full volume. Goes down at the end of the sleep timer.
    private var fade = 1.0
    /// With crossfade on, the next song waits in a player of its own.
    private var preparedPlayer: AVQueuePlayer?
    /// The song that's fading out, and how loud it was.
    private var fadingPlayer: AVPlayer?
    private var fadingLevel = 1.0
    private var blendTask: Task<Void, Never>?
    /// How to mix into the next song, once both have been listened to.
    private var mixPlan: MixPlan?
    private var planTask: Task<Void, Never>?
    /// A second copy of a mixed song, waiting to take over at the song's own speed.
    private var twin: AVQueuePlayer?
    private var twinTask: Task<Void, Never>?
    /// What can turn down the bass of each song that's playing or waiting.
    private let bassCuts = NSMapTable<AVPlayerItem, BassCut>.weakToStrongObjects()
    /// 0 to 1 while a new song fades in.
    private var blend = 1.0
    /// The pauses found so far in this file, and which part of it has been measured.
    private var silences: [Silence] = []
    private var measured: ClosedRange<Double>?
    private var silenceTask: Task<Void, Never>?
    private var canMeasure = true
    private var pauseWatcher: (player: AVPlayer, token: Any)?
    /// True while hurrying through a pause.
    private var isHurrying = false
    private let shake = ShakeWatcher()
    private var pendingSeek: Double?
    /// True from the moment you move the slider until the player has got there.
    private var isSeeking = false
    private var seekNumber = 0
    private var resumeAfterCall = false
    private var sleepStopTime: Double?
    private var lastSave = Date.distantPast
    private var timeObserver: Any?
    private var itemWatcher: AnyCancellable?
    private var playerWatcher: AnyCancellable?
    /// True when the main player is playing straight from the internet, not from a file.
    private var loadedFromWeb = false
    private var streamClock: Task<Void, Never>?
    private var streamRetry: Task<Void, Never>?
    private var streamRetries = 0
    private var streamLastTime = -1.0
    private var streamSecondsStuck = 0
    private var streamSecondsPlayed = 0
    private var watchers: Set<AnyCancellable> = []
    private var radioReader: RadioReader?
    private var radioAddress = 0
    private var radioPlayer: AVPlayer?
    private var radioWatcher: AnyCancellable?
    private var radioClock: Task<Void, Never>?
    private var radioRetry: Task<Void, Never>?
    private var radioRetries = 0
    private var radioHasPlayed = false
    private var radioLastTime = 0.0
    private var radioSecondsStuck = 0
    private var radioSecondsPlayed = 0
    private let radioQueue = DispatchQueue(label: "muzik.radio.songnames")
    private var songListTask: Task<Void, Never>?
    private var coverTask: Task<Void, Never>?
    /// True once the stream itself has named a song. Then the website isn't needed for that.
    private var streamNamesSongs = false
    /// True while the station's own song list is answering. It's better than the names in the stream.
    private var feedWorks = false
    private var chapterTask: Task<Void, Never>?
    private let settings = UserDefaults.standard

    init() {
        if let data = settings.data(forKey: "bookProgress"),
           let saved = try? JSONDecoder().decode([String: BookProgress].self, from: data) {
            progress = saved
        }
        if let data = settings.data(forKey: "episodes"),
           let saved = try? JSONDecoder().decode([String: EpisodeState].self, from: data) {
            episodes = saved
        }
        if let data = settings.data(forKey: "upNext"),
           let saved = try? JSONDecoder().decode([Track].self, from: data) {
            upNext = saved
        }
        repeatMode = RepeatMode(rawValue: settings.string(forKey: "repeatMode") ?? "") ?? .off
        let savedSpeed = settings.double(forKey: "speed")
        speed = savedSpeed > 0 ? savedSpeed : 1

        watchPlayer()
        watchSystem()
        setUpLockScreenButtons()
    }

    // MARK: Starting playback

    func play(_ tracks: [Track], startAt start: Int = 0, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        saveState()
        bookID = nil
        isPodcast = false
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
        isPodcast = false
        isShuffled = false
        queue = book.tracks
        unshuffledQueue = book.tracks
        if let start {
            index = start
            load(at: 0, autoplay: true)
        } else if let saved = progress[book.id],
                  let position = book.tracks.firstIndex(where: { $0.id == saved.trackID }) {
            index = position
            load(at: max(0, saved.time - rewindSeconds(book.id)), autoplay: true)
            markListened()
        } else {
            index = 0
            load(at: 0, autoplay: true)
        }
    }

    /// Plays a book from a bookmark.
    func playBook(_ book: MediaGroup, trackID: String, time: Double) {
        guard let position = book.tracks.firstIndex(where: { $0.id == trackID }) else { return }
        if bookID != book.id {
            saveState()
            bookID = book.id
            isPodcast = false
            isShuffled = false
            queue = book.tracks
            unshuffledQueue = book.tracks
        }
        index = position
        load(at: time, autoplay: true)
        markListened()
    }

    /// Goes to a bookmark in the book that's open now.
    func goTo(trackID: String, time: Double) {
        guard isBook, let position = queue.firstIndex(where: { $0.id == trackID }) else { return }
        index = position
        load(at: time, autoplay: true)
        markListened()
    }

    nonisolated static let smartRewindKey = "smartRewind"

    /// Remembers when each book was last listened to.
    private func markListened() {
        guard let bookID else { return }
        var times = settings.dictionary(forKey: "bookLeftAt") as? [String: Double] ?? [:]
        times[bookID] = Date().timeIntervalSince1970
        settings.set(times, forKey: "bookLeftAt")
    }

    /// The longer you've been away, the further back a book starts.
    private func rewindSeconds(_ id: String) -> Double {
        guard settings.object(forKey: Self.smartRewindKey) as? Bool ?? true,
              let left = (settings.dictionary(forKey: "bookLeftAt") as? [String: Double])?[id] else { return 0 }
        let minutesAway = (Date().timeIntervalSince1970 - left) / 60
        if minutesAway < 5 { return 0 }
        if minutesAway < 60 { return 10 }
        return minutesAway < 24 * 60 ? 20 : 30
    }

    /// The book listened to last, for Siri.
    func lastBook(in books: [MediaGroup]) -> MediaGroup? {
        let times = settings.dictionary(forKey: "bookLeftAt") as? [String: Double] ?? [:]
        let started = books.filter { progress[$0.id] != nil }
        return started.max { (times[$0.id] ?? 0) < (times[$1.id] ?? 0) }
    }

    // MARK: Radio

    func playRadio(_ station: Track) {
        if current?.id == station.id {
            resume()
            return
        }
        saveState()
        bookID = nil
        isPodcast = false
        isShuffled = false
        queue = [station]
        unshuffledQueue = queue
        index = 0
        radioAddress = 0
        recentSongs = []
        streamNamesSongs = false
        feedWorks = false
        load(at: 0, autoplay: true)
    }

    private var radioAddresses: [String] {
        guard let current, let first = current.streamURL else { return [] }
        return [first] + (current.spareURLs ?? [])
    }

    // MARK: Radio connection
    // The radio has a player of its own, made new for every connection. A clock looks at it
    // once a second. Nothing here retries straight away, so a lost connection can't turn
    // into a storm of new ones.

    private func startRadio(_ station: Track) {
        stopRadio()
        radioRetries = 0
        radioHasPlayed = false
        startSongList(station)
        radioClock = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.radioTick()
            }
        }
        connectRadio()
    }

    private func connectRadio() {
        guard isRadio, isPlaying else { return }
        dropOldSleep()
        let addresses = radioAddresses
        guard !addresses.isEmpty, let url = URL(string: addresses[radioAddress % addresses.count]) else {
            radioGaveUp()
            return
        }
        dropRadioPlayer()
        isConnecting = true
        radioLastTime = 0
        radioSecondsStuck = 0
        radioSecondsPlayed = 0

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            pause()
            errorMessage = "The iPhone's sound is in use by another app. Try again in a moment."
            return
        }

        let item = AVPlayerItem(url: url)
        let reader = RadioReader { [weak self] text in self?.streamSaid(text) }
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        // Song names arrive on a queue of their own, never the one that draws the screen.
        output.setDelegate(reader, queue: radioQueue)
        item.add(output)
        radioReader = reader

        let fresh = AVPlayer(playerItem: item)
        radioPlayer = fresh
        applyVolume()
        radioWatcher = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                guard let self, let item, status == .failed,
                      item === self.radioPlayer?.currentItem else { return }
                self.radioLost()
            }
        fresh.play()
        updateLockScreen()
    }

    private func radioTick() {
        guard isRadio, isPlaying else { return }
        if case .at(let date) = sleep, Date() >= date {
            pause()
            setSleep(.off)
            return
        }
        updateFade(0)
        // No player means it's waiting to try again.
        guard let radioPlayer else { return }
        let now = radioPlayer.currentTime().seconds
        if now.isFinite, abs(now - radioLastTime) > 0.2 {
            radioLastTime = now
            radioSecondsStuck = 0
            radioSecondsPlayed += 1
            radioHasPlayed = true
            if isConnecting {
                isConnecting = false
                updateLockScreen()
            }
            // It has settled, so a later drop gets the full number of tries again.
            if radioSecondsPlayed == 20 { radioRetries = 0 }
        } else {
            radioSecondsStuck += 1
            if radioSecondsStuck == 3, !isConnecting { isConnecting = true }
            // Silent for 15 seconds: the connection is dead, even if nothing said so.
            if radioSecondsStuck >= 15 { radioLost() }
        }
    }

    /// The connection dropped. Wait a little, then try again, a few times at most.
    private func radioLost() {
        guard isRadio, isPlaying else { return }
        dropRadioPlayer()
        if !feedWorks {
            coverTask?.cancel()
            radioNow = nil
            radioCover = nil
        }
        radioRetries += 1
        // A station that never started gets one more try. One that was playing gets more patience.
        let limit = radioHasPlayed ? 6 : max(radioAddresses.count - 1, 1)
        guard radioRetries <= limit else {
            radioGaveUp()
            return
        }
        // Only move to a spare address if this one gave no sound at all.
        if radioSecondsPlayed == 0 { radioAddress += 1 }
        isConnecting = true
        updateLockScreen()
        let wait = Double(min(radioRetries * 2, 10))
        radioRetry?.cancel()
        radioRetry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            self?.connectRadio()
        }
    }

    private func radioGaveUp() {
        let name = current?.title ?? "this station"
        let wasPlaying = radioHasPlayed
        pause()
        errorMessage = wasPlaying
            ? "Lost the connection to \"\(name)\". Tap the station to try again."
            : "Can't play \"\(name)\" right now. Check your internet connection and try again."
    }

    /// Stops everything to do with the radio.
    private func stopRadio() {
        radioClock?.cancel()
        radioClock = nil
        radioRetry?.cancel()
        radioRetry = nil
        songListTask?.cancel()
        coverTask?.cancel()
        dropRadioPlayer()
        radioNow = nil
        radioCover = nil
        if isConnecting { isConnecting = false }
    }

    private func dropRadioPlayer() {
        radioWatcher = nil
        radioReader = nil
        guard let old = radioPlayer else { return }
        radioPlayer = nil
        old.pause()
        // Closing a broken connection can take a long time. Doing it in the background
        // means the screen never has to wait for it.
        let box = OldPlayer(old)
        DispatchQueue.global(qos: .utility).async { box.close() }
    }

    private func startSongList(_ station: Track) {
        guard let feed = SongFeed(addresses: radioAddresses) else { return }
        songListTask = Task { [weak self] in
            while !Task.isCancelled {
                let update = await feed.load()
                guard !Task.isCancelled else { return }
                self?.feedAnswered(update)
                do { try await Task.sleep(for: .seconds(feed.interval)) } catch { return }
            }
        }
    }

    private func feedAnswered(_ update: SongFeed.Update?) {
        guard isRadio, isPlaying else { return }
        feedWorks = update != nil
        guard let update else { return }
        for song in update.past { remember(song) }
        if let song = update.current {
            remember(RadioSong(title: song.title, artist: song.artist, time: clockNow, image: song.image))
        }
        showSong(update.current)
    }

    private var clockNow: String { Date().formatted(date: .omitted, time: .shortened) }

    /// Adds a song to the list, unless it's one of the last few already there.
    private func remember(_ song: RadioSong) {
        guard !recentSongs.prefix(6).contains(where: { $0.name == song.name }) else { return }
        // The same line must never be listed twice: that can upset the list on screen.
        recentSongs = Array(([song] + recentSongs.filter { $0.id != song.id }).prefix(40))
    }

    /// The stream says "Artist - Title", or its own name between songs.
    private func streamSaid(_ text: String) {
        guard isRadio, isPlaying, !feedWorks, let station = current else { return }
        let parts = text.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }
        let isSong = parts.count >= 2 && !parts[0].isEmpty && !parts[1].isEmpty
            && !text.lowercased().hasPrefix(station.title.lowercased())
        guard isSong else {
            if streamNamesSongs { showSong(nil) }
            return
        }
        streamNamesSongs = true
        let song = RadioSong(title: parts.dropFirst().joined(separator: " - "), artist: parts[0],
                             time: clockNow, image: nil)
        remember(song)
        showSong(song)
    }

    private func showSong(_ song: RadioSong?) {
        guard radioNow?.name != song?.name else { return }
        radioNow = song
        radioCover = nil
        updateLockScreen()
        coverTask?.cancel()
        guard let song else { return }
        coverTask = Task { [weak self] in
            var data: Data?
            if let image = song.image { data = try? await ArtworkSearch.fetch(image) }
            if data == nil, !Task.isCancelled {
                data = try? await ArtworkSearch.best(.song, title: song.title, artist: song.artist)
            }
            guard let data, !Task.isCancelled else { return }
            let name = await Task.detached { LibraryScanner.saveArtwork(data, isTemporary: true) }.value
            guard !Task.isCancelled, let self, self.radioNow?.name == song.name else { return }
            self.radioCover = name
            self.updateLockScreen()
        }
    }

    // MARK: Streamed episodes
    // An episode playing straight from the internet gets the same care as the radio:
    // its old connection is closed in the background, a clock notices when it goes quiet,
    // and it carries on from the same place after a short wait.

    /// Stops the main player's current item. A stream's player is swapped for a new one,
    /// so a dead connection is never closed on the thread that draws the screen.
    private func leaveCurrentItem() {
        endBlend()
        dropTwin()
        forgetSilences()
        forgetSeek()
        itemWatcher = nil
        if loadedFromWeb, player.currentItem != nil {
            swapPlayer()
        } else {
            player.pause()
        }
    }

    private func swapPlayer() {
        forgetSeek()
        let old = player
        if let timeObserver { old.removeTimeObserver(timeObserver) }
        timeObserver = nil
        playerWatcher = nil
        itemWatcher = nil
        old.pause()
        player = AVQueuePlayer()
        loadedItem = nil
        preparedItem = nil
        preparedTrackID = nil
        watchPlayer()
        let box = OldPlayer(old)
        DispatchQueue.global(qos: .utility).async { box.close() }
    }

    private func watchStream() {
        streamClock?.cancel()
        streamClock = nil
        streamLastTime = -1
        streamSecondsStuck = 0
        streamSecondsPlayed = 0
        guard loadedFromWeb else { return }
        streamClock = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.streamTick()
            }
        }
    }

    private func stopStreamWatch() {
        streamClock?.cancel()
        streamClock = nil
        streamRetry?.cancel()
        streamRetry = nil
        streamRetries = 0
    }

    private func streamTick() {
        // While waiting to try again, there's nothing to watch.
        guard loadedFromWeb, isPlaying, !isRadio, streamRetry == nil else { return }
        let now = player.currentTime().seconds
        if pendingSeek == nil, now.isFinite, abs(now - streamLastTime) > 0.2 {
            streamLastTime = now
            streamSecondsStuck = 0
            streamSecondsPlayed += 1
            if isConnecting {
                isConnecting = false
                updateLockScreen()
            }
            // It has settled, so a later drop gets the full number of tries again.
            if streamSecondsPlayed == 30 { streamRetries = 0 }
        } else {
            streamSecondsStuck += 1
            if streamSecondsStuck == 4, !isConnecting { isConnecting = true }
            // Nothing for 20 seconds: the connection is dead, even if nothing said so.
            if streamSecondsStuck >= 20 { streamLost() }
        }
    }

    /// The connection dropped. Wait a little, then carry on from the same place, a few times at most.
    private func streamLost() {
        guard loadedFromWeb, isPlaying, !isRadio, streamRetry == nil else { return }
        let place = pendingSeek ?? clock.time
        streamRetries += 1
        guard streamRetries <= 4 else {
            streamGaveUp(at: place)
            return
        }
        pendingSeek = place
        clock.time = place
        isConnecting = true
        swapPlayer()
        updateLockScreen()
        let wait = Double(streamRetries * 2)
        streamRetry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard let self else { return }
            self.streamRetry = nil
            guard self.loadedFromWeb, self.isPlaying, !self.isRadio else { return }
            self.load(at: self.pendingSeek ?? place, autoplay: true, isRetry: true)
        }
    }

    private func streamGaveUp(at place: Double) {
        let name = current?.title ?? "this episode"
        pendingSeek = place
        clock.time = place
        swapPlayer()
        pause()
        errorMessage = "Lost the connection to \"\(name)\". Your place is saved. Check your internet connection, then press play."
    }

    // MARK: Podcasts

    /// Plays an episode from where the listener stopped.
    func playEpisode(_ episode: Track) {
        if isPodcast, current?.id == episode.id {
            resume()
            return
        }
        saveState()
        // An unfinished episode goes back to the front of the queue.
        if isPodcast, let current, clock.time > 1, episodes[current.id]?.isPlayed != true {
            upNext.removeAll { $0.id == current.id }
            upNext.insert(current, at: 0)
        }
        startEpisode(episode, autoplay: true)
    }

    /// Plays an episode from a bookmark or a time in its notes.
    func playEpisode(_ episode: Track, at time: Double) {
        if isPodcast, current?.id == episode.id {
            seek(to: time)
            if !isPlaying { resume() }
            return
        }
        // Starts there straight away, without loading the old place first.
        episodes[episode.id] = EpisodeState(time: time)
        playEpisode(episode)
    }

    private func startEpisode(_ episode: Track, autoplay: Bool) {
        bookID = nil
        isPodcast = true
        isShuffled = false
        upNext.removeAll { $0.id == episode.id }
        queue = [episode]
        index = 0
        updateUpNext()
        let state = episodes[episode.id] ?? EpisodeState()
        if state.isPlayed, autoplay { episodes[episode.id] = EpisodeState() }
        load(at: state.isPlayed ? 0 : state.time, autoplay: autoplay)
    }

    func addToUpNext(_ episode: Track, first: Bool) {
        guard !(isPodcast && current?.id == episode.id) else { return }
        upNext.removeAll { $0.id == episode.id }
        upNext.insert(episode, at: first ? 0 : upNext.count)
        updateUpNext()
    }

    func removeFromUpNext(_ ids: Set<String>) {
        upNext.removeAll { ids.contains($0.id) }
        updateUpNext()
    }

    /// Keeps the queue the player shows the same as Up Next, and remembers it.
    private func updateUpNext() {
        if isPodcast, let current {
            queue = [current] + upNext
            unshuffledQueue = queue
        }
        if let data = try? JSONEncoder().encode(upNext) { settings.set(data, forKey: "upNext") }
    }

    func setPlayed(_ ids: [String], _ isPlayed: Bool) {
        for id in ids { episodes[id] = isPlayed ? EpisodeState(time: 0, isPlayed: true) : nil }
        writeEpisodes()
    }

    private func writeEpisodes() {
        if let data = try? JSONEncoder().encode(episodes) { settings.set(data, forKey: "episodes") }
    }

    // MARK: Lining up songs

    /// Songs can be lined up while music is in the player. Books, episodes and the radio have their own order.
    var canQueueSongs: Bool { current != nil && !isSpoken && !isRadio }

    /// Puts songs straight after the one playing. The rest of the album or playlist follows them.
    func playNext(_ tracks: [Track]) {
        guard canQueueSongs, let current else { return }
        dropPrepared()
        queue.insert(contentsOf: tracks, at: index + 1)
        let place = isShuffled ? (unshuffledQueue.firstIndex { $0.id == current.id } ?? unshuffledQueue.count - 1) : index
        unshuffledQueue.insert(contentsOf: tracks, at: min(place + 1, unshuffledQueue.count))
        saveSession()
    }

    func playLast(_ tracks: [Track]) {
        guard canQueueSongs else { return }
        dropPrepared()
        queue += tracks
        unshuffledQueue += tracks
        saveSession()
    }

    /// Takes a song out of what's playing. It stays in the library.
    func removeFromQueue(at position: Int) {
        guard canQueueSongs, queue.indices.contains(position), position != index else { return }
        dropPrepared()
        let track = queue.remove(at: position)
        if !isShuffled {
            unshuffledQueue = queue
        } else if let place = unshuffledQueue.lastIndex(where: { $0.id == track.id }) {
            unshuffledQueue.remove(at: place)
        }
        if position < index { index -= 1 }
        saveSession()
    }

    /// The radio doesn't use the main player at all.
    private func loadRadio(_ station: Track, autoplay: Bool) {
        if sleep == .endOfChapter { setSleep(.off) }
        chapterTask?.cancel()
        chapters = []
        leaveCurrentItem()
        put(nil)
        loadedFromWeb = false
        stopStreamWatch()
        pendingSeek = nil
        clock.time = 0
        clock.duration = 0
        isPlaying = autoplay
        updateButtons()
        saveSession()
        if autoplay { startRadio(station) } else { stopRadio() }
        updateLockScreen()
    }

    private func load(at time: Double, autoplay: Bool, isRetry: Bool = false) {
        guard let track = current else { return }
        if track.isLive == true {
            loadRadio(track, autoplay: autoplay)
            return
        }
        stopRadio()
        if isRetry {
            isConnecting = true
        } else {
            playedTicks = 0
            hasCounted = false
            streamRetries = 0
            streamRetry?.cancel()
            streamRetry = nil
        }
        if sleep == .endOfChapter { setSleep(.off) }
        chapterTask?.cancel()
        chapters = []
        clock.time = time
        clock.duration = track.duration
        pendingSeek = time
        isPlaying = autoplay

        // Exact timing means reading the whole file, so only do that for files on this device.
        let url = track.url
        let item = makeItem(url)
        leaveCurrentItem()
        loadedFromWeb = !url.isFileURL
        put(item)
        watchItem(item)
        applyVolume()
        watchStream()
        updateButtons()
        updateLockScreen()
        saveSession()

        findChapters(url)
    }

    private func makeItem(_ url: URL) -> AVPlayerItem {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: url.isFileURL])
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        return item
    }

    private func watchItem(_ item: AVPlayerItem) {
        itemWatcher = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                guard let self, let item, item === self.loadedItem else { return }
                self.itemChanged(status)
            }
    }

    private func findChapters(_ url: URL) {
        guard url.isFileURL else { return }
        chapterTask = Task { [weak self] in
            let found = await Self.readChapters(AVURLAsset(url: url))
            guard !Task.isCancelled else { return }
            self?.chapters = found
        }
    }

    // MARK: No gaps
    // The next song is lined up shortly before this one ends, so the player can run straight on.

    /// Makes this the only thing in the player.
    private func put(_ item: AVPlayerItem?) {
        forgetPlan()
        preparedItem = nil
        preparedPlayer = nil
        preparedTrackID = nil
        loadedItem = item
        // Mixing turns this off to start exactly on time.
        player.automaticallyWaitsToMinimizeStalling = true
        player.removeAllItems()
        if let item { player.insert(item, after: nil) }
    }

    /// What plays when this one ends by itself.
    private var followingIndex: Int? {
        if index + 1 < queue.count { return index + 1 }
        return repeatMode == .all && !isBook && queue.count > 1 ? 0 : nil
    }

    private func prepareNext(_ now: Double) {
        guard preparedItem == nil, !isPodcast, !loadedFromWeb, sleep != .endOfChapter,
              isBook || repeatMode != .one, clock.duration > 0, clock.duration - now < (isMixing ? 60 : 15 + crossfade),
              let loadedItem, let following = followingIndex else { return }
        let track = queue[following]
        guard track.streamURL == nil, FileManager.default.fileExists(atPath: track.url.path) else { return }
        let item = makeItem(track.url)
        if canBlend(into: following) {
            let next = AVQueuePlayer(playerItem: item)
            preparedPlayer = next
            preparedItem = item
            preparedTrackID = track.id
            if isMixing { planMix(next, item) }
            return
        }
        guard player.canInsert(item, after: loadedItem) else { return }
        player.insert(item, after: loadedItem)
        preparedItem = item
        preparedTrackID = track.id
        if isMixing, !isSpoken {
            Task { [weak self] in
                for _ in 0..<50 where item.status == .unknown {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
                // Not once it's playing.
                guard let self, self.preparedItem === item else { return }
                self.addBassCut(item)
            }
        }
    }

    /// Call when what comes next has changed.
    private func dropPrepared() {
        if let loadedItem { bassCuts.object(forKey: loadedItem)?.swap = nil }
        forgetPlan()
        if let preparedItem, preparedPlayer == nil { player.remove(preparedItem) }
        preparedPlayer = nil
        preparedItem = nil
        preparedTrackID = nil
    }

    /// The player has run on into the next song. Catch up with it.
    private func adoptPrepared() -> Bool {
        guard let item = preparedItem, player.items().contains(item),
              let following = followingIndex, queue[following].id == preparedTrackID else { return false }
        moveOn(to: following, item)
        return true
    }

    /// Makes a song that's already in the player the current one.
    private func moveOn(to following: Int, _ item: AVPlayerItem) {
        forgetPlan()
        dropTwin()
        preparedItem = nil
        preparedPlayer = nil
        preparedTrackID = nil
        forgetSilences()
        index = following
        loadedItem = item
        forgetSeek()
        pendingSeek = nil
        playedTicks = 0
        hasCounted = false
        chapterTask?.cancel()
        chapters = []
        clock.time = 0
        clock.duration = queue[following].duration
        watchItem(item)
        applyVolume()
        updateButtons()
        updateLockScreen()
        saveSession()
        findChapters(queue[following].url)
    }

    // MARK: Crossfade and mix
    // The next song starts in a second player while this one fades out in its own.
    // With a crossfade that takes a set time. A mix listens to both songs first, and brings the
    // next one in on the beat, at the same speed.

    nonisolated static let crossfadeKey = "crossfadeSeconds"

    /// The setting's value for mixing. Above zero it's the seconds of a crossfade.
    nonisolated static let mixValue = -1

    private var isMixing: Bool { settings.integer(forKey: Self.crossfadeKey) == Self.mixValue }
    private var crossfade: Double { Double(max(0, min(12, settings.integer(forKey: Self.crossfadeKey)))) }

    /// Not for books, very short songs, or an album playing in order, where songs may be meant to run on.
    private func canBlend(into following: Int) -> Bool {
        guard isMixing || crossfade > 0, !isSpoken, let current else { return false }
        let next = queue[following]
        guard min(clock.duration, next.duration) >= (isMixing ? 60 : crossfade * 3) else { return false }
        let isSameAlbum = !next.album.isEmpty && next.album == current.album && next.folder == current.folder
        let isNextOnAlbum = isSameAlbum && next.trackNumber == current.trackNumber + 1
        return !isNextOnAlbum
    }

    /// Starts the mix when the time has come. True if it did.
    private func blendIfDue(_ now: Double) -> Bool {
        let left = clock.duration - now
        guard let next = preparedPlayer, let item = preparedItem, item.status == .readyToPlay,
              left > 0.5, sleep != .endOfChapter,
              let following = followingIndex, queue[following].id == preparedTrackID else { return false }
        let plan = mixPlan
        if let plan {
            // Just over one tick early, so the start can be set to the exact moment.
            guard plan.outAt - now <= 1.1 else { return false }
        } else {
            // No plan in time, or no mixing: a plain fade.
            guard left <= (isMixing ? 4 : max(1, crossfade)) else { return false }
        }
        let old = player
        // Not 1 if this song is still at the speed of the last mix.
        let oldRate = Double(old.rate)
        switchPlayer(to: next)
        moveOn(to: following, item)
        var length = left
        var wait = 0.0
        if let plan {
            (wait, length) = startMix(plan, old: old, oldRate: oldRate, oldEnd: now + left)
        } else {
            startAudio()
        }
        guard isPlaying else {
            endBlend()
            return true
        }
        runBlend(after: wait, length: length, every: 50)
        return true
    }

    /// Starts the new song at the exact moment. Gives how long until then, and how long the mix takes.
    private func startMix(_ plan: MixPlan, old: AVPlayer, oldRate: Double, oldEnd: Double) -> (Double, Double) {
        let speed = oldRate > 0 ? oldRate : 1
        let place = old.currentTime().seconds
        let clockNow = CMClockGetTime(CMClockGetHostTimeClock())
        var outAt = plan.outAt
        // Too late for the planned moment, for example after a jump. Take the next beat.
        let soonest = place + 0.15 * speed
        if outAt < soonest {
            outAt = plan.beat.map { outAt + ((soonest - outAt) / $0).rounded(.up) * $0 } ?? soonest
        }
        let wait = max(0, (outAt - place) / speed)
        var rate = plan.rate * speed
        if abs(rate - 1) < 0.002 { rate = 1 }
        player.defaultRate = 1
        player.setRate(Float(rate), time: CMTime(seconds: plan.inAt, preferredTimescale: 48_000),
                       atHostTime: clockNow + CMTime(seconds: wait, preferredTimescale: 1_000_000))
        clock.time = plan.inAt
        updateLockScreen()
        if rate != 1 {
            // One bar after the mix, on the first beat.
            prepareTwin(at: plan.inAt + (plan.length + 4 * (plan.beat ?? 0.5)) * plan.rate, rate: rate)
        }
        let length = max(0.5, min(plan.length, oldEnd - outAt))
        if let loadedItem { swapBass(from: old.currentItem, to: loadedItem, plan, outAt: outAt, length: length) }
        return (wait, length / speed)
    }

    /// Listens to the end of this song and the start of the next, and decides how to join them.
    private func planMix(_ next: AVQueuePlayer, _ item: AVPlayerItem) {
        guard let loadedItem else { return }
        // Needed for starting at an exact moment. Files on this device never have to wait.
        next.automaticallyWaitsToMinimizeStalling = false
        // Sounds better than the one for speech when music changes speed.
        item.audioTimePitchAlgorithm = .spectral
        let oldAsset = loadedItem.asset, newAsset = item.asset
        let window = 45.0
        let start = max(0, clock.duration - window)
        planTask = Task { [weak self] in
            let work = Task.detached(priority: .utility) { () -> MixPlan? in
                guard let ending = await SoundReader.edge(oldAsset, from: start, length: window),
                      let opening = await SoundReader.edge(newAsset, from: 0, length: window) else { return nil }
                return MixPlan.make(ending: ending, opening: opening)
            }
            let plan = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let plan, !Task.isCancelled else { return }
            for _ in 0..<100 where item.status != .readyToPlay || next.status != .readyToPlay {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard item.status == .readyToPlay, next.status == .readyToPlay else { return }
            guard let self, self.preparedPlayer === next else { return }
            self.addBassCut(item)
            // Before it gets ready to play, so the very first sound has no bass.
            self.swapBass(from: nil, to: item, plan, outAt: plan.outAt, length: plan.length)
            _ = await next.seek(to: CMTime(seconds: plan.inAt, preferredTimescale: 48_000),
                                toleranceBefore: .zero, toleranceAfter: .zero)
            // It may have been dropped or started meanwhile.
            guard !Task.isCancelled, self.preparedPlayer === next else { return }
            self.mixPlan = plan
            self.swapBass(from: self.loadedItem, to: item, plan, outAt: plan.outAt, length: plan.length)
            _ = await next.preroll(atRate: Float(plan.rate))
        }
    }

    // MARK: Swapping the bass
    // Two basslines at once sound muddy. Halfway through a mix, on the first beat of a bar, the old
    // song's bass goes and the new one's comes in.

    nonisolated static let bassSwapKey = "bassSwap"

    private func addBassCut(_ item: AVPlayerItem) {
        guard isMixing, settings.object(forKey: Self.bassSwapKey) as? Bool ?? true,
              bassCuts.object(forKey: item) == nil, let cut = BassTap.add(to: item) else { return }
        bassCuts.setObject(cut, forKey: item)
    }

    /// Only when the beats match, and only if both songs can do it. Otherwise one would be left without bass.
    private func swapBass(from old: AVPlayerItem?, to new: AVPlayerItem, _ plan: MixPlan, outAt: Double, length: Double) {
        guard let beat = plan.beat, let newCut = bassCuts.object(forKey: new),
              let playing = old ?? loadedItem, let oldCut = bassCuts.object(forKey: playing) else { return }
        newCut.swap = BassCut.Swap(at: plan.inAt + length / 2 * plan.rate, over: beat * plan.rate, comesIn: true)
        if old != nil { oldCut.swap = BassCut.Swap(at: outAt + length / 2, over: beat, comesIn: false) }
    }

    private func forgetPlan() {
        planTask?.cancel()
        planTask = nil
        mixPlan = nil
    }

    // iOS leaves a short gap each time a player's speed changes. So a mixed song is never
    // brought back to its own speed. A second copy of it, already at that speed, takes over on the beat.

    private func prepareTwin(at place: Double, rate: Double) {
        dropTwin()
        guard let current else { return }
        let playing = player
        let item = makeItem(current.url)
        let next = AVQueuePlayer(playerItem: item)
        next.automaticallyWaitsToMinimizeStalling = false
        next.volume = 0
        twin = next
        let start = CMTime(seconds: place, preferredTimescale: 48_000)
        twinTask = Task { [weak self] in
            for _ in 0..<50 where item.status != .readyToPlay || next.status != .readyToPlay {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            // If anything goes wrong, the song just stays at the speed of the mix.
            guard item.status == .readyToPlay, next.status == .readyToPlay else { return }
            self?.addBassCut(item)
            _ = await next.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled else { return }
            _ = await next.preroll(atRate: 1)
            var left = (place - playing.currentTime().seconds) / rate
            while left > 0.8 {
                do { try await Task.sleep(for: .seconds(min(0.5, left - 0.6))) } catch { return }
                left = (place - playing.currentTime().seconds) / rate
            }
            guard !Task.isCancelled, left > 0.1, let self, self.twin === next, self.player === playing else { return }
            next.setRate(1, time: start, atHostTime: CMClockGetTime(CMClockGetHostTimeClock())
                + CMTime(seconds: left, preferredTimescale: 1_000_000))
            do { try await Task.sleep(for: .seconds(left + 0.01)) } catch { return }
            guard !Task.isCancelled, self.twin === next, self.player === playing, self.isPlaying else { return }
            self.twin = nil
            self.twinTask = nil
            // The next mix may have been planned already.
            if let before = self.loadedItem { self.bassCuts.object(forKey: item)?.swap = self.bassCuts.object(forKey: before)?.swap }
            // A next song lined up in the old player would be lost with it.
            if self.preparedPlayer == nil { self.dropPrepared() }
            self.switchPlayer(to: next)
            self.loadedItem = item
            self.watchItem(item)
            self.runBlend(after: 0, length: 0.06, every: 8)
        }
    }

    private func dropTwin() {
        twinTask?.cancel()
        twinTask = nil
        twin?.pause()
        twin = nil
    }

    /// Makes another player the main one. The old one plays on until the blend is over.
    private func switchPlayer(to next: AVQueuePlayer) {
        endBlend()
        let old = player
        if let timeObserver { old.removeTimeObserver(timeObserver) }
        timeObserver = nil
        playerWatcher = nil
        itemWatcher = nil
        fadingLevel = Double(old.volume) / max(fade, 0.02)
        fadingPlayer = old
        blend = 0
        next.volume = 0
        player = next
        watchPlayer()
    }

    private func runBlend(after wait: Double, length: Double, every milliseconds: Int) {
        let began = Date().addingTimeInterval(wait)
        blendTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.mix(Date().timeIntervalSince(began) / length)
                do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
            }
        }
    }

    /// How far the mix has got, from 0 to 1. Together the two songs stay about equally loud.
    private func mix(_ part: Double) {
        guard fadingPlayer != nil, part < 1 else {
            endBlend()
            return
        }
        let angle = max(0, part) * Double.pi / 2
        blend = sin(angle)
        fadingPlayer?.volume = Float(fadingLevel * fade * cos(angle))
        applyVolume()
    }

    private func endBlend() {
        blendTask?.cancel()
        blendTask = nil
        guard let old = fadingPlayer else { return }
        fadingPlayer = nil
        // Whatever happens, the song that's left has all its bass.
        if let loadedItem, let cut = bassCuts.object(forKey: loadedItem), cut.swap?.comesIn == true { cut.swap = nil }
        old.pause()
        let box = OldPlayer(old)
        DispatchQueue.global(qos: .utility).async { box.close() }
        blend = 1
        applyVolume()
    }

    // MARK: Skipping silences
    // Pauses are found a few minutes ahead, then played three times as fast. Nothing can be
    // heard in them, so it sounds like a jump. It needs the whole file, so streams are left alone.

    nonisolated static let skipSilenceKey = "skipSilence"
    /// How much of each pause is kept at normal speed, so words aren't clipped.
    private static let keepBefore = 0.2
    private static let keepAfter = 0.3

    private var skipsSilence: Bool {
        settings.bool(forKey: Self.skipSilenceKey) && isSpoken && !loadedFromWeb && !isRadio
    }

    /// Call when the setting has been changed.
    func skipSilenceChanged() {
        forgetSilences()
        if isPlaying, isSpoken, pendingSeek == nil { player.rate = Float(speed) }
    }

    private func forgetSilences() {
        silenceTask?.cancel()
        silenceTask = nil
        silences = []
        measured = nil
        canMeasure = true
        isHurrying = false
        dropPauseWatcher()
    }

    private func dropPauseWatcher() {
        if let pauseWatcher { pauseWatcher.player.removeTimeObserver(pauseWatcher.token) }
        pauseWatcher = nil
    }

    private func hurryThroughSilence(_ now: Double) {
        guard skipsSilence, isPlaying, pendingSeek == nil, !isSeeking else { return }
        let isPause = silences.contains { now >= $0.start + Self.keepBefore && now < $0.end - Self.keepAfter }
        guard isPause != isHurrying else { return }
        isHurrying = isPause
        player.rate = Float(isPause ? min(speed * 3, 5) : speed)
    }

    /// Measures the next few minutes, if that hasn't been done.
    private func measureAhead(_ now: Double) {
        guard skipsSilence, canMeasure, silenceTask == nil, let item = loadedItem, clock.duration > 0 else { return }
        var start = now
        if let measured, measured.contains(now) {
            guard measured.upperBound - now < 60, measured.upperBound < clock.duration - 1 else { return }
            // Overlap a little, so a pause on the border is seen whole.
            start = max(now, measured.upperBound - 3)
        } else {
            silences = []
            measured = nil
        }
        let end = min(start + SilenceFinder.window, clock.duration)
        guard end - start > 1 else { return }
        let asset = item.asset
        silenceTask = Task { [weak self] in
            let work = Task.detached(priority: .utility) {
                await SilenceFinder.find(in: asset, from: start, length: end - start)
            }
            let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self else { return }
            self.silenceTask = nil
            guard let found else {
                // This file can't be measured. Play it as usual.
                self.canMeasure = false
                return
            }
            self.silences = SilenceFinder.merge(self.silences, found)
            self.measured = min(self.measured?.lowerBound ?? start, start)...end
            self.watchPauses()
        }
    }

    /// Asks the player to say exactly when each pause starts and ends.
    private func watchPauses() {
        dropPauseWatcher()
        let times = silences.flatMap { [$0.start + Self.keepBefore, $0.end - Self.keepAfter] }
            .map { NSValue(time: CMTime(seconds: $0 + 0.01, preferredTimescale: 1000)) }
        guard !times.isEmpty else { return }
        let token = player.addBoundaryTimeObserver(forTimes: times, queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = self.player.currentTime().seconds
                if now.isFinite { self.hurryThroughSilence(now) }
            }
        }
        pauseWatcher = (player, token)
    }

    // MARK: Volume

    nonisolated static let evenVolumeKey = "evenVolume"

    /// Turns loud albums down to match quiet ones, and fades out at the end of the sleep timer.
    func applyVolume() {
        radioPlayer?.volume = Float(fade)
        var level = fade * blend
        if settings.object(forKey: Self.evenVolumeKey) as? Bool ?? true, let gain = current?.gain {
            level *= pow(10, min(0, max(-24, gain)) / 20)
        }
        player.volume = Float(level)
    }

    private func updateFade(_ now: Double) {
        var secondsLeft: Double?
        var length = 20.0
        switch sleep {
        case .off:
            break
        case .at(let date):
            secondsLeft = date.timeIntervalSinceNow
        case .endOfChapter:
            length = 8
            let end = sleepStopTime ?? clock.duration
            if end > 0 { secondsLeft = (end - now) / (isSpoken ? speed : 1) }
        }
        let level = secondsLeft.map { min(1, max(0.02, $0 / length)) } ?? 1
        if abs(level - fade) > 0.01 {
            fade = level
            applyVolume()
        }
        // A shake only counts in the last two minutes, so walking about doesn't set it off.
        if case .at = sleep, let secondsLeft, secondsLeft < 120 {
            shake.start { [weak self] in self?.addSleepTime() }
        }
    }

    private func addSleepTime() {
        guard case .at = sleep else { return }
        setSleep(.at(Date().addingTimeInterval(15 * 60)))
    }

    /// A timer that ran out while nothing was playing no longer counts.
    private func dropOldSleep() {
        if case .at(let date) = sleep, date <= Date() { setSleep(.off) }
    }

    private func itemChanged(_ status: AVPlayerItem.Status) {
        switch status {
        case .readyToPlay:
            guard let start = pendingSeek else { return }
            pendingSeek = nil
            if let length = loadedItem?.duration, length.isNumeric, length.seconds > 0 {
                clock.duration = length.seconds
            }
            if let loadedItem, !isSpoken, !loadedFromWeb { addBassCut(loadedItem) }
            if start > 0 { moveTo(start) }
            if isPlaying { startAudio() }
            updateLockScreen()
        case .failed:
            if loadedFromWeb {
                // Try again from the same place. If nothing is playing, wait until play is pressed.
                if isPlaying { streamLost() }
                return
            }
            isPlaying = false
            pendingSeek = nil
            let name = current?.title ?? "this file"
            errorMessage = isPodcast
                ? "Can't play \"\(name)\". Check your internet connection and try again."
                : "Can't play \"\(name)\". It may be damaged or copy-protected."
            updateLockScreen()
        default:
            break
        }
    }

    // MARK: Controls

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        if isRadio {
            // Join the live programme again, not the place it was paused.
            if !isPlaying { load(at: 0, autoplay: true) }
            return
        }
        if isBook, !isPlaying, let bookID {
            let back = rewindSeconds(bookID)
            if back > 0, clock.time > 1 { seek(to: clock.time - back) }
            markListened()
        }
        isPlaying = true
        if player.currentItem == nil || player.currentItem?.status == .failed {
            load(at: pendingSeek ?? clock.time, autoplay: true)
        } else if pendingSeek == nil {
            startAudio()
        }
        updateLockScreen()
    }

    func pause() {
        player.pause()
        endBlend()
        dropTwin()
        isHurrying = false
        isPlaying = false
        if isRadio {
            // Let go of the stream, so it stops using data.
            stopRadio()
        }
        streamRetry?.cancel()
        streamRetry = nil
        if isConnecting { isConnecting = false }
        shake.stop()
        saveState()
        markListened()
        updateLockScreen()
    }

    private func startAudio() {
        dropOldSleep()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: isVideo ? .moviePlayback : (isSpoken ? .spokenAudio : .default))
            try session.setActive(true)
        } catch {
            isPlaying = false
            errorMessage = "The iPhone's sound is in use by another app. Try again in a moment."
            return
        }
        isHurrying = false
        player.defaultRate = Float(isSpoken ? speed : 1)
        player.rate = player.defaultRate
    }

    func seek(to time: Double) {
        guard !isRadio else { return }
        // Some streams don't say how long they are at first. Then only the start is a limit.
        let end = clock.duration > 0 ? max(0, clock.duration - 0.5) : Double.greatestFiniteMagnitude
        let target = min(max(0, time), end)
        clock.time = target
        // A jump makes a gap anyway, so this is the moment to leave the speed of a mix.
        dropTwin()
        if isPlaying, !isSpoken, player.rate > 0, player.rate != 1 { player.rate = 1 }
        // A jump in a stream can take a while. Give it the full time before calling the connection dead.
        streamSecondsStuck = 0
        sleepStopTime = nil
        if pendingSeek != nil {
            pendingSeek = target
        } else {
            moveTo(target)
        }
        if sleep == .endOfChapter { setSleep(.endOfChapter) }
        updateLockScreen()
    }

    private func moveTo(_ time: Double, isSecondTry: Bool = false) {
        seekNumber += 1
        let number = seekNumber
        isSeeking = true
        // Files can be exact. A stream gets there much faster if it may be a second out.
        let slack = loadedFromWeb ? CMTime(seconds: 1, preferredTimescale: 1000) : CMTime.zero
        player.seek(to: CMTime(seconds: time, preferredTimescale: 1000),
                    toleranceBefore: slack, toleranceAfter: slack) { [weak self] finished in
            Task { @MainActor [weak self] in
                self?.seekEnded(number, target: time, finished: finished, isSecondTry: isSecondTry)
            }
        }
    }

    private func seekEnded(_ number: Int, target: Double, finished: Bool, isSecondTry: Bool) {
        // A newer move has replaced this one.
        guard number == seekNumber else { return }
        // The player sometimes gives up on a move by itself. Ask once more before going back.
        if !finished, !isSecondTry {
            moveTo(target, isSecondTry: true)
            return
        }
        isSeeking = false
        let now = player.currentTime().seconds
        guard now.isFinite else { return }
        clock.time = now
        updateLockScreen()
        if finished, loadedFromWeb, abs(now - target) > 15 {
            errorMessage = "This episode's server doesn't allow jumping while streaming. Download the episode first, then the slider will work."
        }
    }

    private func forgetSeek() {
        seekNumber += 1
        isSeeking = false
    }

    /// Jumps by a number of seconds, moving into the next or previous file of a book if needed.
    func skip(_ seconds: Double) {
        let target = clock.time + seconds
        if target < 0, isBook, index > 0 {
            index -= 1
            load(at: max(0, (current?.duration ?? 0) + target), autoplay: isPlaying)
        } else if target >= clock.duration, clock.duration > 0, isBook, index + 1 < queue.count {
            index += 1
            load(at: 0, autoplay: isPlaying)
        } else {
            seek(to: target)
        }
    }

    func next() {
        guard !isRadio else { return }
        if isPodcast {
            guard let episode = upNext.first else { return }
            saveState()
            startEpisode(episode, autoplay: isPlaying)
            return
        }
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
        if isPodcast {
            playEpisode(queue[newIndex])
            return
        }
        index = newIndex
        load(at: 0, autoplay: true)
    }

    func toggleShuffle() {
        guard !isSpoken, let playing = current else { return }
        dropPrepared()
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
        dropPrepared()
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
        isHurrying = false
        if isPlaying, isSpoken, pendingSeek == nil { player.rate = Float(value) }
        updateLockScreen()
    }

    func setSleep(_ mode: SleepMode) {
        sleep = mode
        sleepStopTime = nil
        shake.stop()
        fade = 1
        applyVolume()
        if mode == .endOfChapter { dropPrepared() }
        if mode == .endOfChapter, !isPodcast,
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
        clear()
    }

    /// Stops and puts the player away. Your place in a book or episode is kept.
    func close() {
        saveState()
        clear()
    }

    private func clear() {
        leaveCurrentItem()
        stopRadio()
        put(nil)
        loadedFromWeb = false
        stopStreamWatch()
        chapterTask?.cancel()
        isPlaying = false
        pendingSeek = nil
        queue = []
        unshuffledQueue = []
        index = 0
        bookID = nil
        isPodcast = false
        chapters = []
        clock.time = 0
        clock.duration = 0
        setSleep(.off)
        saveSession()
        updateLockScreen()
    }

    // MARK: While playing

    private func watchPlayer() {
        // Keep the sound going when the phone is locked during a video.
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        watchVideoButtons()
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
    }

    /// The video has its own play and pause buttons. Keep ours in step with them.
    private func watchVideoButtons() {
        playerWatcher = player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isVideo, self.pendingSeek == nil else { return }
                let isRunning = self.player.timeControlStatus != .paused
                guard isRunning != self.isPlaying else { return }
                self.isPlaying = isRunning
                if !isRunning {
                    self.clock.time = max(0, self.player.currentTime().seconds)
                    self.saveState()
                }
                self.updateLockScreen()
            }
    }

    private func tick() {
        guard isPlaying, pendingSeek == nil, !isRadio, player.currentItem === loadedItem else { return }
        // The real length can arrive after an episode has started.
        if let length = player.currentItem?.duration, length.isNumeric, length.seconds > 0,
           abs(length.seconds - clock.duration) > 1 {
            clock.duration = length.seconds
            updateLockScreen()
        }
        // Until the player gets there it still reports the old place, which would pull the slider back.
        guard !isSeeking else { return }
        let now = player.currentTime().seconds
        guard now.isFinite else { return }
        clock.time = now

        if case .at(let date) = sleep, Date() >= date {
            // Pause first: turning the timer off brings the volume back.
            pause()
            setSleep(.off)
            return
        }
        if let stop = sleepStopTime, now >= stop {
            pause()
            setSleep(.off)
            return
        }
        updateFade(now)
        countListening()
        prepareNext(now)
        if blendIfDue(now) { return }
        measureAhead(now)
        hurryThroughSilence(now)
        if Date().timeIntervalSince(lastSave) > 5 {
            saveState()
            markListened()
            // Skipping makes the Lock Screen's own clock run behind.
            if skipsSilence { updateLockScreen() }
        }
    }

    /// Half a minute of listening, or half of a very short song, counts as played.
    private func countListening() {
        guard !isSpoken, !hasCounted, let current else { return }
        playedTicks += 1
        guard Double(playedTicks) / 2 >= min(30, max(5, clock.duration / 2)) else { return }
        hasCounted = true
        onHeard?(current.id)
    }

    private func trackEnded() {
        let stopNow = sleep == .endOfChapter
        if stopNow { setSleep(.off) }

        guard !isRadio else { return }
        if isPodcast {
            if let current { setPlayed([current.id], true) }
            if let episode = upNext.first {
                startEpisode(episode, autoplay: !stopNow)
            } else {
                load(at: 0, autoplay: false)
            }
            return
        }

        if repeatMode == .one, !isBook, !stopNow {
            load(at: 0, autoplay: true)
        } else if !stopNow, adoptPrepared() {
            return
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
                guard let self, let item = note.object as? AVPlayerItem else { return }
                if item === self.radioPlayer?.currentItem {
                    self.radioLost()
                } else if item === self.loadedItem {
                    // A stream that stops well before its end has lost its connection.
                    let isCutShort = self.loadedFromWeb && item.duration.isNumeric
                        && self.clock.time < item.duration.seconds - 30
                    if isCutShort { self.streamLost() } else { self.trackEnded() }
                }
            }
            .store(in: &watchers)

        center.publisher(for: .AVPlayerItemFailedToPlayToEndTime)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let item = note.object as? AVPlayerItem else { return }
                if item === self.radioPlayer?.currentItem {
                    self.radioLost()
                } else if item === self.loadedItem, self.loadedFromWeb {
                    self.streamLost()
                }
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
        // Under a second in counts as not started, so a finished episode stays finished.
        if isPodcast, clock.time > 1 {
            episodes[current.id] = EpisodeState(time: clock.time)
            writeEpisodes()
        }
        settings.set(clock.time, forKey: "session.time")
    }

    private func writeProgress() {
        if let data = try? JSONEncoder().encode(progress) { settings.set(data, forKey: "bookProgress") }
    }

    private func saveSession() {
        let episode = isPodcast ? current : nil
        settings.set(episode.flatMap { try? JSONEncoder().encode($0) }, forKey: "session.episode")
        settings.set(queue.map(\.id), forKey: "session.queue")
        settings.set(index, forKey: "session.index")
        settings.set(bookID, forKey: "session.book")
        settings.set(clock.time, forKey: "session.time")
    }

    /// Puts back what was playing last time, paused.
    func restoreSession(from library: [Track]) {
        if queue.isEmpty, let data = settings.data(forKey: "session.episode"),
           let episode = try? JSONDecoder().decode(Track.self, from: data) {
            startEpisode(episode, autoplay: false)
            return
        }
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

    // MARK: Backup

    /// Adds what a backup holds to what's here.
    func restore(progress saved: [String: BookProgress], episodes savedEpisodes: [String: EpisodeState],
                 upNext savedUpNext: [Track]) {
        progress.merge(saved) { _, new in new }
        writeProgress()
        episodes.merge(savedEpisodes) { _, new in new }
        writeEpisodes()
        if upNext.isEmpty {
            // Only podcast episodes with a web address belong here.
            upNext = savedUpNext.filter { $0.id != current?.id && $0.id.hasPrefix("podcast:") && isWebAddress($0.streamURL) }
            updateUpNext()
        }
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
        center.skipBackwardCommand.isEnabled = isSpoken
        center.skipForwardCommand.isEnabled = isSpoken
        center.nextTrackCommand.isEnabled = !isSpoken && !isRadio
        center.previousTrackCommand.isEnabled = !isSpoken && !isRadio
        center.changePlaybackPositionCommand.isEnabled = !isRadio
    }

    private func updateLockScreen() {
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: titleText,
            MPMediaItemPropertyArtist: artistText,
            MPNowPlayingInfoPropertyIsLiveStream: isRadio,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: clock.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? (isSpoken ? speed : 1) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: isSpoken ? speed : 1
        ]
        if let name = artworkName, let image = ArtworkStore.image(name) {
            info[MPMediaItemPropertyArtwork] = lockScreenArtwork(image)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

/// Takes a finished radio player to a background thread, to be closed there.
private final class OldPlayer: @unchecked Sendable {
    private var player: AVPlayer?

    init(_ player: AVPlayer) { self.player = player }

    func close() {
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}

/// Listens for song names sent along with a radio stream.
private final class RadioReader: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    private let onText: @MainActor (String) -> Void

    init(onText: @escaping @MainActor (String) -> Void) { self.onText = onText }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                        didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                        from track: AVPlayerItemTrack?) {
        let items = groups.flatMap(\.items)
        let send = onText
        Task { @MainActor in
            func text(_ identifiers: [AVMetadataIdentifier]) async -> String {
                for item in items {
                    guard let identifier = item.identifier, identifiers.contains(identifier) else { continue }
                    let value = (try? await item.load(.stringValue)) ?? nil
                    let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
                return ""
            }
            let whole = await text([.icyMetadataStreamTitle])
            if !whole.isEmpty {
                send(whole)
                return
            }
            // Other kinds of stream send the artist and the title apart.
            let title = await text([.commonIdentifierTitle, .id3MetadataTitleDescription])
            let artist = await text([.commonIdentifierArtist, .id3MetadataLeadPerformer])
            if !title.isEmpty { send(artist.isEmpty ? title : artist + " - " + title) }
        }
    }
}

/// Outside the class because iOS asks for the picture on a background thread.
private func lockScreenArtwork(_ image: UIImage) -> MPMediaItemArtwork {
    MPMediaItemArtwork(boundsSize: image.size) { _ in image }
}
