import SwiftUI
import OYKCore

/// Your own genres: one group per song. OYK suggests, you decide.
struct GroupsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let set = model.state.groupSet, !set.groups.isEmpty || set.name == StarterSets.empty.name {
            GroupsEditor(set: set)
        } else {
            StarterPicker()
        }
    }
}

/// First time: pick a starting set of groups.
struct StarterPicker: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Group your music").font(.system(size: 26, weight: .bold, design: .rounded))
                    Text("Your own genres, like crates: every song goes in one group. Pick a starting set — you can rename, add and remove groups at any time.")
                        .font(.title3).foregroundStyle(.secondary)
                }
                ForEach(StarterSets.all, id: \.name) { set in
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(set.name).font(.headline)
                            if set.groups.isEmpty {
                                Text("Make your own groups from scratch.").font(.callout).foregroundStyle(.secondary)
                            } else {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 6, alignment: .leading)],
                                          alignment: .leading, spacing: 6) {
                                    ForEach(set.groups, id: \.self) { g in
                                        Text(g).font(.callout).lineLimit(1).fixedSize()
                                            .padding(.horizontal, 8).padding(.vertical, 3)
                                            .background(Color.oykOrange.opacity(0.14), in: Capsule())
                                    }
                                }
                            }
                        }
                        Spacer()
                        Button("Use this") { model.chooseGroupSet(set) }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(16)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(36)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Groups")
    }
}

struct GroupsEditor: View {
    @EnvironmentObject var model: AppModel
    let set: GroupSet
    /// nil = Unsorted
    @State private var selectedGroup: String? = nil
    @State private var selection = Set<String>()
    @State private var newGroup = ""
    @State private var renaming: String?
    @State private var renameText = ""
    @State private var search = ""
    /// Cached list for the table — recomputed when something changes, not on every redraw.
    @State private var visible: [SongRow] = []

