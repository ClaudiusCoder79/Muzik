import Foundation

struct RadioSong: Hashable, Identifiable, Sendable {
    let title: String
    let artist: String
    let time: String?
    let image: URL?

    var name: String { artist.isEmpty ? title : artist + " - " + title }
    var id: String { name + "|" + (time ?? "") }
}

/// Some stations publish what they're playing, with covers. Which one is used depends
/// on the stream's address, so it also works for stations added by searching.
struct SongFeed: Sendable {
    struct Update: Sendable {
        /// Nil during adverts, news and talking.
        let current: RadioSong?
        /// Oldest first.
        let past: [RadioSong]
    }

    private enum Source: Sendable {
        /// VOX FM, ESKA and the group's other stations, by channel number.
        case zpr(String)
        /// RMF stations, by their number on rmfon.pl.
        case rmf(Int)
    }

    private let source: Source

    init?(addresses: [String]) {
        guard let found = Self.findSource(addresses) else { return nil }
        source = found
    }

    private static func findSource(_ addresses: [String]) -> Source? {
        for address in addresses {
            let text = address.lowercased()
            if text.contains("smcdn.pl/") || text.contains("timesa.pl/"),
               let range = text.range(of: "/[0-9]{4}-[0-9]", options: .regularExpression) {
                return .zpr(String(text[range].dropFirst().prefix(4)))
            }
            if text.contains("rmf_fm") || text.contains("rmffm") {
                return .rmf(5)
            }
        }
        return nil
    }

    /// Seconds between looks.
    var interval: Double {
        if case .rmf = source { return 30 }
        return 20
    }

    /// Nil if the list can't be read. The radio plays on either way.
    func load() async -> Update? {
        switch source {
        case .zpr(let channel):
            guard let data = await Self.download("https://front-api.grupazprmedia.pl/music/v2/now_playing/\(channel)/"),
                  let answer = try? JSONDecoder().decode(ZprAnswer.self, from: data) else { return nil }
            return Update(current: answer.current?.song, past: (answer.pasts ?? []).compactMap(\.song))
        case .rmf(let number):
            guard let data = await Self.download("https://www.rmfon.pl/stacje/ajax_playing_main.txt"),
                  let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let station = all["radio\(number)"] as? [String: Any] else { return nil }
            func text(_ key: String) -> String {
                // This list writes an apostrophe as &quot;
                (station[key] as? String ?? "")
                    .replacingOccurrences(of: "&quot;", with: "'")
                    .replacingOccurrences(of: "&#039;", with: "'")
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !text("utwor").isEmpty else { return Update(current: nil, past: []) }
            let song = RadioSong(title: text("utwor"),
                                 artist: text("name").replacingOccurrences(of: " / ", with: ", "),
                                 time: nil, image: Self.picture(text("coverBigUrl")))
            return Update(current: song, past: [])
        }
    }

    private struct ZprAnswer: Decodable {
        let current: ZprSong?
        let pasts: [ZprSong]?
    }

    private struct ZprSong: Decodable {
        let name: String?
        let artists: [String]?
        let image: String?

        var song: RadioSong? {
            guard let name, !name.isEmpty else { return nil }
            return RadioSong(title: name, artist: (artists ?? []).joined(separator: ", "),
                             time: nil, image: SongFeed.picture(image))
        }
    }

    private static func picture(_ address: String?) -> URL? {
        guard let address, isWebAddress(address) else { return nil }
        return URL(string: address)
    }

    private static func download(_ address: String) async -> Data? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Muzik/2.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
