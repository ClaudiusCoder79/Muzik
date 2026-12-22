import Foundation

/// Everything in the app's folder, sorted into albums and books.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var songs: [Track] = []
    @Published private(set) var albums: [MediaGroup] = []
    @Published private(set) var books: [MediaGroup] = []
    @Published private(set) var status: String?
    @Published private(set) var artworkStatus: String?
    @Published var errorMessage: String?

    /// Tracks as the files describe them, before any changes made in Muzik.
    private var files: [Track] = []
    private var edits: [String: TrackEdit] = [:]
    private(set) var byID: [String: Track] = [:]
    private var artworkTask: Task<Void, Never>?
    private var isScanning = false
    private var scanAgain = false

    init() {
        Folders.createAll()
        if let data = try? Data(contentsOf: Folders.index),
           let saved = try? JSONDecoder().decode([Track].self, from: data) {
            files = saved
        }
        if let data = try? Data(contentsOf: Folders.edits),
           let saved = try? JSONDecoder().decode([String: TrackEdit].self, from: data) {
            edits = saved
        }
        rebuild()
    }

    func scan() async {
        guard !isScanning else {
            scanAgain = true
            return
        }
        isScanning = true
        repeat {
            scanAgain = false
            await scanOnce()
        } while scanAgain
        status = nil
        isScanning = false
        findMissingArtwork()
    }

    private func scanOnce() async {
        let known = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let onDisk = await Task.detached { LibraryScanner.listFiles() }.value
        var found: [Track] = []
        var newCount = 0

        for (number, file) in onDisk.enumerated() {
            if let old = known[file.id], old.size == file.size, old.modified == file.modified {
                found.append(old)
                continue
            }
            status = "Reading file \(number + 1) of \(onDisk.count)…"
            let track = await Task.detached { await LibraryScanner.read(file) }.value
            found.append(track)
            newCount += 1
        }

        guard newCount > 0 || found.count != files.count else { return }
        files = found
        rebuild()
        if let data = try? JSONEncoder().encode(found) {
            try? data.write(to: Folders.index, options: .atomic)
        }
    }

    // MARK: Grouping

    private func rebuild() {
        tracks = files.map { edits[$0.id]?.applied(to: $0) ?? $0 }
        byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Books keep the same identity when renamed, so your place isn't lost.
        let fileAlbums = Dictionary(files.map { ($0.id, $0.album) }, uniquingKeysWith: { first, _ in first })
        songs = tracks.filter { !$0.isBook }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        albums = Self.group(tracks.filter { !$0.isBook }, isBook: false, fileAlbums: fileAlbums)
        books = Self.group(tracks.filter { $0.isBook }, isBook: true, fileAlbums: fileAlbums)
    }

    private static func group(_ tracks: [Track], isBook: Bool, fileAlbums: [String: String]) -> [MediaGroup] {
        let topFolders = ["", Folders.music, Folders.books]
        let groups = Dictionary(grouping: tracks) { track -> String in
            let isLoose = topFolders.contains(track.folder)
            if isBook {
                // One folder is one book. A loose file is grouped by its album tag.
                if !isLoose { return "folder:" + track.folder }
                let album = fileAlbums[track.id] ?? ""
                return album.isEmpty ? "file:" + track.id : "album:" + album
            }
            if track.album.isEmpty { return "folder:" + track.folder }
            return "album:" + track.album + "|" + (track.albumArtist.isEmpty ? track.folder : track.albumArtist)
        }

        return groups.compactMap { key, members -> MediaGroup? in
            guard let first = members.first else { return nil }
            let folderName = topFolders.contains(first.folder) ? "" : (first.folder as NSString).lastPathComponent
            var title = first.album
            if title.isEmpty { title = folderName }
            if title.isEmpty { title = isBook ? first.title : "Other songs" }

            let artists = Set(members.map(\.artist).filter { !$0.isEmpty })
            var artist = first.albumArtist
            if artist.isEmpty { artist = artists.count > 1 ? "Various artists" : (artists.first ?? "") }

            return MediaGroup(id: key, title: title, artist: artist,
                              artwork: members.compactMap(\.artwork).first,
                              isBook: isBook, tracks: inOrder(members))
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Uses track numbers when they make sense, otherwise the file names.
    private static func inOrder(_ tracks: [Track]) -> [Track] {
        let numbers = Set(tracks.map { $0.discNumber * 10_000 + $0.trackNumber })
        let numbersAreGood = numbers.count == tracks.count && tracks.allSatisfy { $0.trackNumber > 0 }
        return tracks.sorted {
            if numbersAreGood {
                return ($0.discNumber, $0.trackNumber) < ($1.discNumber, $1.trackNumber)
            }
            return $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }
    }

    func group(containing id: String?) -> MediaGroup? {
        guard let id else { return nil }
        return (albums + books).first { group in group.tracks.contains { $0.id == id } }
    }

    // MARK: Editing

    /// The track as its file describes it.
    func original(_ id: String) -> Track? { files.first { $0.id == id } }

    func edit(_ ids: [String], _ change: (inout TrackEdit) -> Void) {
        for id in ids {
            var edit = edits[id] ?? TrackEdit()
            change(&edit)
            edits[id] = edit == TrackEdit() ? nil : edit
        }
        saveEdits()
        rebuild()
    }

    func setArtwork(_ data: Data, for ids: [String]) async -> Bool {
        guard let name = await Task.detached(operation: { LibraryScanner.saveArtwork(data) }).value else { return false }
        edit(ids) { $0.artwork = name }
        return true
    }

    private func saveEdits() {
        if let data = try? JSONEncoder().encode(edits) {
            try? data.write(to: Folders.edits, options: .atomic)
        }
    }

    // MARK: Artwork from the internet

    nonisolated static let autoArtworkKey = "autoArtwork"

    private var wantsArtwork: Bool {
        UserDefaults.standard.object(forKey: Self.autoArtworkKey) as? Bool ?? true
    }

    /// Looks up covers for anything without one. `again` also retries earlier misses.
    func findMissingArtwork(again: Bool = false) {
        if again { UserDefaults.standard.removeObject(forKey: "artworkTried") }
        guard artworkTask == nil, again || wantsArtwork else { return }
        artworkTask = Task { [weak self] in
            await self?.runArtworkSearch(always: again)
            self?.artworkStatus = nil
            self?.artworkTask = nil
        }
    }

    private struct ArtworkJob {
        let key: String
        let kind: ArtworkKind
        let title: String
        let artist: String
        let ids: [String]
    }

    private func missingArtwork() -> [ArtworkJob] {
        var jobs: [ArtworkJob] = []
        for group in albums + books where group.artwork == nil {
            let ids = group.tracks.map(\.id)
            if group.isBook || !(group.tracks.first?.album ?? "").isEmpty {
                guard !group.artist.isEmpty, group.artist != "Various artists" else { continue }
                jobs.append(ArtworkJob(key: group.id, kind: group.isBook ? .book : .album,
                                       title: group.title, artist: group.artist, ids: ids))
            } else {
                // Songs without an album are looked up one by one.
                for track in group.tracks where !track.artist.isEmpty {
                    jobs.append(ArtworkJob(key: track.id, kind: .song,
                                           title: track.title, artist: track.artist, ids: [track.id]))
                }
            }
        }
        return jobs
    }

    private func runArtworkSearch(always: Bool) async {
        let settings = UserDefaults.standard
        var tried = settings.dictionary(forKey: "artworkTried") as? [String: Double] ?? [:]
        let monthAgo = Date().timeIntervalSince1970 - 30 * 24 * 3600
        let jobs = missingArtwork().filter { (tried[$0.key + "|" + $0.title + "|" + $0.artist] ?? 0) < monthAgo }

        for (number, job) in jobs.enumerated() {
            guard always || wantsArtwork else { return }
            artworkStatus = "Looking for artwork \(number + 1) of \(jobs.count)…"
            do {
                if let data = try await ArtworkSearch.best(job.kind, title: job.title, artist: job.artist) {
                    _ = await setArtwork(data, for: job.ids)
                }
                tried[job.key + "|" + job.title + "|" + job.artist] = Date().timeIntervalSince1970
                settings.set(tried, forKey: "artworkTried")
            } catch {
                return // Offline or the service is busy. Try again next time.
            }
        }
    }

    // MARK: Changing files

    func importItems(_ urls: [URL], asBooks: Bool) async {
        status = "Copying files…"
        let folder = Folders.documents.appendingPathComponent(asBooks ? Folders.books : Folders.music)
        let failed = await Task.detached { () -> [String] in
            var failed: [String] = []
            for url in urls {
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                do {
                    try FileManager.default.copyItem(at: url, to: freeName(for: url.lastPathComponent, in: folder))
                } catch {
                    failed.append(url.lastPathComponent)
                }
            }
            return failed
        }.value
        status = nil
        if !failed.isEmpty { errorMessage = "Couldn't copy: " + failed.joined(separator: ", ") }
        await scan()
    }

    func delete(_ items: [Track]) async {
        var failed = 0
        for track in items {
            do {
                try FileManager.default.removeItem(at: track.url)
                edits[track.id] = nil
            } catch {
                failed += 1
            }
        }
        saveEdits()
        if failed > 0 { errorMessage = "Couldn't delete \(failed) file(s)." }
        await scan()
    }

    /// Moves an album to Audiobooks, or a book to Music. Returns each file's old and new path.
    func move(_ collection: MediaGroup, toBooks: Bool) async -> [String: String] {
        let safeTitle = collection.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let parent = Folders.documents.appendingPathComponent(toBooks ? Folders.books : Folders.music)
        let folder = freeName(for: safeTitle.isEmpty ? "Untitled" : safeTitle, in: parent)
        var moved: [String: String] = [:]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for track in collection.tracks {
                let target = freeName(for: track.url.lastPathComponent, in: folder)
                try FileManager.default.moveItem(at: track.url, to: target)
                let newID = [parent.lastPathComponent, folder.lastPathComponent, target.lastPathComponent]
                    .joined(separator: "/")
                moved[track.id] = newID
                edits[newID] = edits.removeValue(forKey: track.id)
            }
        } catch {
            errorMessage = "Couldn't move everything: " + error.localizedDescription
        }
        saveEdits()
        await scan()
        return moved
    }
}

/// "Song.mp3", or "Song 2.mp3" if that name is taken.
private func freeName(for name: String, in folder: URL) -> URL {
    var target = folder.appendingPathComponent(name)
    let base = (name as NSString).deletingPathExtension
    let ext = (name as NSString).pathExtension
    var number = 2
    while FileManager.default.fileExists(atPath: target.path) {
        target = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
        number += 1
    }
    return target
}
