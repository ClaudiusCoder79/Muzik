import SwiftUI
import UIKit

struct SmartListView: View {
    let list: SmartList

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningStore

    var body: some View {
        let songs = list.songs(library: library, listening: listening)
        List {
            if songs.isEmpty {
                ContentUnavailableView(list.name, systemImage: list.icon, description: Text(list.emptyText))
                    .listRowSeparator(.hidden)
            } else {
                HStack(spacing: 12) {
                    Button { player.play(songs) } label: {
                        Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { player.play(songs, shuffled: true) } label: {
                        Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .listRowSeparator(.hidden)
            }
            ForEach(songs) { song in
                Button {
                    player.play(songs, startAt: songs.firstIndex(of: song) ?? 0)
                } label: {
                    TrackRow(track: song, number: nil, isCurrent: player.current?.id == song.id)
                }
                .buttonStyle(.plain)
                .modifier(TrackMenu(track: song))
            }
        }
        .listStyle(.plain)
        .navigationTitle(list.name)
    }
}

struct HeartButton: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "heart.fill" : "heart")
                .font(.title3)
                .foregroundStyle(isOn ? Color.red : Color.secondary)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Favourite")
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// The bookmarks in one book or episode, in a window of their own.
struct BookmarksView: View {
    struct Spot {
        let trackID: String
        let title: String
        let time: Double
    }

    let bookID: String
    /// Where the listener is now. Nil if the book isn't open in the player.
    let place: Spot?
    var kind = "book"
    let open: (Bookmark) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            BookmarkList(bookID: bookID, place: place, kind: kind, open: { mark in
                open(mark)
                dismiss()
            }, added: { dismiss() })
            .navigationTitle("Bookmarks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }
}

struct BookmarkList: View {
    let bookID: String
    let place: BookmarksView.Spot?
    /// "book" or "episode"
    let kind: String
    let open: (Bookmark) -> Void
    var added: () -> Void = {}

    @EnvironmentObject private var listening: ListeningStore
    @State private var note = ""
    /// Where the listener was when this opened, so it stays put while you type.
    @State private var spot: BookmarksView.Spot?
    @State private var editing: Bookmark?
    @State private var newNote = ""

    private var marks: [Bookmark] {
        let all = listening.bookmarks(in: bookID)
        // An episode is one file, so its bookmarks can go in the order they come up.
        return kind == "episode" ? all.sorted { $0.time < $1.time } : all
    }

    var body: some View {
        List {
            if let spot {
                Section("Bookmark this place") {
                    TextField("Note (if you like)", text: $note)
                    Button { add(spot) } label: {
                        Label("Save bookmark at " + clockText(spot.time), systemImage: "bookmark.fill")
                    }
                }
            }
            Section("Bookmarks") {
                if marks.isEmpty {
                    Text(place == nil ? "Play the \(kind) to add a bookmark." : "No bookmarks yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(marks) { row($0) }
            }
        }
        .onAppear { if spot == nil { spot = place } }
        .alert("Edit note", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Note", text: $newNote)
            Button("Save") {
                if let editing { listening.setNote(newNote.trimmingCharacters(in: .whitespacesAndNewlines), of: editing.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func row(_ mark: Bookmark) -> some View {
        Button { open(mark) } label: {
            VStack(alignment: .leading, spacing: 3) {
                if !mark.note.isEmpty { Text(mark.note).font(.body.weight(.medium)) }
                Text(kind == "episode" ? clockText(mark.time) : mark.trackTitle + " · " + clockText(mark.time))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(mark.created.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("Delete", role: .destructive) { listening.removeBookmark(mark.id) }
            Button("Edit note") {
                newNote = mark.note
                editing = mark
            }
            .tint(Color.brand)
        }
    }

    private func add(_ place: BookmarksView.Spot) {
        listening.add(Bookmark(bookID: bookID, trackID: place.trackID, trackTitle: place.title, time: place.time,
                               note: note.trimmingCharacters(in: .whitespacesAndNewlines)))
        note = ""
        spot = self.place
        added()
    }
}

struct SaveSongButton: View {
    let song: RadioSong
    let station: String
    @EnvironmentObject private var listening: ListeningStore

    var body: some View {
        let isSaved = listening.isSaved(song)
        Button { listening.toggle(song, station: station) } label: {
            Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                .foregroundStyle(isSaved ? Color.brand : Color.secondary)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Find later")
        .accessibilityValue(isSaved ? "Saved" : "Not saved")
    }
}

/// Songs kept from the radio.
struct SavedSongsView: View {
    @EnvironmentObject private var listening: ListeningStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                ForEach(listening.saved.songs) { song in
                    Menu {
                        Button { search("https://www.youtube.com/results", "search_query", song) } label: {
                            Label("Look on YouTube", systemImage: "play.rectangle")
                        }
                        Button { search("https://music.apple.com/search", "term", song) } label: {
                            Label("Look in Apple Music", systemImage: "music.note")
                        }
                        Button { UIPasteboard.general.string = song.name } label: {
                            Label("Copy song name", systemImage: "doc.on.doc")
                        }
                    } label: {
                        row(song)
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Delete", role: .destructive) { listening.removeSong(song.id) }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if listening.saved.songs.isEmpty {
                    ContentUnavailableView("Nothing saved yet", systemImage: "bookmark",
                                           description: Text("Tap the bookmark beside a song on the radio to keep it here."))
                }
            }
            .navigationTitle("Find later")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }

    private func row(_ song: SavedSong) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: song.image) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color(.secondarySystemBackground)
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).foregroundStyle(Color.primary).lineLimit(1)
                Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Text(song.station + " · " + song.saved.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func search(_ address: String, _ field: String, _ song: SavedSong) {
        var components = URLComponents(string: address)
        components?.queryItems = [URLQueryItem(name: field, value: song.artist + " " + song.title)]
        if let url = components?.url { openURL(url) }
    }
}
