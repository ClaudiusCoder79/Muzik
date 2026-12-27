import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Edits one song or one file of a book.
struct TrackEditor: View {
    let track: Track

    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var albumArtist = ""
    @State private var trackNumber = ""
    @State private var discNumber = ""
    @State private var genre = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    field("Title", $title)
                    field("Artist", $artist)
                    field("Album", $album)
                    field("Album artist", $albumArtist)
                    if !track.isBook { field("Genre", $genre) }
                    field("Track", $trackNumber).keyboardType(.numberPad)
                    field("Disc", $discNumber).keyboardType(.numberPad)
                } footer: {
                    Text("Changes are kept in Muzik. The file itself isn't changed.")
                }
                Section {
                    Button("Go back to the file's own tags", role: .destructive) {
                        library.edit([track.id]) { edit in
                            let artwork = edit.artwork
                            edit = TrackEdit()
                            edit.artwork = artwork
                        }
                        dismiss()
                    }
                }
            }
            .navigationTitle("Edit info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
            }
            .onAppear(perform: fill)
        }
    }

    private func field(_ name: String, _ text: Binding<String>) -> some View {
        LabeledContent(name) {
            TextField(name, text: text).multilineTextAlignment(.trailing)
        }
    }

    private func fill() {
        title = track.title
        artist = track.artist
        album = track.album
        albumArtist = track.albumArtist
        trackNumber = track.trackNumber > 0 ? String(track.trackNumber) : ""
        discNumber = track.discNumber > 0 ? String(track.discNumber) : ""
        genre = track.genre ?? ""
    }

    private func save() {
        guard let file = library.original(track.id) else {
            dismiss()
            return
        }
        /// Only remember what differs from the file.
        func changed(_ new: String, _ old: String) -> String? {
            let value = new.trimmingCharacters(in: .whitespacesAndNewlines)
            return value == old ? nil : value
        }
        func changed(_ new: String, _ old: Int) -> Int? {
            let value = Int(new) ?? 0
            return value == old ? nil : value
        }
        library.edit([track.id]) { edit in
            edit.title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : changed(title, file.title)
            edit.artist = changed(artist, file.artist)
            edit.album = changed(album, file.album)
            edit.albumArtist = changed(albumArtist, file.albumArtist)
            edit.trackNumber = changed(trackNumber, file.trackNumber)
            edit.discNumber = changed(discNumber, file.discNumber)
            if !track.isBook { edit.genre = changed(genre, file.genre ?? "") }
        }
        dismiss()
    }
}

/// Edits the name and artist of a whole album or book.
struct GroupEditor: View {
    let group: MediaGroup

    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var genre = ""

    /// The genre all the songs share, or nothing if they differ.
    private var sharedGenre: String {
        let all = Set(group.tracks.map { $0.genre ?? "" })
        return all.count == 1 ? (all.first ?? "") : ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title)
                    TextField(group.isBook ? "Author" : "Album artist", text: $artist)
                    if !group.isBook { TextField("Genre", text: $genre) }
                } footer: {
                    Text("This changes all \(group.tracks.count) file(s) in Muzik. The files themselves aren't changed.")
                }
            }
            .navigationTitle(group.isBook ? "Edit book" : "Edit album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                title = group.title
                artist = group.artist
                genre = sharedGenre
            }
        }
    }

    private func save() {
        let newGenre = genre.trimmingCharacters(in: .whitespacesAndNewlines)
        let genreChanged = !group.isBook && newGenre != sharedGenre
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let newArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        // If every song has the same artist, change that too.
        let hasOneArtist = Set(group.tracks.map(\.artist)).count == 1
        // Also fills in the album artist on songs where it was missing.
        let artistChanged = newArtist != group.artist
        let isMixed = Set(group.tracks.map(\.albumArtist)).count > 1
        library.edit(group.tracks.map(\.id)) { edit in
            if newTitle != group.title { edit.album = newTitle }
            if genreChanged { edit.genre = newGenre }
            if artistChanged || isMixed {
                edit.albumArtist = newArtist
                if hasOneArtist, artistChanged { edit.artist = newArtist }
            }
        }
        dismiss()
    }
}

