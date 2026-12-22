import Foundation

/// Everything in the app's folder, sorted into albums and books.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var songs: [Track] = []
    @Published private(set) var albums: [MediaGroup] = []
    @Published private(set) var books: [MediaGroup] = []
    @Published private(set) var status: String?
    @Published var errorMessage: String?

    private var isScanning = false
    private var scanAgain = false

    init() {
        Folders.createAll()
        if let data = try? Data(contentsOf: Folders.index),
           let saved = try? JSONDecoder().decode([Track].self, from: data) {
            tracks = saved
            rebuild()
        }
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
    }

    private func scanOnce() async {
        let known = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let files = await Task.detached { LibraryScanner.listFiles() }.value
        var found: [Track] = []
        var newCount = 0

        for (number, file) in files.enumerated() {
            if let old = known[file.id], old.size == file.size, old.modified == file.modified {
                found.append(old)
                continue
            }
            status = "Reading file \(number + 1) of \(files.count)…"
            let track = await Task.detached { await LibraryScanner.read(file) }.value
            found.append(track)
            newCount += 1
        }

        guard newCount > 0 || found.count != tracks.count else { return }
        tracks = found
        rebuild()
        if let data = try? JSONEncoder().encode(found) {
            try? data.write(to: Folders.index, options: .atomic)
        }
    }

    // MARK: Grouping

    private func rebuild() {
        songs = tracks.filter { !$0.isBook }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        albums = Self.group(tracks.filter { !$0.isBook }, isBook: false)
        books = Self.group(tracks.filter { $0.isBook }, isBook: true)
    }

    private static func group(_ tracks: [Track], isBook: Bool) -> [MediaGroup] {
        let topFolders = ["", Folders.music, Folders.books]
        let groups = Dictionary(grouping: tracks) { track -> String in
            let isLoose = topFolders.contains(track.folder)
            if isBook {
                // One folder is one book. A loose file is grouped by its album tag.
                if !isLoose { return "folder:" + track.folder }
                return track.album.isEmpty ? "file:" + track.id : "album:" + track.album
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
            do { try FileManager.default.removeItem(at: track.url) } catch { failed += 1 }
        }
        if failed > 0 { errorMessage = "Couldn't delete \(failed) file(s)." }
        await scan()
    }

    /// Moves an album to Audiobooks, or a book to Music.
    func move(_ collection: MediaGroup, toBooks: Bool) async {
        let safeTitle = collection.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let parent = Folders.documents.appendingPathComponent(toBooks ? Folders.books : Folders.music)
        let folder = freeName(for: safeTitle.isEmpty ? "Untitled" : safeTitle, in: parent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for track in collection.tracks {
                try FileManager.default.moveItem(at: track.url,
                                                 to: freeName(for: track.url.lastPathComponent, in: folder))
            }
        } catch {
            errorMessage = "Couldn't move everything: " + error.localizedDescription
        }
        await scan()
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
