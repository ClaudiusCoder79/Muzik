import SwiftUI
import UIKit

struct RadioTab: View {
    let openPlayer: () -> Void

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var stations: StationStore
    @State private var isAdding = false
    @State private var showSaved = false
    @AppStorage("listRadio") private var isList = true

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)]

    var body: some View {
        NavigationStack {
            Group {
                if isList { list } else { tiles }
            }
            .navigationTitle("Radio")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { LayoutButton(isList: $isList) }
                ToolbarItem(placement: .topBarTrailing) {
                    if isList { EditButton() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSaved = true } label: { Label("Find later", systemImage: "bookmark") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { isAdding = true } label: { Label("Add station", systemImage: "plus") }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.showsBar { MiniPlayer(open: openPlayer) }
        }
        .sheet(isPresented: $isAdding) { AddStationView() }
        .sheet(isPresented: $showSaved) { SavedSongsView() }
    }

    private var list: some View {
        List {
            Section("My stations") {
                ForEach(stations.stations) { station in
                    StationRow(station: station)
                }
                .onDelete { stations.remove(at: $0) }
                .onMove { source, destination in
                    var order = stations.stations.map(\.id)
                    order.move(fromOffsets: source, toOffset: destination)
                    stations.reorder(order)
                }
                if stations.stations.isEmpty {
                    Button("Bring back the first stations") { stations.addStarters() }
                }
            }
            if player.isRadio, !player.recentSongs.isEmpty {
                Section("Recently played on " + (player.current?.title ?? "")) {
                    ForEach(player.recentSongs) { SongRow(song: $0, station: player.current?.title ?? "") }
                }
            }
        }
        .listStyle(.plain)
    }

    private var tiles: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(stations.stations) { station in
                        StationTile(station: station)
                            .contextMenu {
                                Button(role: .destructive) { stations.remove(station.id) } label: {
                                    Label("Remove station", systemImage: "trash")
                                }
                            }
                    }
                }
                if stations.stations.isEmpty {
                    Button("Bring back the first stations") { stations.addStarters() }
                }
                if player.isRadio, !player.recentSongs.isEmpty {
                    Text("Recently played on " + (player.current?.title ?? ""))
                        .font(.headline)
                        .padding(.top, 12)
                    ForEach(player.recentSongs) { SongRow(song: $0, station: player.current?.title ?? "") }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }
}

/// Tap to listen, tap again to stop.
struct StationRow: View {
    let station: Station
    @EnvironmentObject private var player: Player

    private var isCurrent: Bool { player.isRadio && player.current?.id == station.id }
    private var isOn: Bool { isCurrent && player.isPlaying }

    var body: some View {
        Button {
            if isCurrent { player.togglePlay() } else { player.playRadio(station.track) }
        } label: {
            HStack(spacing: 14) {
                ArtworkView(name: station.artwork, corner: 10).frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 3) {
                    Text(station.name)
                        .font(.headline)
                        .foregroundStyle(isCurrent ? Color.brand : Color.primary)
                        .lineLimit(1)
                    Text(isOn ? player.radioStatus : "Live radio")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: isOn ? "stop.circle.fill" : "play.circle")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(Color.brand)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isOn ? "Stops" : "Plays")
    }
}

struct StationTile: View {
    let station: Station
    @EnvironmentObject private var player: Player

    private var isCurrent: Bool { player.isRadio && player.current?.id == station.id }
    private var isOn: Bool { isCurrent && player.isPlaying }

    var body: some View {
        Button {
            if isCurrent { player.togglePlay() } else { player.playRadio(station.track) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ArtworkView(name: station.artwork)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: isOn ? "stop.circle.fill" : "play.circle.fill")
                            .font(.system(size: 36))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white, Color.brand)
                            .shadow(radius: 3)
                            .padding(8)
                    }
                Text(station.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isCurrent ? Color.brand : Color.primary)
                    .lineLimit(1)
                Text(isOn ? player.radioStatus : "Live radio")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isOn ? "Stops" : "Plays")
    }
}

/// The bookmark keeps a song in Find later.
struct SongRow: View {
    let song: RadioSong
    let station: String

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: song.image) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: "music.note")
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.secondarySystemBackground))
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).lineLimit(1)
                Text(song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(song.time ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            SaveSongButton(song: song, station: station)
        }
        .contextMenu {
            Button { UIPasteboard.general.string = song.name } label: {
                Label("Copy song name", systemImage: "doc.on.doc")
            }
        }
    }
}

/// Search for stations, or paste a stream address.
struct AddStationView: View {
    @EnvironmentObject private var stations: StationStore
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    @AppStorage("radioCountry") private var country = "PL"
    @State private var search = ""
    @State private var results: [Station] = []
    @State private var isSearching = false
    @State private var message: String?
    @State private var newName = ""

    private let countries = [("PL", "Poland"), ("GB", "United Kingdom"), ("DE", "Germany"),
                             ("US", "United States"), ("", "Everywhere")]

    private var address: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isAddress: Bool { address.lowercased().hasPrefix("http") }

    var body: some View {
        NavigationStack {
            List {
                if isAddress {
                    Section("Add this address") {
                        TextField("Station name", text: $newName)
                        Button("Add station") { addAddress() }
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || URL(string: address) == nil)
                    }
                } else {
                    Picker("Country", selection: $country) {
                        ForEach(countries, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    if isSearching { ProgressView().frame(maxWidth: .infinity) }
                    if let message { Text(message).foregroundStyle(.secondary) }
                    Section(address.isEmpty ? "Most popular" : "Results") {
                        ForEach(results) { row($0) }
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Station name or stream address")
            .autocorrectionDisabled()
            .navigationTitle("Add station")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            // Searches again when the name or country changes, after a short pause in typing.
            .task(id: country + "|" + address) { await find() }
        }
    }

    private func row(_ station: Station) -> some View {
        HStack(spacing: 8) {
            StationRow(station: station)
            if stations.contains(station) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("Added")
            } else {
                Button { stations.add(station) } label: {
                    Image(systemName: "plus.circle.fill").font(.title2).frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Add \(station.name)")
            }
        }
    }

    private func find() async {
        guard !isAddress else { return }
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else { return }
        isSearching = true
        message = nil
        do {
            let found = try await StationDirectory.search(address, country: country)
            guard !Task.isCancelled else { return }
            results = found
            if found.isEmpty { message = "Nothing found. Try a shorter name, or choose Everywhere." }
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            message = "Couldn't load the station list. Check your connection and try again."
        }
        isSearching = false
    }

    private func addAddress() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        stations.add(Station(id: "radio:" + UUID().uuidString, name: name, addresses: [address]))
        dismiss()
    }
}
