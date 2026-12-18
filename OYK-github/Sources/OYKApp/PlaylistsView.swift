import SwiftUI
import AppKit
import OYKCore

struct PlaylistDetail: View {
    @EnvironmentObject var model: AppModel
    let playlist: Playlist
    @State private var name = ""
    @State private var version: ExportVersion = .best
    @State private var selection = Set<String>()
    @State private var sortOrder: [KeyPathComparator<SongRow>] = []
    @FocusState private var editingName: Bool

    var body: some View {
        let rows = playlist.songIDs.compactMap { model.rowByID[$0] }
        let sorted = sortOrder.isEmpty ? rows : rows.sorted(using: sortOrder)
        let total = rows.reduce(0) { $0 + $1.duration }
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .center, spacing: 18) {
                RoundedRectangle(cornerRadius: 14)
                    .fill(LinearGradient(colors: [.oykOrange, Color(red: 0.55, green: 0.2, blue: 0.5)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 92, height: 92)
                    .overlay(Image(systemName: "music.note.list").font(.system(size: 34, weight: .medium)).foregroundStyle(.white.opacity(0.9)))
                VStack(alignment: .leading, spacing: 6) {
                    Text("PLAYLIST").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    TextField("Name", text: $name)
                        .textFieldStyle(.plain)
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .focused($editingName)
                        .onSubmit { model.renamePlaylist(playlist.id, to: name) }
                    Text("\(rows.count) songs · \(Self.duration(total))")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)

            // Export bar
            HStack(spacing: 10) {
                if model.mp3Enabled {
                    Picker("Version", selection: $version) {
                        Text("Best quality").tag(ExportVersion.best)
                        Text("MP3").tag(ExportVersion.mp3)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Text(version == .best ? "FLAC/AIFF where you have it — for CDJs and club systems" : "For players without FLAC — missing MP3s are made on export")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button { export(.serato) } label: { Label("Serato", systemImage: "square.and.arrow.up") }
                Button { export(.rekordbox) } label: { Label("rekordbox", systemImage: "square.and.arrow.up") }
                Menu {
                    Button("Playlist file (.m3u8)…") { export(.m3u) }
                    Button("Copy files to a folder or USB stick…") { export(.folder) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden).fixedSize()
            }
            .disabled(model.busy || rows.isEmpty)
            .padding(.horizontal, 20).padding(.bottom, 10)

            Divider()

            if rows.isEmpty {
                ContentUnavailableView("Empty playlist", systemImage: "music.note.list",
                                       description: Text("Drag songs from All songs onto this playlist in the sidebar, or right-click songs › Add to playlist."))
            } else {
                SongTable(rows: sorted, selection: $selection, sortOrder: $sortOrder, playlistID: playlist.id,
                          dragVersion: version)
                HStack {
                    Image(systemName: "hand.draw")
                    Text("Select songs (⌘A for all) and drag them into Serato, rekordbox or Finder — they get the \(version == .best ? "Best" : "MP3") files.")
                        .onAppear { if !model.mp3Enabled { version = .best } }
                        .onChange(of: model.mp3Enabled) { _, on in if !on { version = .best } }
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 20).padding(.vertical, 6)
            }
        }
        .onAppear { name = playlist.name; if playlist.songIDs.isEmpty { editingName = true } }
        .onChange(of: editingName) { if !editingName { model.renamePlaylist(playlist.id, to: name) } }
        .navigationTitle(playlist.name)
    }

    static func duration(_ seconds: Double) -> String {
        let m = Int(seconds) / 60
        return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
    }

    func export(_ target: AppModel.ExportTarget) {
        var destination: URL? = nil
        if target != .serato {
            guard let url = pickFolder(prompt: target == .folder ? "Copy here" : "Save here") else { return }
            destination = url
        }
        model.export(playlist, version: version, target: target, destination: destination)
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var template = ""

    var body: some View {
        Form {
            Section("Your music (sources)") {
                Text("Folders OYK reads from. They are never changed.").font(.callout).foregroundStyle(.secondary)
                ForEach(model.sources, id: \.self) { s in
                    HStack {
                        Text(s).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(role: .destructive) { model.sources.removeAll { $0 == s } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack {
                    Button("Add folder…") { if let u = pickFolder(prompt: "Add") { model.sources.append(u.path) } }
                    Button("Scan now") { model.scanSources() }.disabled(model.sources.isEmpty || model.busy)
                }
            }
            Section("Libraries") {
                rootRow("Best library", model.state.bestRoot, .best)
                Toggle("Also make an MP3 library", isOn: Binding(get: { model.mp3Enabled }, set: { model.setMP3Enabled($0) }))
                Text(model.mp3Enabled
                     ? "A 320 kbps MP3 copy of every song, in the same structure — for decks and players that can't play FLAC or AIFF."
                     : "Off: OYK only builds your Best library. MP3 files already made stay where they are.")
                    .font(.callout).foregroundStyle(.secondary)
                if model.mp3Enabled {
                    rootRow("MP3 library", model.state.mp3Root, .mp3)
                }
                Text(model.mp3Enabled
                     ? "Tip: put both on your music drive, e.g. “Best Library” and “MP3 Library”. Don't rename the drive afterwards — rekordbox and Serato store full paths."
                     : "Tip: put it on your music drive. Don't rename the drive afterwards — rekordbox and Serato store full paths.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Folder & file names") {
                Picker("Preset", selection: Binding(get: { model.state.rule.template },
                                                    set: { template = $0; model.setRule(NamingRule(template: $0)) })) {
                    ForEach(NamingRule.presets, id: \.self) { Text($0.name).tag($0.template) }
                    if !NamingRule.presets.contains(where: { $0.template == model.state.rule.template }) {
                        Text("Custom").tag(model.state.rule.template)
                    }
                }
                TextField("Rule", text: $template, onCommit: { model.setRule(NamingRule(template: template)) })
                    .font(.body.monospaced())
                Text("Tokens: {artist} {mainArtist} {title} {album} {genre} {group} {year}").font(.caption).foregroundStyle(.secondary)
                if let example = model.songs.first(where: { $0.best.tags.artist != nil }) {
                    Text("Example: " + NamingRule(template: template.isEmpty ? model.state.rule.template : template)
                        .relativePath(for: example, group: model.state.songGroups[example.id]) + "." + example.best.url.pathExtension)
                        .font(.caption.monospaced())
                }
                ReorganiseControls()
            }
            Section("Identify tracks (AcoustID)") {
                Text("OYK can look up a file's real title and mix name by its sound. Only a fingerprint is sent, never the audio. Get a free key at acoustid.org/new-application (name it OYK).")
                    .font(.callout).foregroundStyle(.secondary)
                TextField("AcoustID application key", text: Binding(get: { model.acoustIDKey }, set: { model.acoustIDKey = $0 }))
                    .font(.body.monospaced())
            }
            if model.tools == nil {
                Section("ffmpeg") {
                    Text("OYK needs ffmpeg to read tags and convert. Install it in Terminal with:  brew install ffmpeg").foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { template = model.state.rule.template }
        .navigationTitle("Setup")
    }

    func rootRow(_ title: String, _ path: String?, _ kind: LibraryKind) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title)
                Text(path ?? "Not set").font(.caption).foregroundStyle(path == nil ? Color.orange : Color.secondary)
            }
            Spacer()
            Button("Choose…") { if let u = pickFolder(prompt: "Use for \(title)") { model.setRoot(kind, u) } }
        }
    }
}

/// Shown under the naming rule: tells you when the files on disk use an older
/// structure, and moves them (no copying).
struct ReorganiseControls: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let built = !model.state.bestPath.isEmpty || !model.state.mp3Path.isEmpty
        if built {
            VStack(alignment: .leading, spacing: 8) {
                if model.state.structureOutdated {
                    Label("Your libraries still use the old structure.", systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(Color.oykOrange)
                }
                HStack {
                    Button {
                        model.prepareReorganise()
                    } label: { Label("Reorganise libraries…", systemImage: "folder.badge.gearshape") }
                        .buttonStyle(.borderedProminent)
                        .tint(model.state.structureOutdated ? Color.oykOrange : Color.secondary)
                        .disabled(model.busy)
                    if model.state.lastReorganise != nil {
                        Button("Undo last reorganise") { model.undoLastReorganise() }
                            .disabled(model.busy)
                    }
                }
                Text("Moves your library files into the structure above — on the same drive that's a rename, so it takes seconds. You'll see every move first. Serato crates are updated automatically.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
        }
    }
}

/// Review before moving anything.
struct ReorganiseReview: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let plan: ReorganisePlan

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reorganise libraries").font(.title2.weight(.semibold))
            Text("\(plan.moves.count) files move to the new structure, \(plan.unchanged) are already in place. Files are only moved — nothing is copied, converted or deleted, and you can undo this afterwards.")
                .foregroundStyle(.secondary)
            if !plan.missing.isEmpty {
                Label("\(plan.missing.count) library files weren't found and are skipped.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Table(plan.moves) {
                TableColumn("Library") { m in FormatChip(label: m.library == .best ? "BEST" : "MP3", color: m.library == .best ? .oykOrange : .oykTeal) }
                    .width(56)
                TableColumn("From") { m in Text(relative(m.from, m.library)).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary) }
                TableColumn("To") { m in Text(relative(m.to, m.library)).lineLimit(1).truncationMode(.head) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Afterwards in your DJ software").font(.headline)
                Text("Serato: OYK updates the crates on this drive for you. rekordbox: tracks will show as missing — remove them (File › Display All Missing Files) and import your playlists again with File › Export All Playlists for rekordbox in OYK.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.pendingReorganise = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Move \(plan.moves.count) files") { model.applyReorganise(); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 900, minHeight: 560)
    }

    func relative(_ path: String, _ lib: LibraryKind) -> String {
        let root = (lib == .best ? model.state.bestRoot : model.state.mp3Root) ?? ""
        return path.hasPrefix(root) ? String(path.dropFirst(root.count + 1)) : path
    }
}