    var body: some View {
        let groups = model.state.songGroups
        let counts = Dictionary(grouping: groups.values, by: { $0 }).mapValues(\.count)
        let unsortedCount = model.stats.ungrouped
        let suggestions = model.groupSuggestions

        HSplitView {
            // Groups column
            VStack(spacing: 0) {
                List(selection: Binding<String?>(get: { selectedGroup ?? GroupSet.unsorted },
                                                 set: { v in selectedGroup = (v == nil || v == GroupSet.unsorted) ? nil : v })) {
                    HStack {
                        Label("Unsorted", systemImage: "tray")
                        Spacer()
                        Text("\(unsortedCount)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .tag(GroupSet.unsorted)
                    Section("Your groups") {
                        ForEach(set.groups, id: \.self) { g in
                            HStack {
                                Text(g).lineLimit(1)
                                Spacer()
                                Text("\(counts[g] ?? 0)").monospacedDigit().foregroundStyle(.secondary)
                            }
                            .tag(g)
                            .dropDestination(for: String.self) { ids, _ in model.setGroup(ids, to: g); return true }
                            .contextMenu {
                                Button("Rename…") { renameText = g; renaming = g }
                                Button("Delete group", role: .destructive) {
                                    if selectedGroup == g { selectedGroup = nil }
                                    model.deleteGroup(g)
                                }
                            }
                        }
                        .onMove { model.moveGroups(from: $0, to: $1) }
                    }
                }
                HStack {
                    TextField("New group", text: $newGroup)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.addGroup(newGroup); newGroup = "" }
                    Button { model.addGroup(newGroup); newGroup = "" } label: { Image(systemName: "plus") }
                        .disabled(newGroup.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(10)
            }
            .frame(minWidth: 200, idealWidth: 230, maxWidth: 300)

            // Songs
            VStack(spacing: 0) {
                header(unsorted: unsortedCount, suggestionCount: suggestions.count)
                Divider()
                GroupSongTable(rows: visible, suggestions: suggestions, groups: set.groups,
                               selection: $selection)
            }
        }
        .searchable(text: $search, prompt: "Artist or title")
        .onAppear { visible = rows(groups: model.state.songGroups) }
        .onChange(of: model.rowsRevision) { visible = rows(groups: model.state.songGroups) }
        .onChange(of: selectedGroup) { visible = rows(groups: model.state.songGroups) }
        .task(id: search) {
            try? await Task.sleep(nanoseconds: 180_000_000)
            if !Task.isCancelled { visible = rows(groups: model.state.songGroups) }
        }
        .alert("Rename group", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let old = renaming {
                    model.renameGroup(old, to: renameText)
                    if selectedGroup == old { selectedGroup = renameText }
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .navigationTitle("Groups")
        .navigationSubtitle(set.name)
    }

    func rows(groups: [String: String]) -> [SongRow] {
        var r = model.rows.filter { row in
            if let g = selectedGroup { return groups[row.id] == g }
            return groups[row.id] == nil
        }
        if !search.isEmpty {
            r = r.filter { $0.artist.localizedCaseInsensitiveContains(search) || $0.title.localizedCaseInsensitiveContains(search) }
        }
        // Unsorted: songs with a suggestion first, grouped by suggestion.
        if selectedGroup == nil {
            let s = model.groupSuggestions
            // Pre-compute sort keys once instead of comparing localized strings n·log n times.
            let keyed = r.map { (row: $0, group: s[$0.id]?.group ?? "~", artist: $0.artist.lowercased()) }
            r = keyed.sorted { $0.group == $1.group ? $0.artist < $1.artist : $0.group < $1.group }.map { $0.row }
        } else {
            let keyed = r.map { (row: $0, artist: $0.artist.lowercased()) }
            r = keyed.sorted { $0.artist < $1.artist }.map { $0.row }
        }
        return r
    }

    @ViewBuilder
    func header(unsorted: Int, suggestionCount: Int) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(selectedGroup ?? "Unsorted").font(.system(size: 20, weight: .bold, design: .rounded))
                Text(selectedGroup == nil
                     ? "\(unsorted) songs without a group · OYK has a suggestion for \(suggestionCount)"
                     : "Drag songs onto a group on the left, or right-click › Set group.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if model.state.structureOutdated {
                Button { model.prepareReorganise() } label: { Label("Reorganise folders", systemImage: "arrow.triangle.2.circlepath") }
                    .help("Your folder structure uses groups — move files into their new group folders")
                    .disabled(model.busy)
            }
            if model.lookingUpArtists {
                Button("Stop lookup") { model.stopArtistLookup() }
            } else {
                Button { model.lookUpArtistsOnline() } label: { Label("Look up artists online", systemImage: "globe") }
                    .help("Asks MusicBrainz how artists without a suggestion are tagged (about 1 artist per second)")
                    .disabled(model.busy)
            }
            Button("Accept all suggestions (\(suggestionCount))") { model.acceptGroupSuggestions() }
                .buttonStyle(.borderedProminent)
                .disabled(suggestionCount == 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }
}

struct GroupSongTable: View {
    @EnvironmentObject var model: AppModel
    let rows: [SongRow]
    let suggestions: [String: GroupSuggestion]
    let groups: [String]
    @Binding var selection: Set<String>

    var body: some View {
        Table(of: SongRow.self, selection: $selection) {
            TableColumn("Title") { Text($0.title).lineLimit(1) }
            TableColumn("Artist") { Text($0.artist).lineLimit(1) }
            TableColumn("Group") { row in
                Menu(row.group.isEmpty ? "—" : row.group) {
                    ForEach(groups, id: \.self) { g in Button(g) { model.setGroup([row.id], to: g) } }
                    Divider()
                    Button("No group") { model.setGroup([row.id], to: nil) }
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            .width(min: 110, ideal: 150)
            TableColumn("Suggestion") { row in
                if let s = suggestions[row.id] {
                    HStack(spacing: 6) {
                        Button { model.setGroup([row.id], to: s.group) } label: {
                            Label(s.group, systemImage: "checkmark.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Accept")
                        Text(s.reason).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .width(min: 180, ideal: 300)
        } rows: {
            ForEach(rows) { row in TableRow(row).draggable(row.id) }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            SetGroupMenu(songIDs: Array(ids))
            let withSuggestion = ids.filter { suggestions[$0] != nil }
            if !withSuggestion.isEmpty {
                Button("Accept \(withSuggestion.count) suggestion\(withSuggestion.count == 1 ? "" : "s")") {
                    model.acceptGroupSuggestions(Array(withSuggestion))
                }
            }
        }
    }
}
