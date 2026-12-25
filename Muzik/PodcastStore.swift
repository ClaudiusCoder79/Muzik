import Foundation

struct PodcastResult: Decodable, Identifiable, Sendable {
    let collectionName: String?
    let artistName: String?
    let artworkUrl100: String?
    let feedUrl: String?
    var id: String { feedUrl ?? "" }
}

/// The podcasts the listener follows.
@MainActor
final class PodcastStore: ObservableObject {
    @Published private(set) var podcasts: [Podcast] = []
    @Published private(set) var isRefreshing = false
    /// How an import from a file is getting on. Nil when none is running.
    @Published private(set) var importStatus: String?
    @Published var errorMessage: String?
    /// Podcasts that Muzik has twice closed on while loading them. They're only tried again by hand.
    @Published private(set) var setAside: Set<String> = []

    nonisolated static let autoRefreshKey = "autoRefreshPodcasts"
    private static let refreshKey = "podcastsRefreshStarted"
    private static let strikesKey = "podcastStrikes"
    private let settings = UserDefaults.standard
    /// How many times Muzik has closed while loading each podcast.
    private var strikes: [String: Int] = [:]
    private var loading: Set<String> = []
    private var isHidden = false
    private let saving = DispatchQueue(label: "muzik.podcasts", qos: .utility)

    init() {
        Folders.createAll()
        if let data = try? Data(contentsOf: Folders.podcasts),
           let saved = try? JSONDecoder().decode([Podcast].self, from: data) {
            podcasts = saved
        }
        strikes = settings.dictionary(forKey: Self.strikesKey) as? [String: Int] ?? [:]
        setAside = Set(strikes.filter { $0.value >= 2 }.keys)
        // Say so once, when a podcast is first set aside.
        let fresh = podcasts.filter { strikes[$0.id] == 2 }
        if !fresh.isEmpty {
            for show in fresh { strikes[show.id] = 3 }
            settings.set(strikes, forKey: Self.strikesKey)
            let names = fresh.map { "\"" + $0.title + "\"" }.joined(separator: ", ")
            errorMessage = "Muzik closed twice while loading " + names
                + ", so it's now left out when podcasts update by themselves. Everything else works as usual. "
                + "To try it again, pull down on the Podcasts screen."
        }
    }

    func podcast(_ id: String) -> Podcast? { podcasts.first { $0.id == id } }

    // MARK: Finding and following

