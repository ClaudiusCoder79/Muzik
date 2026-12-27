import SwiftUI

/// The identity of a smart playlist, so it can't be mixed up with an ordinary one.
struct RuleListID: Hashable { let id: UUID }

/// One smart playlist and the songs that fit it now.
struct RuleListView: View {
    let id: UUID

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningStore
    @EnvironmentObject private var rules: RuleStore
    @Environment(\.dismiss) private var dismiss
    @State private var isEditing = false
    @State private var confirmDelete = false
    @State private var songs: [Track] = []

    var body: some View {
        List {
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
            .disabled(songs.isEmpty)
            .listRowSeparator(.hidden)
            Text(songs.isEmpty ? "No songs fit the rules right now." : songCount(songs.count))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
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
        .navigationTitle(rules.list(id)?.name ?? "")
        .onAppear { refresh() }
        .onChange(of: rules.list(id)) { refresh() }
        .onChange(of: library.allSongs) { refresh() }
        .onChange(of: listening.saved.plays) { refresh() }
        .onChange(of: listening.saved.favourites) { refresh() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { isEditing = true } label: { Label("Change rules", systemImage: "slider.horizontal.3") }
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete smart playlist", systemImage: "trash")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $isEditing) { RuleEditor(start: rules.list(id) ?? RuleList()) }
        .confirmationDialog("Delete this smart playlist?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete smart playlist", role: .destructive) {
                rules.delete(id)
                dismiss()
            }
        } message: {
            Text("The songs stay in your library.")
        }
    }

    private func refresh() {
        songs = rules.list(id)?.songs(from: library.allSongs, plays: listening.saved.plays,
                              favourites: Set(listening.saved.favourites)) ?? []
    }
}

private func songCount(_ count: Int) -> String { count == 1 ? "1 song" : "\(count) songs" }

/// Makes a smart playlist, or changes one.
struct RuleEditor: View {
    let start: RuleList

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: ListeningStore
    @EnvironmentObject private var rules: RuleStore
    @Environment(\.dismiss) private var dismiss
    @State private var list: RuleList
    @State private var genres: [String] = []
    @State private var artists: [String] = []

    init(start: RuleList) {
        self.start = start
        _list = State(initialValue: start)
    }

    private static let ages: [(name: String, days: Int)] = [
        ("1 week", 7), ("1 month", 30), ("3 months", 90), ("6 months", 180), ("1 year", 365)
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Name, for example Forgotten rock", text: $list.name) }
                Section {
                    choice("Genre", genres, $list.genres)
                    choice("Artist", artists, $list.artists)
                    Toggle("Only favourites", isOn: $list.onlyFavourites)
                } header: {
                    Text("Which songs")
                } footer: {
                    Text("A song's genre comes from its tags. To add or change one, press and hold the song and tap Edit info.")
                }
                Section("When") {
                    Toggle("Never played", isOn: $list.onlyNeverPlayed)
                    if !list.onlyNeverPlayed { agePicker("Not played for", "Any time", $list.notPlayedDays) }
                    agePicker("Added in the last", "Any time", $list.addedDays)
                }
                Section("Show") {
                    Picker("Order", selection: $list.order) {
                        ForEach(RuleList.Order.allCases) { Text($0.name).tag($0) }
                    }
                    Picker("Songs", selection: $list.limit) {
                        Text("All").tag(Int?.none)
                        ForEach([25, 50, 100, 200], id: \.self) { Text("First \($0)").tag(Int?.some($0)) }
                    }
                }
                Section { Text(matches).foregroundStyle(.secondary) }
            }
            .onAppear {
                genres = names(library.allSongs.flatMap { splitGenres($0.genre) })
                artists = names(library.allSongs.map(\.artist))
            }
            .navigationTitle("Smart playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
            }
        }
    }

    private var matches: String {
        let count = list.songs(from: library.allSongs, plays: listening.saved.plays,
                               favourites: Set(listening.saved.favourites)).count
        return count == 0 ? "No songs fit right now." : songCount(count) + " right now. The list keeps itself up to date."
    }

    private func choice(_ title: String, _ all: [String], _ chosen: Binding<[String]>) -> some View {
        NavigationLink {
            NamePicker(title: title, all: all, chosen: chosen)
        } label: {
            LabeledContent(title, value: chosen.wrappedValue.isEmpty ? "Any" : chosen.wrappedValue.joined(separator: ", "))
                .lineLimit(1)
        }
    }

    private func agePicker(_ title: String, _ none: String, _ days: Binding<Int?>) -> some View {
        Picker(title, selection: days) {
            Text(none).tag(Int?.none)
            ForEach(Self.ages, id: \.days) { Text($0.name).tag(Int?.some($0.days)) }
        }
    }

    /// Each name once, however it's written.
    private func names(_ all: [String]) -> [String] {
        var seen = Set<String>()
        return all.filter { !$0.isEmpty && seen.insert(plainName($0)).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func save() {
        list.name = list.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if list.name.isEmpty { list.name = "Smart playlist" }
        rules.put(list)
        dismiss()
    }
}

/// Choose several names from a long list.
private struct NamePicker: View {
    let title: String
    let all: [String]
    @Binding var chosen: [String]
    @State private var search = ""

    var body: some View {
        List {
            if all.isEmpty {
                Text("Your songs don't have any yet.").foregroundStyle(.secondary)
            } else if !chosen.isEmpty {
                Button("Any") { chosen = [] }
            }
            ForEach(all.filter { search.isEmpty || $0.localizedStandardContains(search) }, id: \.self) { name in
                Button { toggle(name) } label: {
                    HStack {
                        Text(name).foregroundStyle(Color.primary)
                        Spacer()
                        if chosen.contains(name) { Image(systemName: "checkmark").foregroundStyle(Color.brand) }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(chosen.contains(name) ? .isSelected : [])
            }
        }
        .searchable(text: $search)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ name: String) {
        if chosen.contains(name) { chosen.removeAll { $0 == name } } else { chosen.append(name) }
    }
}
