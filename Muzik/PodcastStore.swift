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
        let addresses = Array(PodcastListReader.addresses(in: data).prefix(500))
        guard !addresses.isEmpty else { return "There are no podcasts in that file. It should be an OPML file, or a list of RSS addresses." }

        var added = 0
        var known = 0
        var failed: [String] = []
        for (number, address) in addresses.enumerated() {
            importStatus = "Adding podcast \(number + 1) of \(addresses.count)…"
            if podcast(address) != nil {
                known += 1
            } else if await follow(address) == nil {
                added += 1
            } else {
                failed.append(URL(string: address)?.host() ?? address)
            }
        }
        var parts = [added == 1 ? "Added 1 podcast." : "Added \(added) podcasts."]
        if known > 0 { parts.append("You already followed \(known).") }
        if !failed.isEmpty { parts.append("Couldn't add \(failed.count): " + failed.joined(separator: ", ")) }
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
        var failed: [String] = []
        for old in podcasts {
            guard let url = URL(string: old.id) else { continue }
            guard let feed = try? await Self.readFeed(url, address: old.id) else {
                failed.append(old.title)
                continue
            }
            var new = feed
            new.followedAt = old.followedAt
            new.artwork = old.artwork
            if old.artwork == nil || new.artworkURL != old.artworkURL {
                new.artwork = await Self.downloadArtwork(new.artworkURL) ?? old.artwork
            }
            // It may have been unfollowed while this was loading.
            if let position = podcasts.firstIndex(where: { $0.id == old.id }) { podcasts[position] = new }
        }
        sortAndSave()
        lastRefresh = Date()
        isRefreshing = false
        if showErrors, !failed.isEmpty { errorMessage = "Couldn't update: " + failed.joined(separator: ", ") }
    }

    // MARK: Helpers

    private func sortAndSave() {
        podcasts.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let copy = podcasts
        Task.detached {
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
