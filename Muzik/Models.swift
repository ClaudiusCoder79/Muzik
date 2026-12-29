import CryptoKit
import Foundation

/// One audio file.
struct Track: Codable, Identifiable, Hashable, Sendable {
    /// Path inside the app's folder, for example "Music/Abba/01 Song.mp3".
    let id: String
    let size: Int
    let modified: Double
    var title: String
    var artist: String
    var albumArtist: String
    var album: String
    var trackNumber: Int
    var discNumber: Int
    var duration: Double
    var artwork: String?
    var isBook: Bool
    /// Where a podcast episode is on the internet. Nil for the user's own files.
    var streamURL: String? = nil
    var isVideo: Bool? = nil
    /// Live radio: no start, end or position.
    var isLive: Bool? = nil
    /// Other addresses to try if a station's first one doesn't work.
    var spareURLs: [String]? = nil
    /// How much louder or quieter to play it, in decibels, from its ReplayGain tag.
    var gain: Double? = nil
    /// When it came into Muzik.
    var added: Double? = nil
    var genre: String? = nil

    var url: URL {
        guard let streamURL else { return Folders.documents.appendingPathComponent(id) }
        let download = Folders.episodeFile(id: id, address: streamURL)
        if FileManager.default.fileExists(atPath: download.path) { return download }
        return URL(string: streamURL) ?? download
    }
    var folder: String { (id as NSString).deletingLastPathComponent }
}

/// An album or an audiobook: a group of tracks in order.
struct MediaGroup: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let artwork: String?
    let isBook: Bool
    let tracks: [Track]

    var duration: Double { tracks.reduce(0) { $0 + $1.duration } }
}

/// Changes made in Muzik. The audio file itself is never touched.
struct TrackEdit: Codable, Equatable, Sendable {
    var title: String?
    var artist: String?
    var albumArtist: String?
    var album: String?
    var trackNumber: Int?
    var discNumber: Int?
    var artwork: String?
    var genre: String?

    func applied(to track: Track) -> Track {
        var track = track
        if let title { track.title = title }
        if let artist { track.artist = artist }
        if let albumArtist { track.albumArtist = albumArtist }
        if let album { track.album = album }
        if let trackNumber { track.trackNumber = trackNumber }
        if let discNumber { track.discNumber = discNumber }
        if let artwork { track.artwork = artwork }
        if let genre { track.genre = genre }
        return track
    }
}

/// How far the listener got in a podcast episode.
struct EpisodeState: Codable, Equatable, Sendable {
    var time: Double = 0
    var isPlayed = false
}

struct Playlist: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var trackIDs: [String]
}

struct Chapter: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let start: Double
    let end: Double
}

/// Where the listener got to in a book.
struct BookProgress: Codable, Sendable {
    var trackID: String
    var time: Double
}

enum Folders {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    static let artwork = support.appendingPathComponent("Artwork", isDirectory: true)

    /// Covers of songs on the radio start with "tmp-" and are kept where iOS can clear them away.
    static func artworkFile(_ name: String) -> URL {
        let folder = name.hasPrefix("tmp-") ? FileManager.default.temporaryDirectory : artwork
        return folder.appendingPathComponent(name)
    }
    static let index = support.appendingPathComponent("library.json")
    static let edits = support.appendingPathComponent("edits.json")
    static let playlists = support.appendingPathComponent("playlists.json")
    /// Smart playlists.
    static let rules = support.appendingPathComponent("rules.json")
    /// How each song sounds, and the choices made for the moods.
    static let sounds = support.appendingPathComponent("sounds.json")
    static let moods = support.appendingPathComponent("moods.json")

    static let listening = support.appendingPathComponent("listening.json")
    static let stations = support.appendingPathComponent("stations.json")
    static let podcasts = support.appendingPathComponent("podcasts.json")
    static let episodes = support.appendingPathComponent("Episodes", isDirectory: true)

    /// Where a downloaded episode is kept.
    static func episodeFile(id: String, address: String) -> URL {
        let hash = SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let ending = URL(string: address)?.pathExtension.lowercased() ?? ""
        let known = ["mp3", "m4a", "m4b", "aac", "mp4", "m4v", "mov", "wav"].contains(ending)
        return episodes.appendingPathComponent(hash + "." + (known ? ending : "mp3"))
    }

    static let music = "Music"
    static let books = "Audiobooks"
    /// Songs added "as single songs". They show under Songs, never as an album.
    static let singles = music + "/Singles"

    static func createAll() {
        let folders = [
            documents.appendingPathComponent(music, isDirectory: true),
            documents.appendingPathComponent(books, isDirectory: true),
            artwork,
            episodes
        ]
        for folder in folders {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // Downloaded episodes can be downloaded again, so they stay out of the iPhone's backups.
        var skipBackup = URLResourceValues()
        skipBackup.isExcludedFromBackup = true
        var downloads = episodes
        try? downloads.setResourceValues(skipBackup)
    }
}

/// True for ordinary web addresses only. Anything that comes from outside the app
/// (a backup, a podcast feed, the clipboard) is checked with this before it's opened.
func isWebAddress(_ text: String?) -> Bool {
    guard let text, let scheme = URL(string: text)?.scheme?.lowercased() else { return false }
    return scheme == "http" || scheme == "https"
}

/// 75 -> "1:15", 3675 -> "1:01:15"
func clockText(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let total = Int(seconds)
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// 5400 -> "1 hr 30 min"
func lengthText(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0 min" }
    let minutes = max(1, Int(seconds / 60))
    return minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min"
}