    /// Looks in Apple's public podcast directory.
    func search(_ text: String) async throws -> [PodcastResult] {
        struct Answer: Decodable { let results: [PodcastResult] }
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "term", value: text),
            URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "GB"),
            URLQueryItem(name: "limit", value: "30")
        ]
        guard let url = components?.url else { return [] }
        let data = try await Self.download(url)
        var seen = Set<String>()
        return try JSONDecoder().decode(Answer.self, from: data).results.filter {
            $0.feedUrl != nil && seen.insert($0.id).inserted
        }
    }

    /// Returns a message if it didn't work.
    func follow(_ address: String) async -> String? {
        var address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.lowercased().hasPrefix("http") { address = "https://" + address }
        guard podcast(address) == nil else { return nil }
        guard isWebAddress(address), let url = URL(string: address) else { return "That address doesn't look right." }
        do {
            guard var podcast = try await Self.readFeed(url, address: address) else {
                return "That address isn't a podcast feed."
            }
            podcast.artwork = await Self.downloadArtwork(podcast.artworkURL)
            guard self.podcast(address) == nil else { return nil }
            podcasts.append(podcast)
            sortAndSave()
            return nil
        } catch {
            return "Couldn't load this podcast. Check your connection and try again."
        }
    }

    /// Follows a podcast found by searching. It's in the list straight away, and its episodes load after.
    /// If they don't load, it stays in the list and is tried again at every refresh.
    func follow(_ result: PodcastResult) async -> String? {
        guard isWebAddress(result.feedUrl), podcast(result.id) == nil else { return nil }
        let show = Podcast(id: result.id, title: result.collectionName ?? result.id, author: result.artistName ?? "",
                           about: "", artworkURL: nil, artwork: nil, followedAt: Date(), episodes: [])
        podcasts.append(show)
        sortAndSave()
        guard await !load([show]).isEmpty else { return nil }
        return "\"\(show.title)\" is in your list, but its episodes couldn't be loaded yet. Muzik will try again."
    }

    /// Follows every podcast in a file. Returns what happened, in words.
    func importList(_ url: URL) async -> String {
        guard importStatus == nil else { return "An import is already running." }
        importStatus = "Reading the file…"
        defer { importStatus = nil }
        let data = await Task.detached { () -> Data? in
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            return try? Data(contentsOf: url)
        }.value
        guard let data else { return "That file couldn't be read." }
        let entries = Array(PodcastListReader.entries(in: data).prefix(2000))
        guard !entries.isEmpty else { return "There are no podcasts in that file. It should be an OPML file, or a list of RSS addresses." }

        // Add them all straight away, so none is lost if one doesn't load or the app closes.
        // The ones without episodes yet are tried again at every refresh.
        let new = entries.filter { podcast($0.address) == nil }
        let known = entries.count - new.count
        podcasts += new.map { entry in
            Podcast(id: entry.address, title: entry.title, author: "", about: "", artworkURL: nil, artwork: nil,
                    followedAt: Date(), episodes: [])
        }
        sortAndSave()

        let waiting = podcasts.filter { show in show.episodes.isEmpty && entries.contains { $0.address == show.id } }
        importStatus = "Loading \(waiting.count) podcasts…"
        let failed = await load(waiting) { done in
            self.importStatus = "Loaded \(done) of \(waiting.count) podcasts…"
        }
        var parts = ["The file has \(entries.count) podcasts.", "Added \(new.count)."]
        if known > 0 { parts.append("You already followed \(known).") }
        if !failed.isEmpty {
            parts.append("These are in your list, but their episodes couldn't be loaded yet: " + failed.joined(separator: ", ") + ".")
        }
        return parts.joined(separator: " ")
    }

    func unfollow(_ id: String) {
        podcasts.removeAll { $0.id == id }
        sortAndSave()
        strikes[id] = nil
        settings.set(strikes, forKey: Self.strikesKey)
        if setAside.contains(id) { setAside.remove(id) }
    }

    /// Follows the podcasts in a backup. Their episodes and covers load again.
    func restore(_ saved: [Podcast]) {
        let known = Set(podcasts.map(\.id))
        podcasts += saved.filter { !known.contains($0.id) && isWebAddress($0.id) }.map { show in
            var show = show
            show.artwork = nil
            return show
        }
        sortAndSave()
        Task { await refresh() }
    }

    // MARK: New episodes

    /// Called when Muzik comes to the screen. The time is counted from when the last update began,
    /// and remembered between starts, so trouble while updating can't repeat every time Muzik opens.
    func refreshIfNeeded() async {
        guard settings.object(forKey: Self.autoRefreshKey) as? Bool ?? true else { return }
        let last = settings.double(forKey: Self.refreshKey)
        guard Date().timeIntervalSince1970 - last > 30 * 60 else { return }
        await refresh(showErrors: false)
    }

    /// `showErrors` is true when the listener asked for it by pulling down. Then everything is tried.
    func refresh(showErrors: Bool = true) async {
        guard !isRefreshing, !podcasts.isEmpty else { return }
        isRefreshing = true
        settings.set(Date().timeIntervalSince1970, forKey: Self.refreshKey)
        let shows = showErrors ? podcasts : podcasts.filter { !setAside.contains($0.id) }
        let failed = await load(shows)
        isRefreshing = false
        if showErrors, !failed.isEmpty { errorMessage = "Couldn't update: " + failed.joined(separator: ", ") }
    }

    // MARK: Helpers

    /// Loads these podcasts again, one after the other. Returns the names of the ones that failed.
    private func load(_ shows: [Podcast], progress: ((Int) -> Void)? = nil) async -> [String] {
        var failed: [String] = []
        for (number, old) in shows.enumerated() {
            // It may have been unfollowed while the ones before it were loading.
            guard podcast(old.id) != nil else { continue }
            started(old.id)
            let new = await Self.fetch(old)
            finished(old.id)
            if let new {
                if let position = podcasts.firstIndex(where: { $0.id == old.id }) { podcasts[position] = new }
            } else {
                failed.append(old.title)
            }
            progress?(number + 1)
        }
        sortAndSave()
        return failed
    }

    /// The podcast as it is now, or nil if it couldn't be loaded.
    private nonisolated static func fetch(_ old: Podcast) async -> Podcast? {
        guard let url = URL(string: old.id), let feed = try? await readFeed(url, address: old.id) else { return nil }
        var new = feed
        new.followedAt = old.followedAt
        new.artwork = old.artwork
        if old.artwork == nil || new.artworkURL != old.artworkURL {
            new.artwork = await downloadArtwork(new.artworkURL) ?? old.artwork
        }
        return new
    }

    // MARK: Trouble
    // A note is kept while each podcast loads with Muzik on the screen. If Muzik closes before
    // the note is removed, it's still there at the next start. After two such times the podcast
    // is set aside, so one bad feed can't stop the app again and again.

    private func started(_ id: String) {
        loading.insert(id)
        guard !isHidden else { return }
        strikes[id, default: 0] += 1
        settings.set(strikes, forKey: Self.strikesKey)
    }

    private func finished(_ id: String) {
        loading.remove(id)
        strikes[id] = nil
        settings.set(strikes, forKey: Self.strikesKey)
        if setAside.contains(id) { setAside.remove(id) }
    }

    /// Call when Muzik leaves the screen. iOS may close it at any time after that, and that isn't trouble.
    func appHidden() {
        guard !isHidden else { return }
        isHidden = true
        for id in loading {
            let count = (strikes[id] ?? 1) - 1
            strikes[id] = count > 0 ? count : nil
        }
        if !loading.isEmpty { settings.set(strikes, forKey: Self.strikesKey) }
    }

    /// Call when Muzik is back on the screen.
    func appShown() {
        guard isHidden else { return }
        isHidden = false
        for id in loading { strikes[id, default: 0] += 1 }
        if !loading.isEmpty { settings.set(strikes, forKey: Self.strikesKey) }
    }

    private func sortAndSave() {
        podcasts.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let copy = podcasts
        // One at a time and in order, so an older list never replaces a newer one.
        saving.async {
            if let data = try? JSONEncoder().encode(copy) { try? data.write(to: Folders.podcasts, options: .atomic) }
        }
    }

    private nonisolated static func readFeed(_ url: URL, address: String) async throws -> Podcast? {
        try await FeedLoader.load(url, address: address)
    }

    private nonisolated static func downloadArtwork(_ address: String?) async -> String? {
        guard let address, isWebAddress(address), let url = URL(string: address), let data = try? await download(url) else { return nil }
        return await Task.detached { LibraryScanner.saveArtwork(data) }.value
    }

    private nonisolated static func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Muzik/1.5 (iPhone podcast player)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw URLError(.badServerResponse) }
        return data
    }
}
