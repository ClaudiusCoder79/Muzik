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

    private var lastRefresh = Date.distantPast
    private let saving = DispatchQueue(label: "muzik.podcasts", qos: .utility)

    init() {
        Folders.createAll()
        if let data = try? Data(contentsOf: Folders.podcasts),
           let saved = try? JSONDecoder().decode([Podcast].self, from: data) {
            podcasts = saved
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

    func refreshIfNeeded() async {
        guard Date().timeIntervalSince(lastRefresh) > 30 * 60 else { return }
        await refresh(showErrors: false)
    }

    func refresh(showErrors: Bool = true) async {
        guard !isRefreshing, !podcasts.isEmpty else { return }
        isRefreshing = true
        let failed = await load(podcasts)
        lastRefresh = Date()
        isRefreshing = false
        if showErrors, !failed.isEmpty { errorMessage = "Couldn't update: " + failed.joined(separator: ", ") }
    }

    // MARK: Helpers

    /// Loads these podcasts again, a few at a time. Returns the names of the ones that failed.
    private func load(_ shows: [Podcast], progress: ((Int) -> Void)? = nil) async -> [String] {
        var failed: [String] = []
        await withTaskGroup(of: (Podcast, Podcast?).self) { group in
            var next = 0
            while next < min(5, shows.count) {
                let show = shows[next]
                group.addTask { (show, await Self.fetch(show)) }
                next += 1
            }
            var done = 0
            while let (old, new) = await group.next() {
                if let new {
                    // It may have been unfollowed while this was loading.
                    if let position = podcasts.firstIndex(where: { $0.id == old.id }) { podcasts[position] = new }
                } else {
                    failed.append(old.title)
                }
                done += 1
                progress?(done)
                if next < shows.count {
                    let show = shows[next]
                    group.addTask { (show, await Self.fetch(show)) }
                    next += 1
                }
            }
        }
        sortAndSave()
        return failed
    }

    /// The podcast as it is now. Tries twice, then gives nil.
    private nonisolated static func fetch(_ old: Podcast) async -> Podcast? {
        guard let url = URL(string: old.id) else { return nil }
        for _ in 0..<2 {
            guard let feed = try? await readFeed(url, address: old.id) else { continue }
            var new = feed
            new.followedAt = old.followedAt
            new.artwork = old.artwork
            if old.artwork == nil || new.artworkURL != old.artworkURL {
                new.artwork = await downloadArtwork(new.artworkURL) ?? old.artwork
            }
            return new
        }
        return nil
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
        let data = try await download(url)
        return await Task.detached { FeedReader.read(data, address: address) }.value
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