/// Pick a cover from the internet or from Photos.
struct ArtworkChooser: View {
    let group: MediaGroup

    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var results: [CoverCandidate] = []
    @State private var message: String?
    @State private var isBusy = false
    @State private var photo: PhotosPickerItem?
    @State private var isChoosingFile = false

    private let columns = [GridItem(.adaptive(minimum: 130), spacing: 14, alignment: .top)]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { paste() } label: {
                        Label("Paste cover", systemImage: "doc.on.clipboard")
                    }
                    .disabled(isBusy)
                    if let page = imageSearchPage {
                        Link(destination: page) {
                            Label("Find a cover in Safari", systemImage: "safari")
                        }
                    }
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button { isChoosingFile = true } label: {
                        Label("Choose from Files", systemImage: "folder")
                    }
                    .disabled(isBusy)
                    .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.image]) { useFile($0) }
                    Button("Use the file's own artwork") {
                        library.edit(group.tracks.map(\.id)) { $0.artwork = nil }
                        dismiss()
                    }
                } footer: {
                    Text("In Safari, press and hold a cover and tap Copy. Then come back and tap Paste cover.")
                }
                Section("Search online") {
                    TextField("Title", text: $title)
                    TextField(group.isBook ? "Author" : "Artist", text: $artist)
                    Button("Search") { search() }
                        .disabled(isBusy || title.isEmpty)
                }
                if isBusy { ProgressView().frame(maxWidth: .infinity) }
                if let message { Text(message).foregroundStyle(.secondary) }
                if !results.isEmpty {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(results) { item in
                            Button { use(item) } label: { tile(item) }
                                .buttonStyle(.plain)
                                .disabled(isBusy)
                        }
                    }
                }
            }
            .navigationTitle("Artwork")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear {
                title = group.title
                artist = group.artist == "Various artists" ? "" : group.artist
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    isBusy = true
                    save(try? await item.loadTransferable(type: Data.self))
                }
            }
        }
    }

    private func tile(_ item: CoverCandidate) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            AsyncImage(url: item.thumbnail) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else if phase.error != nil {
                    Text("No cover").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 130)
            Text(item.title).font(.caption.weight(.semibold)).lineLimit(2)
            Text(item.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
    }

    /// A web picture search for this album or book.
    private var imageSearchPage: URL? {
        let text = [title, artist, group.isBook ? "audiobook" : "album"].filter { !$0.isEmpty }
        var components = URLComponents(string: "https://duckduckgo.com/")
        components?.queryItems = [
            URLQueryItem(name: "q", value: text.joined(separator: " ")),
            URLQueryItem(name: "iax", value: "images"),
            URLQueryItem(name: "ia", value: "images")
        ]
        return components?.url
    }

    /// Uses a copied picture, or downloads it if only its link was copied.
    private func paste() {
        message = nil
        let clipboard = UIPasteboard.general
        if let image = clipboard.image, let data = image.jpegData(compressionQuality: 0.95) {
            isBusy = true
            save(data)
        } else if let link = clipboard.url ?? copiedLink(clipboard.string) {
            isBusy = true
            Task { save(try? await ArtworkSearch.fetch(link)) }
        } else {
            message = "There's no picture to paste. In Safari, press and hold a cover and tap Copy."
        }
    }

    private func useFile(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        isBusy = true
        message = nil
        save(try? Data(contentsOf: url))
    }

    private func copiedLink(_ text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.lowercased().hasPrefix("https://") else { return nil }
        return URL(string: text)
    }

    private func search() {
        isBusy = true
        message = nil
        results = []
        Task {
            do {
                results = try await ArtworkSearch.search(group.isBook ? .book : .album, title: title, artist: artist)
                if results.isEmpty { message = "Nothing found. Try a shorter title, or leave the artist empty." }
            } catch {
                message = "Couldn't reach the artwork service. Check your connection and try again."
            }
            isBusy = false
        }
    }

    private func use(_ item: CoverCandidate) {
        isBusy = true
        message = nil
        Task {
            save(try? await ArtworkSearch.fetch(item.full))
        }
    }

    private func save(_ data: Data?) {
        Task {
            if let data, await library.setArtwork(data, for: group.tracks.map(\.id)) {
                dismiss()
            } else {
                message = "That picture couldn't be used. Try another one."
                isBusy = false
            }
        }
    }
}
