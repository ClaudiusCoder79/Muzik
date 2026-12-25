import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum PodcastSection: String, CaseIterable {
    case shows = "Shows", new = "New", started = "Started", downloaded = "Saved"
}

/// An episode together with the podcast it belongs to.
struct EpisodeItem: Identifiable, Hashable {
    let podcast: Podcast
    let episode: Episode
    var id: String { episode.id }
    var track: Track { podcast.track(episode) }

    static func == (a: EpisodeItem, b: EpisodeItem) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct PodcastsTab: View {
    let openPlayer: () -> Void

    @EnvironmentObject private var podcasts: PodcastStore
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var downloads: EpisodeDownloads
    @State private var section = PodcastSection.shows
    @State private var isAdding = false
    @State private var showSettings = false

    @AppStorage("listPodcasts") private var isList = false

    private var columns: [GridItem] {
        isList ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 105), spacing: 10, alignment: .top)]
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Podcasts")
                .navigationDestination(for: String.self) { PodcastView(id: $0) }
                // In a task of its own, so redrawing the list can't cancel it halfway.
                .refreshable { await Task { await podcasts.refresh() }.value }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if section == .shows, !podcasts.podcasts.isEmpty { LayoutButton(isList: $isList) }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { isAdding = true } label: { Label("Add podcast", systemImage: "plus") }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                    }
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.showsBar { MiniPlayer(open: openPlayer) }
        }
        .sheet(isPresented: $isAdding) { AddPodcastView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    @ViewBuilder
    private var content: some View {
        if podcasts.podcasts.isEmpty {
            ContentUnavailableView {
                Label("No podcasts yet", systemImage: "antenna.radiowaves.left.and.right")
            } description: {
                Text("Search for a podcast and follow it to see its episodes here.")
            } actions: {
                Button("Find podcasts") { isAdding = true }
                    .buttonStyle(.borderedProminent)
            }
        } else if section == .shows {
            ScrollView {
                VStack(spacing: 16) {
                    picker
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(podcasts.podcasts) { show in
                            NavigationLink(value: show.id) {
                                if isList { line(show) } else { tile(show) }
                            }
                                .buttonStyle(.plain)
                        }
                    }
                    Text(podcasts.podcasts.count == 1 ? "1 podcast" : "\(podcasts.podcasts.count) podcasts")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
        } else {
            let items = episodes
            List {
                picker.listRowSeparator(.hidden)
                if items.isEmpty {
                    Text(emptyText)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                }
                ForEach(items) { EpisodeRow(item: $0, showsArtwork: true) }
            }
            .listStyle(.plain)
        }
    }

    private var picker: some View {
        Picker("Show", selection: $section) {
            ForEach(PodcastSection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private func line(_ show: Podcast) -> some View {
        let count = newEpisodes(show).count
        return HStack(spacing: 14) {
            ArtworkView(name: show.artwork, corner: 8).frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(show.title).font(.body.weight(.semibold)).lineLimit(2)
                Text(show.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if count > 0 {
                Text("\(count)")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.brand, in: Capsule())
                    .accessibilityLabel("\(count) new")
            }
        }
        .contentShape(Rectangle())
    }

    private func tile(_ show: Podcast) -> some View {
        let count = newEpisodes(show).count
        return ArtworkView(name: show.artwork, corner: 8)
            .overlay(alignment: .topTrailing) {
                if count > 0 {
                    Text("\(count)")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.brand, in: Capsule())
                        .padding(5)
                }
            }
            .overlay {
                if show.artwork == nil {
                    Text(show.title).font(.caption.bold()).multilineTextAlignment(.center).padding(6)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(count > 0 ? "\(show.title), \(count) new" : show.title)
    }

    /// Not played, and released since a week before the podcast was followed.
    private func newEpisodes(_ show: Podcast) -> [Episode] {
        let start = show.followedAt.addingTimeInterval(-7 * 24 * 3600)
        return show.episodes.filter { episode in
            guard let date = episode.date, date > start else { return false }
            return player.episodes[episode.id]?.isPlayed != true
        }
    }

    private var episodes: [EpisodeItem] {
        let all = podcasts.podcasts.flatMap { show -> [EpisodeItem] in
            let chosen: [Episode]
            switch section {
            case .new: chosen = newEpisodes(show)
            case .started: chosen = show.episodes.filter { (player.episodes[$0.id]?.time ?? 0) > 0 }
            case .downloaded:
                chosen = show.episodes.filter { downloads.finished[$0.id] != nil || downloads.progress[$0.id] != nil }
            case .shows: chosen = []
            }
            return chosen.map { EpisodeItem(podcast: show, episode: $0) }
        }
        return all.sorted { ($0.episode.date ?? .distantPast) > ($1.episode.date ?? .distantPast) }
    }

    private var emptyText: String {
        switch section {
        case .new: return "You're up to date."
        case .started: return "Episodes you've started will show here."
        default: return "Episodes you download will show here."
        }
    }
}

struct EpisodeRow: View {
    let item: EpisodeItem
    let showsArtwork: Bool

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var downloads: EpisodeDownloads
    @State private var isOpen = false

    private var state: EpisodeState { player.episodes[item.id] ?? EpisodeState() }
    private var isCurrent: Bool { player.isPodcast && player.current?.id == item.id }

    var body: some View {
        HStack(spacing: 12) {
            Button { isOpen = true } label: {
                HStack(spacing: 12) {
                    if showsArtwork {
                        ArtworkView(name: item.podcast.artwork, corner: 6).frame(width: 52, height: 52)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        if let date = item.episode.date {
                            Text(date.formatted(.dateTime.day().month(.abbreviated).year()))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(item.episode.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                            .foregroundStyle(isCurrent ? Color.brand : Color.primary)
                        HStack(spacing: 5) {
                            if downloads.finished[item.id] != nil {
                                Image(systemName: "arrow.down.circle.fill")
                                    .foregroundStyle(Color.brand)
                                    .accessibilityLabel("Downloaded")
                            } else if let fraction = downloads.progress[item.id] {
                                Text("Downloading \(Int(fraction * 100))%")
                            }
                            if item.episode.isVideo == true {
                                Image(systemName: "video.fill").accessibilityLabel("Video")
                            }
                            Text(timeText)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { play() } label: {
                Image(systemName: isCurrent && player.isPlaying ? "pause.circle" : "play.circle")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(Color.brand)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isCurrent && player.isPlaying ? "Pause" : "Play")
        }
        .opacity(state.isPlayed ? 0.5 : 1)
        .swipeActions(edge: .leading) {
            Button { player.addToUpNext(item.track, first: true) } label: {
                Label("Play next", systemImage: "text.insert")
            }
            .tint(.indigo)
            Button { player.addToUpNext(item.track, first: false) } label: {
                Label("Play last", systemImage: "text.append")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .trailing) {
            Button { player.setPlayed([item.id], !state.isPlayed) } label: {
                Label(state.isPlayed ? "Not played" : "Played", systemImage: "checkmark")
            }
            .tint(.green)
            DownloadButton(track: item.track)
        }
        .sheet(isPresented: $isOpen) { EpisodeView(item: item) }
    }

    private var timeText: String {
        if state.isPlayed { return "Played" }
        guard item.episode.duration > 0 else { return state.time > 0 ? "Started" : "" }
        if state.time > 0 { return lengthText(item.episode.duration - state.time) + " left" }
        return lengthText(item.episode.duration)
    }

    private func play() {
        if isCurrent { player.togglePlay() } else { player.playEpisode(item.track) }
    }
}

/// Download, cancel or delete, whichever fits.
struct DownloadButton: View {
    let track: Track
    @EnvironmentObject private var downloads: EpisodeDownloads

    var body: some View {
        if downloads.finished[track.id] != nil {
            Button { downloads.delete([track.id]) } label: { Label("Delete download", systemImage: "trash") }
                .tint(.red)
        } else if downloads.progress[track.id] != nil {
            Button { downloads.cancel(track.id) } label: { Label("Cancel download", systemImage: "xmark") }
                .tint(.gray)
        } else {
            Button { downloads.start(track) } label: { Label("Download", systemImage: "arrow.down.circle") }
                .tint(Color.brand)
        }
    }
}

/// One podcast and its episodes.
struct PodcastView: View {
    let id: String

    @EnvironmentObject private var podcasts: PodcastStore
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var downloads: EpisodeDownloads
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var showsAbout = false
    @State private var confirmUnfollow = false
    @AppStorage("hidePlayed") private var hidePlayed = false

    var body: some View {
        if let show = podcasts.podcast(id) {
            List {
                header(show).listRowSeparator(.hidden)
                ForEach(episodes(show)) { EpisodeRow(item: $0, showsArtwork: false) }
            }
            .listStyle(.plain)
            .searchable(text: $search, prompt: "Search episodes")
            .navigationTitle(show.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { menu(show) }
            }
            .confirmationDialog("Unfollow \"\(show.title)\"?", isPresented: $confirmUnfollow, titleVisibility: .visible) {
                Button("Unfollow", role: .destructive) { unfollow(show) }
            } message: {
                Text("Its downloaded episodes are deleted too.")
            }
        }
    }

    private func header(_ show: Podcast) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                ArtworkView(name: show.artwork, corner: 12).frame(width: 110, height: 110)
                VStack(alignment: .leading, spacing: 4) {
                    Text(show.title).font(.title3.bold()).lineLimit(3)
                    Text(show.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    Text("\(show.episodes.count) episodes").font(.caption).foregroundStyle(.secondary)
                }
            }
            if podcasts.setAside.contains(show.id) {
                Text("Muzik closed twice while loading this podcast, so it's left out when podcasts update by themselves. Pull down on the Podcasts screen to try it again.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if show.episodes.isEmpty {
                Text("The episodes haven't loaded yet. Pull down on the Podcasts screen to try again.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if !show.about.isEmpty {
                Text(show.about)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(showsAbout ? nil : 3)
                    .onTapGesture { showsAbout.toggle() }
            }
        }
        .padding(.vertical, 6)
    }

    private func menu(_ show: Podcast) -> some View {
        Menu {
            Toggle("Hide played episodes", isOn: $hidePlayed)
            Button { player.setPlayed(show.episodes.map(\.id), true) } label: {
                Label("Mark all as played", systemImage: "checkmark.circle")
            }
            Button(role: .destructive) { confirmUnfollow = true } label: {
                Label("Unfollow", systemImage: "minus.circle")
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
    }

    private func episodes(_ show: Podcast) -> [EpisodeItem] {
        show.episodes.filter { episode in
            if hidePlayed, player.episodes[episode.id]?.isPlayed == true { return false }
            return search.isEmpty || episode.title.localizedStandardContains(search)
        }
        .map { EpisodeItem(podcast: show, episode: $0) }
    }

    private func unfollow(_ show: Podcast) {
        let ids = show.episodes.map(\.id)
        ids.forEach { if downloads.progress[$0] != nil { downloads.cancel($0) } }
        downloads.delete(ids)
        player.removeFromUpNext(Set(ids))
        dismiss()
        podcasts.unfollow(show.id)
    }
}

/// An episode's notes and buttons.
struct EpisodeView: View {
    let item: EpisodeItem

    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let isPlayed = player.episodes[item.id]?.isPlayed == true
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        ArtworkView(name: item.podcast.artwork, corner: 10).frame(width: 84, height: 84)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.episode.title).font(.headline)
                            Text(item.podcast.title).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Button {
                        player.playEpisode(item.track)
                        dismiss()
                    } label: {
                        Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    VStack(alignment: .leading, spacing: 14) {
                        DownloadButton(track: item.track)
                        Button { player.addToUpNext(item.track, first: true); dismiss() } label: {
                            Label("Play next", systemImage: "text.insert")
                        }
                        Button { player.addToUpNext(item.track, first: false); dismiss() } label: {
                            Label("Play last", systemImage: "text.append")
                        }
                        Button { player.setPlayed([item.id], !isPlayed) } label: {
                            Label(isPlayed ? "Mark as not played" : "Mark as played", systemImage: "checkmark.circle")
                        }
                    }
                    Divider()
                    Text(item.episode.notes.isEmpty ? "This episode has no notes." : item.episode.notes)
                        .textSelection(.enabled)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Episode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// Search for podcasts, or paste a feed address.
struct AddPodcastView: View {
    @EnvironmentObject private var podcasts: PodcastStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var results: [PodcastResult] = []
    @State private var isSearching = false
    @State private var message: String?
    @State private var isImporting = false

    private var isAddress: Bool { search.lowercased().hasPrefix("http") }

    var body: some View {
        NavigationStack {
            List {
                if isSearching {
                    ProgressView().frame(maxWidth: .infinity).listRowSeparator(.hidden)
                }
                if let status = podcasts.importStatus {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(status).foregroundStyle(.secondary)
                    }
                    .listRowSeparator(.hidden)
                }
                if let message {
                    Text(message).foregroundStyle(.secondary).listRowSeparator(.hidden)
                }
                ForEach(results) { row($0) }
            }
            .listStyle(.plain)
            .overlay {
                if results.isEmpty, !isSearching, message == nil, podcasts.importStatus == nil {
                    ContentUnavailableView("Find podcasts", systemImage: "magnifyingglass",
                                           description: Text("Type a name, paste an RSS address, or tap From file to import a list."))
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name or RSS address")
            .autocorrectionDisabled()
            .onSubmit(of: .search) { find() }
            .navigationTitle("Add podcast")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("From file") { isImporting = true }
                        .disabled(podcasts.importStatus != nil)
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            // Podcast apps give their lists all sorts of file types, so any file can be chosen.
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [.xml, .plainText, .data]) { result in
                guard case .success(let url) = result else { return }
                message = nil
                results = []
                Task { message = await podcasts.importList(url) }
            }
        }
    }

    private func row(_ result: PodcastResult) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: result.artworkUrl100 ?? "")) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color(.secondarySystemBackground)
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(result.collectionName ?? "").font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(result.artistName ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if podcasts.podcast(result.id) != nil {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.brand)
                    .accessibilityLabel("Following")
            } else {
                Button { follow(result) } label: {
                    Image(systemName: "plus.circle").font(.title2).frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Follow")
            }
        }
    }

    private func find() {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSearching else { return }
        message = nil
        results = []
        isSearching = true
        Task {
            if isAddress {
                if let problem = await podcasts.follow(text) { message = problem } else { dismiss() }
            } else {
                do {
                    results = try await podcasts.search(text)
                    if results.isEmpty { message = "Nothing found. Check the spelling, or try fewer words." }
                } catch {
                    message = "Couldn't search. Check your connection and try again."
                }
            }
            isSearching = false
        }
    }

    private func follow(_ result: PodcastResult) {
        Task {
            // Following another one mustn't wipe out what went wrong with this one.
            if let problem = await podcasts.follow(result) { message = problem }
        }
    }
}
