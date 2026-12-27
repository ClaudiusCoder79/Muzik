import AVFoundation
import CryptoKit
import UIKit

struct FoundFile: Sendable {
    let id: String
    let size: Int
    let modified: Double
    let created: Double
}

/// Finds audio files and reads their tags. Runs in the background.
enum LibraryScanner {
    static let audioTypes: Set<String> = ["mp3", "flac", "m4a", "m4b", "aac", "wav", "aif", "aiff"]

    static func listFiles() -> [FoundFile] {
        Folders.createAll()
        guard let walker = FileManager.default.enumerator(atPath: Folders.documents.path) else { return [] }
        var files: [FoundFile] = []
        while let path = walker.nextObject() as? String {
            let parts = path.split(separator: "/")
            // Skip hidden files, including the Files app's own bin.
            guard !parts.contains(where: { $0.hasPrefix(".") }) else { continue }
            // Files another app has just sent wait in "Inbox" until you say where they go.
            guard parts.first != "Inbox" else { continue }
            guard audioTypes.contains((path as NSString).pathExtension.lowercased()) else { continue }
            guard let info = walker.fileAttributes,
                  info[.type] as? FileAttributeType == .typeRegular else { continue }
            let size = (info[.size] as? NSNumber)?.intValue ?? 0
            let modified = (info[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let created = (info[.creationDate] as? Date)?.timeIntervalSince1970 ?? modified
            guard size > 0 else { continue }
            files.append(FoundFile(id: path, size: size, modified: modified, created: created))
        }
        return files.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    static func read(_ file: FoundFile) async -> Track {
        let name = ((file.id as NSString).lastPathComponent as NSString).deletingPathExtension
        var track = Track(id: file.id, size: file.size, modified: file.modified,
                          title: name, artist: "", albumArtist: "", album: "",
                          trackNumber: 0, discNumber: 0, duration: 0, artwork: nil, isBook: false)
        var genre = ""
        var picture: Data?

        if track.url.pathExtension.lowercased() == "flac", let flac = FlacReader(url: track.url) {
            func tag(_ key: String) -> String { clean(flac.tags[key]) }
            if !tag("TITLE").isEmpty { track.title = tag("TITLE") }
            track.artist = tag("ARTIST")
            track.albumArtist = tag("ALBUMARTIST").isEmpty ? tag("ALBUM ARTIST") : tag("ALBUMARTIST")
            track.album = tag("ALBUM")
            track.trackNumber = leadingNumber(tag("TRACKNUMBER"))
            track.discNumber = leadingNumber(tag("DISCNUMBER"))
            track.duration = flac.duration
            genre = tag("GENRE")
            track.gain = decibels(tag("REPLAYGAIN_ALBUM_GAIN")) ?? decibels(tag("REPLAYGAIN_TRACK_GAIN"))
            picture = flac.picture
        } else {
            let asset = AVURLAsset(url: track.url)
            if let length = try? await asset.load(.duration), length.isNumeric {
                track.duration = length.seconds
            }
            let common = (try? await asset.load(.commonMetadata)) ?? []
            let all = (try? await asset.load(.metadata)) ?? []

            let title = await text(common, .commonIdentifierTitle)
            if !title.isEmpty { track.title = title }
            track.artist = await text(common, .commonIdentifierArtist)
            track.album = await text(common, .commonIdentifierAlbumName)
            track.albumArtist = await text(all, .id3MetadataBand)
            if track.albumArtist.isEmpty {
                track.albumArtist = await text(all, .iTunesMetadataAlbumArtist)
            }
            track.trackNumber = await number(all, .id3MetadataTrackNumber, .iTunesMetadataTrackNumber)
            track.discNumber = await number(all, .id3MetadataPartOfASet, .iTunesMetadataDiscNumber)
            genre = await text(all, .id3MetadataContentType)
            if genre.isEmpty { genre = await text(all, .iTunesMetadataUserGenre) }
            // iTunes can also store one of the old numbered genres, counting from 1.
            if genre.isEmpty,
               let item = AVMetadataItem.metadataItems(from: all, filteredByIdentifier: .iTunesMetadataPredefinedGenre).first,
               let data = try? await item.load(.dataValue), let last = data.last, last > 0 {
                genre = String(Int(last) - 1)
            }

            track.gain = await replayGain(all)

            if let item = AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierArtwork).first {
                picture = try? await item.load(.dataValue)
            }
        }

        genre = genreName(genre)
        track.genre = genre.isEmpty ? nil : genre
        track.isBook = isBook(path: file.id, genre: genre)
        if let picture { track.artwork = saveArtwork(picture) }
        if track.artwork == nil { track.artwork = folderArtwork(track.folder) }
        return track
    }

    // MARK: Helpers

    private static func isBook(path: String, genre: String) -> Bool {
        if path.hasPrefix(Folders.books + "/") { return true }
        if path.hasPrefix(Folders.music + "/") { return false }
        if path.lowercased().hasSuffix(".m4b") { return true }
        return genre.lowercased().replacingOccurrences(of: " ", with: "").contains("audiobook")
    }

    private static func clean(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    }

    /// "-7.35 dB" -> -7.35
    private static func decibels(_ value: String) -> Double? {
        let number = value.trimmingCharacters(in: .whitespaces).prefix { "+-.0123456789".contains($0) }
        guard let result = Double(number), abs(result) < 60 else { return nil }
        return result
    }

    /// The whole album's value if there is one, so songs keep their balance within the album.
    private static func replayGain(_ items: [AVMetadataItem]) async -> Double? {
        var album: Double?
        var song: Double?
        for item in items {
            guard let identifier = item.identifier?.rawValue.lowercased(),
                  identifier.contains("txxx") || identifier.contains("replaygain") else { continue }
            // MP3 files keep the tag's name beside it, M4A files have it in the identifier.
            var name = identifier
            if identifier.contains("txxx") {
                let extra = (try? await item.load(.extraAttributes)) ?? nil
                name = (extra?[.info] as? String ?? "").lowercased()
            }
            guard name.contains("replaygain"), name.contains("gain"), !name.contains("peak") else { continue }
            let text = (try? await item.load(.stringValue)) ?? nil
            guard let value = decibels(text ?? "") else { continue }
            if name.contains("album") { album = value } else if name.contains("track") { song = value }
        }
        return album ?? song
    }

    /// "3/12" -> 3
    private static func leadingNumber(_ value: String) -> Int {
        Int(value.prefix(while: { $0.isNumber })) ?? 0
    }

    private static func text(_ items: [AVMetadataItem], _ id: AVMetadataIdentifier) async -> String {
        guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first else { return "" }
        let value = try? await item.load(.stringValue)
        return clean(value)
    }

    private static func number(_ items: [AVMetadataItem], _ id3: AVMetadataIdentifier,
                               _ iTunes: AVMetadataIdentifier) async -> Int {
        let fromID3 = leadingNumber(await text(items, id3))
        if fromID3 > 0 { return fromID3 }
        guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: iTunes).first,
              let data = try? await item.load(.dataValue) else { return 0 }
        let bytes = [UInt8](data)
        return bytes.count >= 4 ? Int(bytes[2]) * 256 + Int(bytes[3]) : 0
    }

    private static func folderArtwork(_ folder: String) -> String? {
        let directory = Folders.documents.appendingPathComponent(folder)
        // A loose picture in a top-level folder isn't a cover for everything in it.
        guard !["", Folders.music, Folders.books].contains(folder) else { return nil }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for wanted in ["cover", "folder", "front"] {
            for file in files where ["jpg", "jpeg", "png"].contains((file as NSString).pathExtension.lowercased()) {
                guard (file as NSString).deletingPathExtension.lowercased() == wanted,
                      let data = try? Data(contentsOf: directory.appendingPathComponent(file)) else { continue }
                return saveArtwork(data)
            }
        }
        return nil
    }

    /// Finds covers that were put in a folder after its songs were first read.
    static func addFolderCovers(_ tracks: [Track]) -> (tracks: [Track], changed: [String]) {
        var tracks = tracks
        var changed: [String] = []
        var checked: [String: String?] = [:]
        for position in tracks.indices where tracks[position].artwork == nil {
            let folder = tracks[position].folder
            let cover: String?
            if let known = checked[folder] {
                cover = known
            } else {
                cover = folderArtwork(folder)
                checked[folder] = .some(cover)
            }
            if let cover {
                tracks[position].artwork = cover
                changed.append(tracks[position].id)
            }
        }
        return (tracks, changed)
    }

    /// Saves a smaller copy of the picture. The same cover is only stored once.
    static func saveArtwork(_ data: Data, isTemporary: Bool = false) -> String? {
        let hash = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
        let name = (isTemporary ? "tmp-" : "") + hash + ".jpg"
        let target = Folders.artworkFile(name)
        if FileManager.default.fileExists(atPath: target.path) { return name }

        // Refuse anything far bigger than a real cover, so a bad file can't use up the phone's memory.
        guard data.count <= 30_000_000 else { return nil }
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0,
              image.size.width * image.size.height <= 60_000_000 else { return nil }
        let scale = min(1, 900 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        do {
            try small.write(to: target, options: .atomic)
            return name
        } catch {
            return nil
        }
    }
}
