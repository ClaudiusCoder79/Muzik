import SwiftUI

/// Podcast notes with links that open and times that jump to that place in the episode.
struct NotesText: View {
    let notes: String
    var duration = 0.0
    /// Nil where times can't be used, as in a podcast's own description.
    var goTo: ((Double) -> Void)?

    @State private var shown: AttributedString?

    private static let scheme = "muzik-time"

    var body: some View {
        Text(shown ?? "")
            .textSelection(.enabled)
            .tint(Color.brand)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == Self.scheme else { return .systemAction }
                if let seconds = Double(url.absoluteString.dropFirst(Self.scheme.count + 1)) { goTo?(seconds) }
                return .handled
            })
            .onAppear { if shown == nil { shown = build() } }
            .onChange(of: notes) { shown = build() }
    }

    private func build() -> AttributedString {
        var result = AttributedString()
        for piece in Notes.pieces(notes, duration: duration) {
            switch piece {
            case .text(let text):
                result += AttributedString(text)
            case .link(let name, let url):
                var part = AttributedString(name)
                part.link = url
                result += part
            case .time(let name, let seconds):
                var part = AttributedString(name)
                if goTo != nil {
                    part.link = URL(string: Self.scheme + ":\(Int(seconds))")
                    part.font = .body.weight(.semibold).monospacedDigit()
                }
                result += part
            }
        }
        return result
    }
}

/// A symbol with its name under it, for a row of buttons.
struct IconOverText: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 6) {
            configuration.icon.font(.title2).frame(height: 28)
            configuration.title
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .contentShape(Rectangle())
    }
}

/// Everything about one episode: its notes, its bookmarks and what can be done with it.
struct EpisodeView: View {
    let item: EpisodeItem

    private enum Part: String, CaseIterable { case details = "Details", bookmarks = "Bookmarks" }

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var downloads: EpisodeDownloads
    @EnvironmentObject private var listening: ListeningStore
    @EnvironmentObject private var podcasts: PodcastStore
    @Environment(\.dismiss) private var dismiss
    @State private var part = Part.details

    private var isCurrent: Bool { player.isPodcast && player.current?.id == item.id }
    private var isPlayed: Bool { player.episodes[item.id]?.isPlayed == true }

    var body: some View {
        NavigationStack {
            Group {
                switch part {
                case .details: details
                case .bookmarks:
                    BookmarkList(bookID: item.id, place: place, kind: "episode") { mark in
                        player.playEpisode(item.track, at: mark.time)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $part) {
                        ForEach(Part.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 200)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let isStarred = listening.isFavourite(item.id)
                    Button { listening.toggleFavourite(item.id) } label: {
                        Label("Star", systemImage: isStarred ? "star.fill" : "star")
                    }
                    .accessibilityValue(isStarred ? "On" : "Off")
                    if let address = item.episode.shareAddress {
                        ShareLink(item: address, subject: Text(item.episode.title),
                                  message: Text(item.episode.title + " – " + item.podcast.title))
                    }
                }
            }
        }
    }

    private var details: some View {
        ScrollView {
            VStack(spacing: 18) {
                ArtworkView(name: item.podcast.artwork, corner: 12).frame(width: 120, height: 120)
                VStack(spacing: 6) {
                    Text(item.episode.title).font(.title3.bold()).multilineTextAlignment(.center)
                    if podcasts.podcast(item.podcast.id) != nil {
                        NavigationLink { PodcastView(id: item.podcast.id) } label: {
                            HStack(spacing: 5) {
                                Text(item.podcast.title)
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            }
                        }
                    } else {
                        Text(item.podcast.title).foregroundStyle(.secondary)
                    }
                    Text(facts).font(.footnote).foregroundStyle(.secondary)
                }
                Button { play() } label: {
                    Image(systemName: isCurrent && player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 64))
                }
                .accessibilityLabel(isCurrent && player.isPlaying ? "Pause" : "Play")
                buttons
                Divider()
                Group {
                    if item.episode.notes.isEmpty {
                        Text("This episode has no notes.").foregroundStyle(.secondary)
                    } else {
                        NotesText(notes: item.episode.notes, duration: item.episode.duration) { time in
                            player.playEpisode(item.track, at: time)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
    }

    private var buttons: some View {
        HStack(alignment: .top, spacing: 4) {
            DownloadButton(track: item.track)
            Menu {
                Button { player.addToUpNext(item.track, first: true) } label: {
                    Label("Play next", systemImage: "text.insert")
                }
                Button { player.addToUpNext(item.track, first: false) } label: {
                    Label("Play last", systemImage: "text.append")
                }
            } label: {
                Label("Add", systemImage: "plus").labelStyle(IconOverText())
            }
            .disabled(isCurrent)
            Button { player.setPlayed([item.id], !isPlayed) } label: {
                Label(isPlayed ? "Played" : "Mark as played",
                      systemImage: isPlayed ? "checkmark.circle.fill" : "checkmark.circle")
            }
        }
        .labelStyle(IconOverText())
        .buttonStyle(.borderless)
    }

    /// The date, length and size, as far as they're known.
    private var facts: String {
        var parts: [String] = []
        if let date = item.episode.date { parts.append(date.formatted(.dateTime.day().month(.abbreviated).year())) }
        if item.episode.duration > 0 { parts.append(lengthText(item.episode.duration)) }
        if let fraction = downloads.progress[item.id] {
            parts.append("Downloading \(Int(fraction * 100))%")
        } else if let size = item.episode.size, size > 100_000 {
            parts.append(Int64(size).formatted(.byteCount(style: .file)))
        }
        return parts.joined(separator: " · ")
    }

    /// Where the listener is now, for a new bookmark. Nil if this episode isn't in the player.
    private var place: BookmarksView.Spot? {
        guard isCurrent else { return nil }
        return BookmarksView.Spot(trackID: item.id, title: item.episode.title, time: player.clock.time)
    }

    private func play() {
        if isCurrent { player.togglePlay() } else { player.playEpisode(item.track) }
    }
}
