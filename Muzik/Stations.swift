import Foundation
import UIKit

struct Station: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    /// The best address first, then spares.
    var addresses: [String]
    var logo: String?
    var artwork: String?

    static let voxFMID = "radio:voxfm"

    /// The form the player understands.
    var track: Track {
        Track(id: id, size: 0, modified: 0, title: name, artist: "Live radio", albumArtist: "", album: "",
              trackNumber: 0, discNumber: 0, duration: 0, artwork: artwork, isBook: false,
              streamURL: addresses.first ?? "", isLive: true, spareURLs: Array(addresses.dropFirst()))
    }

    static let starters = [
        Station(id: voxFMID, name: "VOX FM",
                addresses: ["https://ic2.smcdn.pl/3990-1.mp3", "https://ic1.smcdn.pl/3990-1.mp3"],
                logo: "https://www.voxfm.pl/apple-touch-icon.png"),
        Station(id: "radio:rmffm", name: "RMF FM",
                addresses: ["https://rs101-krk.rmfstream.pl/rmf_fm", "http://31.192.216.8/rmf_fm",
                            "https://rs101-krk-cyfronet.rmfstream.pl/RMFFM48"],
                logo: "https://www.rmf.fm/assets/images/favicon/apple-icon-120x120.png"),
        Station(id: "radio:rmf24", name: "RMF 24",
                addresses: ["https://rs102-krk-cyfronet.rmfstream.pl/RMF24"]),
        Station(id: "radio:zet", name: "Radio ZET",
                addresses: ["https://r.dcs.redcdn.pl/sc/o2/Eurozet/live/audio.livx?audio=5",
                            "https://n-11-21.dcs.redcdn.pl/sc/o2/Eurozet/live/audio.livx?audio=5"],
                logo: "https://gfx-player.radiozet.pl/design/player_radiozet/images/favicon/apple-touch-icon.png"),
        Station(id: "radio:jedynka", name: "Polskie Radio Jedynka",
                addresses: ["https://stream11.polskieradio.pl/pr1/pr1.sdp/playlist.m3u8",
                            "http://stream3.polskieradio.pl:8900/;", "http://stream3.polskieradio.pl:8950/;.mp3"])
    ]
}

@MainActor
final class StationStore: ObservableObject {
    @Published private(set) var stations: [Station] = []

    init() {
        Folders.createAll()
        if let data = try? Data(contentsOf: Folders.stations),
           let saved = try? JSONDecoder().decode([Station].self, from: data) {
            stations = saved
        } else {
            stations = Station.starters
            save()
        }
        findLogos()
    }

    func contains(_ station: Station) -> Bool {
        stations.contains { $0.id == station.id || $0.addresses.first == station.addresses.first }
    }

    func add(_ station: Station) {
        var station = station
        station.addresses = station.addresses.filter { isWebAddress($0) }
        guard !station.addresses.isEmpty, !contains(station) else { return }
        stations.append(station)
        save()
        findLogos()
    }

    func remove(at offsets: IndexSet) {
        stations = stations.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        save()
    }

    func remove(_ id: String) {
        stations.removeAll { $0.id == id }
        save()
    }

    /// Puts the stations in a new order.
    func reorder(_ ids: [String]) {
        stations = ids.compactMap { id in stations.first { $0.id == id } }
        save()
    }

    func addStarters() {
        stations += Station.starters.filter { !contains($0) }
        save()
        findLogos()
    }

    /// Adds the stations in a backup. Their pictures are found again.
    func restore(_ saved: [Station]) {
        for var station in saved {
            station.addresses = station.addresses.filter { isWebAddress($0) }
            guard !station.addresses.isEmpty, !contains(station) else { continue }
            station.artwork = nil
            if !isWebAddress(station.logo) { station.logo = nil }
            stations.append(station)
        }
        save()
        findLogos()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(stations) {
            try? data.write(to: Folders.stations, options: .atomic)
        }
    }

    private func findLogos() {
        for station in stations where station.artwork == nil {
            Task {
                let artwork = await Self.picture(for: station)
                guard let position = stations.firstIndex(where: { $0.id == station.id }) else { return }
                stations[position].artwork = artwork
                save()
            }
        }
    }

    private static func picture(for station: Station) async -> String? {
        if let logo = station.logo, let url = URL(string: logo), let data = try? await ArtworkSearch.fetch(url),
           let name = await Task.detached(operation: { LibraryScanner.saveArtwork(data) }).value {
            return name
        }
        return LibraryScanner.saveArtwork(drawCover(station.name))
    }

    /// A plain cover with the station's name.
    private static func drawCover(_ name: String) -> Data {
        let size = CGSize(width: 800, height: 800)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let shade = name.utf8.reduce(0) { ($0 + Int($1) * 7) % 100 }
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor(hue: CGFloat(shade) / 100, saturation: 0.6, brightness: 0.45, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let centred = NSMutableParagraphStyle()
            centred.alignment = .center
            let text = NSAttributedString(string: name, attributes: [
                .font: UIFont.systemFont(ofSize: name.count > 10 ? 105 : 150, weight: .bold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: centred
            ])
            let area = text.boundingRect(with: CGSize(width: 700, height: 700),
                                         options: [.usesLineFragmentOrigin], context: nil)
            text.draw(with: CGRect(x: 50, y: (800 - area.height) / 2, width: 700, height: area.height),
                      options: [.usesLineFragmentOrigin], context: nil)
        }
    }
}

/// Searches Radio Browser, a free list of stations kept by volunteers.
enum StationDirectory {
    private struct Entry: Decodable {
        let stationuuid: String
        let name: String
        let url: String
        let url_resolved: String?
        let favicon: String?
        let codec: String?
    }

    /// An empty name gives the most popular stations. An empty country means everywhere.
    static func search(_ name: String, country: String) async throws -> [Station] {
        var lastError: Error = URLError(.cannotConnectToHost)
        for server in ["de1", "de2", "fi1"] {
            do {
                return try await search(name, country: country, server: server)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func search(_ name: String, country: String, server: String) async throws -> [Station] {
        var components = URLComponents(string: "https://\(server).api.radio-browser.info/json/stations/search")
        var parts = ["order": "clickcount", "reverse": "true", "hidebroken": "true", "limit": "60"]
        if !name.isEmpty { parts["name"] = name }
        if !country.isEmpty { parts["countrycode"] = country }
        components?.queryItems = parts.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components?.url else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Muzik/1.8", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

        var seen = Set<String>()
        return try JSONDecoder().decode([Entry].self, from: data).compactMap { entry in
            // iPhones can't play Ogg streams.
            guard !(entry.codec ?? "").uppercased().contains("OGG") else { return nil }
            let resolved = entry.url_resolved ?? ""
            let addresses = [resolved, entry.url].filter { URL(string: $0)?.scheme?.hasPrefix("http") == true }
            guard let first = addresses.first, seen.insert(first).inserted else { return nil }
            let spares = addresses.dropFirst().filter { $0 != first }
            return Station(id: "radio:" + entry.stationuuid,
                           name: entry.name.trimmingCharacters(in: .whitespacesAndNewlines),
                           addresses: [first] + spares,
                           logo: (entry.favicon ?? "").hasPrefix("http") ? entry.favicon : nil)
        }
    }
}
