import SwiftUI
import AppKit
import OYKCore

struct SongRow: Identifiable, Hashable {
    let id: String
    let artist: String
    let title: String
    let genre: String
    let formats: [AudioFormat]
    let flagged: Bool
    let inBest: Bool
    let inMP3: Bool
    let added: Date
    let duration: Double
    let group: String

    init(_ song: Song, state: LibraryState) {
        id = song.id
        artist = song.displayArtist
        let variant = song.tracks.lazy.compactMap { state.variants[$0.path] }.first
        title = variant.map { song.displayTitle.localizedCaseInsensitiveContains($0) ? song.displayTitle : "\(song.displayTitle) (\($0))" } ?? song.displayTitle
        genre = song.genre ?? ""
        formats = song.formats
        // Only flag what still needs a decision (same rule as the Duplicates screen).
        if let c = state.checks[song.id] {
            flagged = c.verdict == .uncertain && !c.resolvedByUser
        } else {
            flagged = song.hasSameFormatDuplicates
        }
        inBest = state.bestPath[song.id] != nil
        inMP3 = state.mp3Path[song.id] != nil
        added = state.dateAdded[song.id] ?? song.earliestFileDate
        duration = song.best.duration ?? 0
        group = state.songGroups[song.id] ?? ""
    }
}

struct LibraryView: View {
    enum Mode { case all, recent }
    let mode: Mode

