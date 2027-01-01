import Foundation
import UIKit

/// Everything in the app's folder, sorted into albums and books.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    /// Songs that aren't in an album: no album tag, and not inside an album's folder.
    @Published private(set) var songs: [Track] = []
    /// Every song, for choosing what goes in a playlist.
    @Published private(set) var allSongs: [Track] = []
    @Published private(set) var artists: [ArtistGroup] = []
    private var artistWork: Task<Void, Never>?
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
    /// Imports waiting their turn. Only one runs at a time.
    private var waitingImports: [ImportRequest] = []
    private var isImporting = false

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
        // Version 2.3 also reads the genre, so everything is read again once.
        let isUpToDate = UserDefaults.standard.integer(forKey: "scanVersion") >= 3

        for (number, file) in onDisk.enumerated() {
            if isUpToDate, let old = known[file.id], old.size == file.size, old.modified == file.modified {
                found.append(old)
                continue
            }
            status = "Reading file \(number + 1) of \(onDisk.count)…"
            var track = await Task.detached { await LibraryScanner.read(file) }.value
            if let old = known[file.id] {
                track.added = old.added ?? file.created
            } else {
                track.added = Date().timeIntervalSince1970
            }
            found.append(track)
            newCount += 1
        }

        let read = found
        let covers = await Task.detached { LibraryScanner.addFolderCovers(read) }.value
        found = covers.tracks
        if !covers.changed.isEmpty {
            // Your own cover wins over one that was downloaded earlier.
            for id in covers.changed { edits[id]?.artwork = nil }
            saveEdits()
        }

        guard newCount > 0 || !covers.changed.isEmpty || found.count != files.count else { return }
        files = found
        rebuild()
        if let data = try? JSONEncoder().encode(found) {
            try? data.write(to: Folders.index, options: .atomic)
            UserDefaults.standard.set(3, forKey: "scanVersion")
        }
    }

    // MARK: Grouping

    private func rebuild() {
        tracks = files.map { edits[$0.id]?.applied(to: $0) ?? $0 }
        byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Books keep the same identity when renamed, so your place isn't lost.
        let fileAlbums = Dictionary(files.map { ($0.id, $0.album) }, uniquingKeysWith: { first, _ in first })
        let music = tracks.filter { !$0.isBook }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        func isLoose(_ track: Track) -> Bool {
            // Songs added "as single songs" stay single, whatever their tags say.
            if track.folder == Folders.singles { return true }
            return track.album.isEmpty && ["", Folders.music].contains(track.folder)
        }
        allSongs = music
        songs = music.filter(isLoose)
        albums = Self.group(music.filter { !isLoose($0) }, isBook: false, fileAlbums: fileAlbums)
        books = Self.group(tracks.filter { $0.isBook }, isBook: true, fileAlbums: fileAlbums)
        // Takes a moment with thousands of songs, so not while the screen waits.
        let albums = albums
        artistWork?.cancel()
        artistWork = Task {
            let found = await Task.detached(priority: .userInitiated) { ArtistSorter.group(music, albums: albums) }.value
            if !Task.isCancelled { artists = found }
        }
    }

    private static func group(_ tracks: [Track], isBook: Bool, fileAlbums: [String: String]) -> [MediaGroup] {
        let topFolders = ["", Folders.music, Folders.books]
        let musicKeys = isBook ? [:] : albumKeys(tracks)
        let groups = Dictionary(grouping: tracks) { track -> String in
            let isLoose = topFolders.contains(track.folder)
            if isBook {
                // One folder is one book. A loose file is grouped by its album tag.
                if !isLoose { return "folder:" + track.folder }
                let album = fileAlbums[track.id] ?? ""
                return album.isEmpty ? "file:" + track.id : "album:" + album
            }
            if track.album.isEmpty { return "folder:" + track.folder }
            return musicKeys[track.id] ?? "album:" + track.album
        }

        return groups.compactMap { key, members -> MediaGroup? in
            guard let first = members.first else { return nil }
            let folderName = topFolders.contains(first.folder) ? "" : (first.folder as NSString).lastPathComponent
            var title = first.album
            if title.isEmpty { title = folderName }
            if title.isEmpty { title = isBook ? first.title : "Other songs" }

            let artists = Set(members.map(\.artist).filter { !$0.isEmpty })
            var artist = members.first { !$0.albumArtist.isEmpty }?.albumArtist ?? ""
            if artist.isEmpty { artist = artists.count > 1 ? "Various artists" : (artists.first ?? "") }

            return MediaGroup(id: key, title: title, artist: artist,
                              artwork: members.compactMap(\.artwork).first,
                              isBook: isBook, tracks: inOrder(members))
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Decides which album each song belongs to.
    /// Songs in one folder with the same album name always stay together, even if
    /// only some of them have the "album artist" tag filled in.
    private static func albumKeys(_ tracks: [Track]) -> [String: String] {
        let looseFolders = ["", Folders.music]
        let tagged = tracks.filter { !$0.album.isEmpty }
        let sameAlbum = Dictionary(grouping: tagged) { $0.folder + "|" + $0.album.lowercased() }
        var keys: [String: String] = [:]

        for members in sameAlbum.values {
            guard let first = members.first else { continue }
            let start = "album:" + first.album.lowercased() + "|"
            let albumArtists = Set(members.map { $0.albumArtist.lowercased() }.filter { !$0.isEmpty })
            let artists = Set(members.map { $0.artist.lowercased() }.filter { !$0.isEmpty })

            if looseFolders.contains(first.folder), !albumArtists.isEmpty {
                // Loose files: two artists can both have a "Greatest Hits" here.
                for track in members {
                    let albumArtist = track.albumArtist.lowercased()
                    let artist = track.artist.lowercased()
                    if !albumArtist.isEmpty {
                        keys[track.id] = start + albumArtist
                    } else if albumArtists.contains(artist) {
                        keys[track.id] = start + artist
                    } else {
                        keys[track.id] = start + "folder:" + track.folder
                    }
                }
                continue
            }

            // The same album in two folders (CD 1 and CD 2) is joined by its artist.
            var owner = "folder:" + first.folder
            if let name = albumArtists.sorted().first {
                owner = name
            } else if artists.count == 1, let name = artists.first {
                owner = name
            }
            for track in members { keys[track.id] = start + owner }
        }
        return keys
    }

    /// Uses track numbers when they make sense, otherwise the file names.
    private static func inOrder(_ tracks: [Track]) -> [Track] {
        // No disc number means disc 1.
        func disc(_ track: Track) -> Int { max(1, track.discNumber) }
        let numbers = Set(tracks.map { disc($0) * 10_000 + $0.trackNumber })
        let numbersAreGood = numbers.count == tracks.count && tracks.allSatisfy { $0.trackNumber > 0 }
        return tracks.sorted {
            if numbersAreGood {
                return (disc($0), $0.trackNumber) < (disc($1), $1.trackNumber)
            }
            return $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }
    }

    var hasNoMusic: Bool { albums.isEmpty && songs.isEmpty }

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

    // MARK: Backup

    var allEdits: [String: TrackEdit] { edits }

    func restore(edits saved: [String: TrackEdit], artwork: [String: Data]) {
        for (name, data) in artwork {
            // Only plain picture names, so a damaged backup can't write anywhere else.
            guard name.range(of: "^[0-9a-f]+\\.jpg$", options: .regularExpression) != nil else { continue }
            try? data.write(to: Folders.artwork.appendingPathComponent(name), options: .atomic)
        }
        for (id, savedEdit) in saved {
            var edit = savedEdit
            if let name = edit.artwork, name.range(of: "^[0-9a-f]+\\.jpg$", options: .regularExpression) == nil {
                edit.artwork = nil
            }
            edits[id] = edit
        }
        saveEdits()
        rebuild()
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
        if again {
            UserDefaults.standard.removeObject(forKey: "artworkTried")
            UserDefaults.standard.removeObject(forKey: "artworkFailed")
        }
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
        var names: [String] = []

        var memo: String { ([key, title, artist] + names).joined(separator: "|") }
    }

    private func missingArtwork() -> [ArtworkJob] {
        var jobs: [ArtworkJob] = []
        for group in albums + books where group.artwork == nil {
            let ids = group.tracks.map(\.id)
            if group.isBook {
                jobs.append(ArtworkJob(key: group.id, kind: .book, title: group.title,
                                       artist: group.artist == "Various artists" ? "" : group.artist,
                                       ids: ids, names: bookNames(group)))
            } else if !(group.tracks.first?.album ?? "").isEmpty {
                guard !group.artist.isEmpty, group.artist != "Various artists" else { continue }
                jobs.append(ArtworkJob(key: group.id, kind: .album,
                                       title: group.title, artist: group.artist, ids: ids))
            } else {
                // Songs without an album are looked up one by one.
                for track in group.tracks where !track.artist.isEmpty {
                    jobs.append(ArtworkJob(key: track.id, kind: .song,
                                           title: track.title, artist: track.artist, ids: [track.id]))
                }
            }
        }
        for track in songs where track.artwork == nil && !track.artist.isEmpty {
            jobs.append(ArtworkJob(key: track.id, kind: .song, title: track.title, artist: track.artist, ids: [track.id]))
        }
        return jobs
    }

    /// Folder and file names that may hold the book's title and author.
    private func bookNames(_ group: MediaGroup) -> [String] {
        guard let first = group.tracks.first else { return [] }
        let fileName = ((first.id as NSString).lastPathComponent as NSString).deletingPathExtension
        var folders = first.folder.split(separator: "/").map(String.init)
        if let top = folders.first, [Folders.books, Folders.music].contains(top) { folders.removeFirst() }
        guard let folder = folders.last else { return [fileName] }
        var names = [folder]
        if folders.count > 1 { names.append(folders[folders.count - 2] + " - " + folder) }
        return names + [fileName]
    }

    private func runArtworkSearch(always: Bool) async {
        let settings = UserDefaults.standard
        var tried = settings.dictionary(forKey: "artworkTried") as? [String: Double] ?? [:]
        var failed = settings.dictionary(forKey: "artworkFailed") as? [String: Int] ?? [:]
        let day = 24.0 * 3600
        let monthAgo = Date().timeIntervalSince1970 - 30 * day
        var failuresInARow = 0
        let jobs = missingArtwork().filter { (tried[$0.memo] ?? 0) < monthAgo }

        for (number, job) in jobs.enumerated() {
            guard always || wantsArtwork else { return }
            artworkStatus = "Looking for artwork \(number + 1) of \(jobs.count)…"
            do {
                let data: Data?
                if job.kind == .book {
                    data = try await ArtworkSearch.bestForBook(title: job.title, artist: job.artist, names: job.names)
                } else {
                    data = try await ArtworkSearch.best(job.kind, title: job.title, artist: job.artist)
                }
                if let data {
                    _ = await setArtwork(data, for: job.ids)
                }
                tried[job.memo] = Date().timeIntervalSince1970
                failed[job.memo] = nil
                failuresInARow = 0
            } catch {
                // No connection: nothing wrong with this one, so try again next time.
                if ArtworkSearch.isOffline(error) { return }
                // The service had trouble with it. Leave it for a day, then a week, then a month,
                // and go on with the others.
                let times = (failed[job.memo] ?? 0) + 1
                failed[job.memo] = times
                let wait = times == 1 ? day : (times == 2 ? 7 * day : 30 * day)
                tried[job.memo] = monthAgo + wait
                failuresInARow += 1
            }
            settings.set(tried, forKey: "artworkTried")
            settings.set(failed, forKey: "artworkFailed")
            // The whole service seems to be down.
            if failuresInARow >= 5 { return }
        }
    }

    // MARK: Changing files

    /// Brings picked or shared files, or whole folders, into Muzik. Files go in one at a time: one
    /// that is still in iCloud Drive has to be downloaded first, and asking for a whole album at
    /// once loses most of it and works iCloud very hard. A second import waits for the first.
    func importItems(_ urls: [URL], asBooks: Bool, asSingles: Bool = false) async {
        waitingImports.append(ImportRequest(urls: urls, asBooks: asBooks, asSingles: asSingles))
        guard !isImporting else { return }
        isImporting = true
        // A big album from iCloud can take a while, so don't let the screen lock halfway.
        UIApplication.shared.isIdleTimerDisabled = true
        var failed: [String] = []
        var total = 0
        while !waitingImports.isEmpty {
            let request = waitingImports.removeFirst()
            status = "Getting ready…"
            // Single songs are kept in a folder of their own, so they stay out of the albums.
            let flat = request.asSingles && !request.asBooks
            let place = flat ? Folders.singles : (request.asBooks ? Folders.books : Folders.music)
            let folder = Folders.documents.appendingPathComponent(place)
            let picked = request.urls
            let jobs = await Task.detached { () -> [ImportJob] in
                picked.flatMap { importJobs(for: $0, into: folder, flat: flat) }
            }.value
            total += jobs.count
            for (number, job) in jobs.enumerated() {
                status = "Copying \(number + 1) of \(jobs.count)…"
                let worked = await Task.detached { copyIn(job) }.value
                if !worked { failed.append(job.source.lastPathComponent) }
            }
            status = nil
            await scan()
        }
        UIApplication.shared.isIdleTimerDisabled = false
        isImporting = false
        if total == 0 { errorMessage = "Muzik found no songs to add there." }
        if !failed.isEmpty {
            let names = failed.prefix(5).joined(separator: ", ")
            let more = failed.count > 5 ? " and \(failed.count - 5) more" : ""
            errorMessage = "Couldn't copy \(failed.count) of \(total) files: " + names + more
                + ". If they're in iCloud Drive, check the internet connection and add them again. "
                + "Files that are already in Muzik are skipped."
        }
    }

    func delete(_ items: [Track]) async {
        var failed = 0
        for track in items {
            // Only ever delete a file of the user's own, inside Muzik's folder.
            let home = Folders.documents.standardizedFileURL.path + "/"
            guard track.streamURL == nil, track.url.standardizedFileURL.path.hasPrefix(home) else {
                failed += 1
                continue
            }
            do {
                try FileManager.default.removeItem(at: track.url)
                edits[track.id] = nil
            } catch {
                failed += 1
            }
        }
        saveEdits()
        let folders = Set(items.map(\.folder))
        await Task.detached { folders.forEach(removeLeftovers) }.value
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

/// Removes an album's folder once only covers and small notes are left in it.
/// Anything else, such as a PDF booklet, keeps the folder.
private func removeLeftovers(_ folder: String) {
    guard !["", Folders.music, Folders.books].contains(folder) else { return }
    let url = Folders.documents.appendingPathComponent(folder)
    guard let walker = FileManager.default.enumerator(atPath: url.path) else { return }
    let extras: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "cue", "log", "nfo", "m3u", "m3u8", "txt",
                               "sfv", "url", "ini", "db"]
    while let path = walker.nextObject() as? String {
        if walker.fileAttributes?[.type] as? FileAttributeType == .typeDirectory { continue }
        let name = (path as NSString).lastPathComponent
        guard name.hasPrefix(".") || extras.contains((name as NSString).pathExtension.lowercased()) else { return }
    }
    guard (try? FileManager.default.removeItem(at: url)) != nil else { return }
    removeLeftovers((folder as NSString).deletingLastPathComponent)
}

/// One lot of files or folders that was picked or shared, and where it should go.
private struct ImportRequest {
    let urls: [URL]
    let asBooks: Bool
    let asSingles: Bool
}

/// iOS puts a copy in "Inbox" when another app sends Muzik a file that can't be read where it is.
func isInInbox(_ url: URL) -> Bool {
    let inbox = Folders.documents.appendingPathComponent("Inbox").resolvingSymlinksInPath().path
    return url.resolvingSymlinksInPath().path.hasPrefix(inbox + "/")
}

/// One file to bring into Muzik.
private struct ImportJob: Sendable {
    /// What was picked. Access to it has to be opened before anything inside can be read.
    let root: URL
    let source: URL
    /// The folder in Muzik that the file goes into.
    let folder: URL
}

/// The files to copy for one picked item. A picked folder gives every file inside it.
/// "Flat" puts just the songs straight into the folder, without the folders they came in.
private func importJobs(for root: URL, into folder: URL, flat: Bool) -> [ImportJob] {
    let hasAccess = root.startAccessingSecurityScopedResource()
    defer { if hasAccess { root.stopAccessingSecurityScopedResource() } }
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isFolder), isFolder.boolValue else {
        return [ImportJob(root: root, source: root, folder: folder)]
    }
    let top = flat ? folder : folder.appendingPathComponent(root.lastPathComponent)
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
        return []
    }
    var jobs: [ImportJob] = []
    for case let item as URL in walker {
        if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
        var name = item.lastPathComponent
        // A file that is still in iCloud can be listed as ".Song.mp3.icloud".
        if name.hasPrefix("."), name.hasSuffix(".icloud") { name = String(name.dropFirst().dropLast(7)) }
        guard !name.isEmpty, !name.hasPrefix(".") else { continue }
        if flat, !LibraryScanner.audioTypes.contains((name as NSString).pathExtension.lowercased()) { continue }
        let parent = item.deletingLastPathComponent()
        var target = top
        if !flat, parent.path.hasPrefix(root.path) {
            let inside = String(parent.path.dropFirst(root.path.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !inside.isEmpty { target = top.appendingPathComponent(inside) }
        }
        jobs.append(ImportJob(root: root, source: parent.appendingPathComponent(name), folder: target))
    }
    return jobs
}

/// Copies one file in. If it's in iCloud Drive (or another storage app) and not on the phone yet,
/// this waits while it is fetched. A file that's already there with the same size is left alone,
/// so adding the same album twice doesn't make doubles.
private func copyIn(_ job: ImportJob) -> Bool {
    let hasAccess = job.root.startAccessingSecurityScopedResource()
    defer { if hasAccess { job.root.stopAccessingSecurityScopedResource() } }
    var worked = false
    var problem: NSError?
    let coordinator = NSFileCoordinator()
    // If a file can't be fetched within ten minutes, give up on it so the rest aren't held up.
    let giveUp = DispatchWorkItem { coordinator.cancel() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 600, execute: giveUp)
    defer { giveUp.cancel() }
    coordinator.coordinate(readingItemAt: job.source, options: [], error: &problem) { readable in
        let files = FileManager.default
        let name = job.source.lastPathComponent
        let size = (try? readable.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        let existing = job.folder.appendingPathComponent(name)
        let oldSize = (try? files.attributesOfItem(atPath: existing.path))?[.size] as? NSNumber
        if let size, let oldSize, oldSize.intValue == size {
            worked = true
            return
        }
        do {
            try files.createDirectory(at: job.folder, withIntermediateDirectories: true)
            try files.copyItem(at: readable, to: freeName(for: name, in: job.folder))
            worked = true
        } catch {
            worked = false
        }
    }
    guard worked, problem == nil else { return false }
    // The copy iOS left in the Inbox has done its job.
    if isInInbox(job.source) { try? FileManager.default.removeItem(at: job.source) }
    return true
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
