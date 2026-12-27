import CryptoKit
import Foundation

/// Copies of the same song.
struct DuplicateGroup: Identifiable, Sendable {
    /// Best first: files without quality loss, then the biggest.
    let songs: [Track]
    /// True if the files hold the same sound, byte for byte as far as was checked.
    let isExact: Bool
    var id: String { songs.first?.id ?? "" }
}

enum DuplicateFinder {
    /// `print` gives a short check of a file's contents, or nil if it can't be read.
    static func find(in all: [Track], print: (Track) -> String?) -> [DuplicateGroup] {
        let songs = all.filter { !$0.isBook && $0.streamURL == nil }
        var parent = Array(songs.indices)
        func root(_ start: Int) -> Int {
            var place = start
            while parent[place] != place {
                parent[place] = parent[parent[place]]
                place = parent[place]
            }
            return place
        }
        func join(_ a: Int, _ b: Int) { parent[root(b)] = root(a) }

        // The same file twice, whatever it's called. Only files of equal size need opening.
        var prints: [Int: String] = [:]
        for places in Dictionary(grouping: songs.indices, by: { songs[$0].size }).values where places.count > 1 {
            var first: [String: Int] = [:]
            for place in places {
                guard let check = print(songs[place]) else { continue }
                prints[place] = check
                if let known = first[check] { join(known, place) } else { first[check] = place }
            }
        }

        // The same title and artist, and the same length to within 2 seconds.
        let named = Dictionary(grouping: songs.indices) { place -> String in
            let title = plainName(songs[place].title)
            return title.isEmpty ? "" : title + "|" + plainName(songs[place].artist)
        }
        for (name, places) in named where !name.isEmpty && places.count > 1 {
            let ordered = places.sorted { songs[$0].duration < songs[$1].duration }
            for (a, b) in zip(ordered, ordered.dropFirst()) {
                guard songs[a].duration > 0, songs[b].duration - songs[a].duration <= 2 else { continue }
                join(a, b)
            }
        }

        return Dictionary(grouping: songs.indices, by: root).values.filter { $0.count > 1 }.map { places in
            let checks = places.map { prints[$0] }
            let isExact = checks.allSatisfy { $0 != nil && $0 == checks[0] }
            return DuplicateGroup(songs: places.map { songs[$0] }.sorted(by: isBetter), isExact: isExact)
        }
        .sorted { a, b in
            (a.songs.first?.title ?? "").localizedStandardCompare(b.songs.first?.title ?? "") == .orderedAscending
        }
    }

    private static func isBetter(_ a: Track, _ b: Track) -> Bool {
        let first = isLossless(a), second = isLossless(b)
        if first != second { return first }
        if a.size != b.size { return a.size > b.size }
        return a.id.localizedStandardCompare(b.id) == .orderedAscending
    }

    private static func isLossless(_ track: Track) -> Bool {
        ["flac", "wav", "aif", "aiff"].contains((track.id as NSString).pathExtension.lowercased())
    }

    /// Checks three small pieces of the sound, so big files don't have to be read whole.
    static func check(_ track: Track) -> String? {
        guard let file = try? FileHandle(forReadingFrom: track.url) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        for part in [0.25, 0.5, 0.75] {
            guard (try? file.seek(toOffset: UInt64(Double(track.size) * part))) != nil,
                  let piece = try? file.read(upToCount: 65_536) else { return nil }
            hash.update(data: piece)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