    @EnvironmentObject var model: AppModel
    @State private var search = ""
    @State private var selection = Set<String>()
    @State private var sortOrder = [KeyPathComparator(\SongRow.added, order: .reverse)]
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", noGroup = "No group", missingMP3 = "No MP3 yet", notFiled = "Not in libraries"
        var id: String { rawValue }
    }

    /// Filtered + sorted rows, recomputed only when something they depend on changes —
    /// not on every redraw (that made sorting 4,000+ songs feel stuck).
    @State private var visible: [SongRow] = []

    func recompute() {
        var r = model.rows
        if mode == .recent {
            let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? .distantPast
            r = r.filter { $0.added >= cutoff }
        }
        switch filter {
        case .all: break
        case .noGroup: r = r.filter { $0.group.isEmpty }
        case .missingMP3: r = model.mp3Enabled ? r.filter { !$0.formats.contains(.mp3) && !$0.inMP3 } : r
        case .notFiled: r = r.filter { !$0.inBest }
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            r = r.filter { $0.artist.localizedCaseInsensitiveContains(q)
                || $0.title.localizedCaseInsensitiveContains(q)
                || $0.genre.localizedCaseInsensitiveContains(q)
                || $0.group.localizedCaseInsensitiveContains(q) }
        }
        visible = r.sorted(using: sortOrder)
    }

    var body: some View {
        Group {
            if model.songs.isEmpty {
                GettingStarted()
            } else {
                let rows = visible
                VStack(spacing: 0) {
                    if mode == .all { OverviewHeader() }
                    HStack {
                        Picker("Show", selection: $filter) {
                            ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        Spacer()
                        Text(selection.isEmpty ? "\(rows.count) songs" : "\(selection.count) selected — drag onto a playlist")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    SongTable(rows: rows, selection: $selection, sortOrder: $sortOrder)
                }
            }
        }
        .searchable(text: $search, prompt: "Artist, title, genre or group")
        .onAppear { recompute() }
        .onChange(of: model.rowsRevision) { recompute() }
        .onChange(of: sortOrder) { recompute() }
        .onChange(of: filter) { recompute() }
        .task(id: search) {
            // Wait until typing pauses before filtering 4,000+ songs.
            try? await Task.sleep(nanoseconds: 180_000_000)
            if !Task.isCancelled { recompute() }
        }
        .toolbar {
            ToolbarItem {
                Button { model.scanSources() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                    .labelStyle(.titleAndIcon)
                    .help("Read your source folders again")
                    .disabled(model.busy || model.sources.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.preparePlan(for: model.songs, isBatch: false)
                } label: { Label("Build libraries", systemImage: "square.stack.3d.up.fill") }
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(.borderedProminent)
                    .help(model.roots == nil ? "Choose the \(model.librariesName) in Setup first"
                                             : (model.mp3Enabled ? "Copy/convert everything into your Best and MP3 libraries — you review first"
                                                                 : "Copy/convert everything into your Best library — you review first"))
                    .disabled(model.busy || model.songs.isEmpty || model.roots == nil)
            }
        }
        .navigationTitle(mode == .all ? "All songs" : "Recently added")
        .navigationSubtitle(mode == .recent ? "Last 30 days" : "")
    }
}

/// The song table used by the library and playlists. Rows can be dragged onto a playlist.
struct SongTable: View {
    @EnvironmentObject var model: AppModel
    let rows: [SongRow]
    @Binding var selection: Set<String>
    @Binding var sortOrder: [KeyPathComparator<SongRow>]
    var playlistID: UUID? = nil
    /// Which file a drag to another app (Serato, rekordbox, Finder) carries.
    var dragVersion: ExportVersion = .best

    var body: some View {
        Table(of: SongRow.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Title", value: \.title) { row in
                HStack(spacing: 6) {
                    Text(row.title).lineLimit(1)
                    if row.flagged {
                        Image(systemName: "exclamationmark.triangle.fill").font(.caption)
                            .foregroundStyle(.orange).help("Same-format duplicates — see Duplicates")
                    }
                }
            }
            TableColumn("Artist", value: \.artist) { Text($0.artist).lineLimit(1) }
            TableColumn("Group", value: \.group) { row in
                if row.group.isEmpty {
                    Text(row.genre.isEmpty ? "—" : row.genre).foregroundStyle(.tertiary).lineLimit(1)
                        .help("No group yet — file genre shown in grey")
                } else {
                    Text(row.group).lineLimit(1)
                }
            }
            .width(min: 70, ideal: 120)
            TableColumn("Time", value: \.duration) { row in
                Text(row.duration > 0 ? String(format: "%d:%02d", Int(row.duration) / 60, Int(row.duration) % 60) : "")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 44, ideal: 50, max: 60)
            TableColumn("Formats") { row in
                HStack(spacing: 4) {
                    ForEach(row.formats, id: \.self) { f in
                        FormatChip(label: f.label, warning: !f.isDJReady, color: f.chipColor)
                    }
                }
            }
            .width(min: 90, ideal: 120)
            TableColumn("Filed") { row in
                HStack(spacing: 5) {
                    Circle().fill(row.inBest ? Color.oykOrange : Color.secondary.opacity(0.25)).frame(width: 8, height: 8)
                        .help(row.inBest ? "In your Best library" : "Not in Best library yet")
                    if model.mp3Enabled {
                        Circle().fill(row.inMP3 ? Color.oykTeal : Color.secondary.opacity(0.25)).frame(width: 8, height: 8)
                            .help(row.inMP3 ? "In your MP3 library" : "Not in MP3 library yet")
                    }
                }
            }
            .width(min: 40, ideal: 44, max: 50)
            TableColumn("Added", value: \.added) { row in
                Text(row.added, format: .dateTime.day().month(.abbreviated).year()).foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 96)
        } rows: {
            ForEach(rows) { row in
                // Carries the song (for OYK's own playlists) and its file (for Serato, rekordbox, Finder).
                TableRow(row).itemProvider { model.dragProvider(for: row.id, version: dragVersion) }
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            AddToPlaylistMenu(songIDs: Array(ids))
            SetGroupMenu(songIDs: Array(ids))
            if let pid = playlistID {
                Divider()
                Button("Remove from this playlist") { model.removeFromPlaylist(pid, songIDs: ids) }
            }
            Divider()
            Button("Show in Finder") {
                let urls = ids.compactMap { model.songByID[$0]?.best.url }
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            }
        }
    }
}

struct SetGroupMenu: View {
    @EnvironmentObject var model: AppModel
    let songIDs: [String]
    var body: some View {
        if let set = model.state.groupSet, !set.groups.isEmpty {
            Menu("Set group") {
                ForEach(set.groups, id: \.self) { g in
                    Button(g) { model.setGroup(songIDs, to: g) }
                }
                Divider()
                Button("No group") { model.setGroup(songIDs, to: nil) }
            }
        }
    }
}

struct AddToPlaylistMenu: View {
    @EnvironmentObject var model: AppModel
    let songIDs: [String]
    var body: some View {
        Menu("Add to playlist") {
            ForEach(model.state.playlists) { p in
                Button(p.name) { model.addToPlaylist(songIDs, playlistID: p.id) }
            }
            if !model.state.playlists.isEmpty { Divider() }
            Button("New playlist with \(songIDs.count == 1 ? "this song" : "\(songIDs.count) songs")") {
                model.destination = .playlist(model.addToPlaylist(songIDs, playlistID: nil))
            }
        }
    }
}

/// Library overview: next step, big numbers, formats.
struct OverviewHeader: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let stats = model.stats
        let songCount = model.rows.count
        VStack(alignment: .leading, spacing: 10) {
            NextStepBanner()
            HStack(spacing: 10) {
                StatCard(value: songCount, label: "Songs", detail: "\(stats.files) files", color: .primary)
                StatCard(value: stats.inBest, label: "In Best", detail: progressText(stats.inBest, songCount), color: .oykOrange)
                if model.mp3Enabled {
                    StatCard(value: stats.inMP3, label: "In MP3", detail: progressText(stats.inMP3, songCount), color: .oykTeal)
                }
                Button { model.destination = .duplicates } label: {
                    StatCard(value: model.flaggedSongs.count, label: "To review", detail: "duplicates ›",
                             color: model.flaggedSongs.isEmpty ? .secondary : .orange)
                }.buttonStyle(.plain).help("Open Duplicates")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("Files by format").font(.caption).foregroundStyle(.secondary)
                    ForEach(stats.formats) { entry in
                        FormatChip(label: "\(entry.format.label)  \(entry.count)", warning: !entry.format.isDJReady, color: entry.format.chipColor)
                    }
                    if stats.formats.contains(where: { !$0.format.isDJReady }) {
                        Text("OGG/WMA don't play on CDJs — OYK converts them to MP3")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
    }

    func progressText(_ n: Int, _ total: Int) -> String {
        total == 0 ? "" : "\(Int(Double(n) / Double(total) * 100))% of library"
    }
}

/// Tells you what to do next, with the button to do it.
struct NextStepBanner: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let missing = model.stats.notBuilt
        if model.state.structureOutdated && !model.busy {
            banner(icon: "arrow.triangle.2.circlepath", title: "Your folder structure changed",
                   detail: "The library files still use the old structure. Reorganising only moves files — it takes seconds.") {
                Button("Reorganise…") { model.prepareReorganise() }.buttonStyle(.borderedProminent)
            }
        } else if model.roots == nil {
            banner(icon: "folder.badge.plus", title: model.mp3Enabled ? "Next: choose where your two libraries go" : "Next: choose where your library goes",
                   detail: model.mp3Enabled ? "Pick an empty folder for Best and one for MP3, e.g. on your music drive."
                                            : "Pick an empty folder for your library, e.g. on your music drive.") {
                Button("Choose folders…") { model.destination = .setup }.buttonStyle(.borderedProminent)
            }
        } else if !model.state.bestPath.isEmpty && !model.busy && model.roots != nil && !missing.isEmpty {
            banner(icon: "square.stack.3d.up.badge.automatic", title: "\(missing.count) song\(missing.count == 1 ? " isn't" : "s aren't") in your libraries yet",
                   detail: "New songs or versions since your last build. Only these are copied — the rest is skipped.") {
                Button("Build \(missing.count)…") {
                    let ids = Set(missing)
                    model.preparePlan(for: model.songs.filter { ids.contains($0.id) }, isBatch: false)
                }
                .buttonStyle(.borderedProminent)
            }
        } else if model.state.bestPath.isEmpty && !model.busy {
            banner(icon: "square.stack.3d.up.fill", title: model.mp3Enabled ? "Next: build your libraries" : "Next: build your library",
                   detail: "You'll see every file and where it goes before anything is copied.") {
                Button("Build libraries…") { model.preparePlan(for: model.songs, isBatch: false) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    func banner<B: View>(icon: String, title: String, detail: String, @ViewBuilder button: () -> B) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(Color.oykOrange).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 12)
            button()
        }
        .padding(12)
        .background(Color.oykOrange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.oykOrange.opacity(0.35)))
    }
}

struct StatCard: View {
    let value: Int
    let label: String
    let detail: String
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(value, format: .number).font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(12)
        .frame(minWidth: 96, maxWidth: .infinity, minHeight: 70, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct FormatCount: Identifiable {
    let format: AudioFormat
    let count: Int
    var id: AudioFormat { format }
}

struct FlowChips: View {
    let items: [FormatCount]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 4, alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(items) { item in
                FormatChip(label: "\(item.format.label) \(item.count)", warning: !item.format.isDJReady, color: item.format.chipColor)
            }
        }
    }
}

/// Shown until the first scan: what to do, in order.
struct GettingStarted: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Welcome to OYK").font(.system(size: 28, weight: .bold, design: .rounded))
                    Text("Organise Your Kollection — one library in best quality, with an optional MP3 copy.")
                        .font(.title3).foregroundStyle(.secondary)
                }
                Step(number: 1, title: "Add your music folders",
                     detail: model.sources.isEmpty ? "Where your music lives now. OYK only reads them." : model.sources.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "),
                     done: !model.sources.isEmpty) {
                    Button("Add folder…") { if let u = pickFolder(prompt: "Add") { model.sources.append(u.path) } }
                }
                Step(number: 2, title: model.mp3Enabled ? "Choose your two libraries" : "Choose your library",
                     detail: model.roots != nil ? (model.mp3Enabled ? "Best and MP3 folders set" : "Best folder set")
                           : (model.mp3Enabled ? "Empty folders for the Best and MP3 versions — e.g. on your music drive."
                                               : "An empty folder for your library — e.g. on your music drive."),
                     done: model.roots != nil) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Button("Best…") { if let u = pickFolder(prompt: "Use for Best") { model.setRoot(.best, u) } }
                            if model.mp3Enabled {
                                Button("MP3…") { if let u = pickFolder(prompt: "Use for MP3") { model.setRoot(.mp3, u) } }
                            }
                        }
                        Toggle("Also make an MP3 copy of every song", isOn: Binding(get: { model.mp3Enabled },
                                                                                    set: { model.setMP3Enabled($0) }))
                            .toggleStyle(.checkbox).font(.callout)
                            .help("For decks or players that can't play FLAC or AIFF. You can change this later in Setup.")
                    }
                }
                Step(number: 3, title: "Scan", detail: "Reads tags and finds duplicates. Takes a few minutes for thousands of tracks.",
                     done: false) {
                    Button("Scan now") { model.scanSources() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.sources.isEmpty || model.busy)
                }
            }
            .padding(40)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

struct Step<Actions: View>: View {
    let number: Int
    let title: String
    let detail: String
    let done: Bool
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(done ? Color.oykOrange : Color.secondary.opacity(0.18)).frame(width: 30, height: 30)
                if done { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white) }
                else { Text("\(number)").font(.system(size: 14, weight: .semibold, design: .rounded)) }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                actions()
            }
            Spacer()
        }
        .padding(16)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }
}
