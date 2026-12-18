import SwiftUI
import AppKit
import OYKCore

/// Accent colours taken from the app icon.
extension Color {
    static let oykOrange = Color(red: 1.0, green: 0.54, blue: 0.24)   // "best" label
    static let oykTeal = Color(red: 0.27, green: 0.75, blue: 0.86)    // "MP3" label
}

@main
struct OYKApp: App {
    @StateObject private var model = AppModel()

    init() {
        // Needed when launched with `swift run` instead of as a bundled .app.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        WindowGroup("OYK") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1040, minHeight: 640)
                .tint(.oykOrange)
        }
        .commands {
            CommandGroup(replacing: .help) {
                Button("Copy Diagnostics") { model.copyToClipboard(model.diagnosticsText(), what: "Diagnostics") }
                    .keyboardShortcut("d", modifiers: [.command, .option])
            }
            CommandGroup(after: .newItem) {
                Button("New Playlist") { model.destination = .playlist(model.addToPlaylist([], playlistID: nil)) }
                    .keyboardShortcut("n", modifiers: [.command])
                Button("Add Batch…") { model.destination = .batch }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                Divider()
                Button("Export All Playlists for rekordbox…") {
                    if let url = pickFolder(prompt: "Save here") { model.exportAllPlaylistsForRekordbox(version: .best, to: url) }
                }
                Button("Export All Playlists for rekordbox (MP3)…") {
                    if let url = pickFolder(prompt: "Save here") { model.exportAllPlaylistsForRekordbox(version: .mp3, to: url) }
                }
                .disabled(!model.mp3Enabled)
            }
        }
        Settings {
            SettingsView().environmentObject(model).frame(width: 640, height: 560).tint(.oykOrange)
        }
    }
}

/// Everything the sidebar can show.
enum Destination: Hashable {
    case library, recent, duplicates, groups, batch, setup, issues
    case playlist(UUID)
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            VStack(spacing: 0) {
                Group {
                switch model.destination ?? .library {
                case .library: LibraryView(mode: .all)
                case .recent: LibraryView(mode: .recent)
                case .duplicates: DuplicatesView()
                case .groups: GroupsView()
                case .batch: BatchView()
                case .setup: SettingsView()
                case .issues: IssuesSheet(inline: true)
                case .playlist(let id):
                    if let p = model.state.playlists.first(where: { $0.id == id }) {
                        PlaylistDetail(playlist: p).id(id)
                    } else {
                        ContentUnavailableView("Playlist not found", systemImage: "music.note.list")
                    }
                }
                }
                .id(model.destination)
                StatusBar()
            }
        }
        .sheet(item: Binding(get: { model.pendingReorganise.map(ReorganiseBox.init) },
                             set: { if $0 == nil { model.pendingReorganise = nil } })) { box in
            ReorganiseReview(plan: box.plan).environmentObject(model).tint(.oykOrange)
        }
        .sheet(item: Binding(get: { model.pendingPlan.map(PlanBox.init) },
                             set: { if $0 == nil, model.pendingPlan != nil { model.cancelPendingPlan() } })) { box in
            PlanReviewView(plan: box.plan).environmentObject(model).tint(.oykOrange)
        }
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel
    @State private var renaming: Playlist?
    @State private var newName = ""
    @State private var dropTarget: UUID?

    var body: some View {
        List(selection: $model.destination) {
            Section("Library") {
                Label("All songs", systemImage: "music.note")
                    .badge(model.rows.count)
                    .tag(Destination.library)
                Label("Recently added", systemImage: "clock")
                    .tag(Destination.recent)
                Label("Duplicates", systemImage: "square.on.square")
                    .badge(model.flaggedSongs.count)
                    .tag(Destination.duplicates)
                Label("Groups", systemImage: "square.grid.2x2")
                    .badge(model.state.groupSet == nil ? 0 : model.stats.ungrouped)
                    .tag(Destination.groups)
            }

            Section("Playlists") {
                ForEach(model.state.playlists) { p in
                    Label(p.name, systemImage: "music.note.list")
                    .badge(p.songIDs.count)
                    .listRowBackground(dropTarget == p.id
                                       ? RoundedRectangle(cornerRadius: 6).fill(Color.oykOrange.opacity(0.25)) : nil)
                    .dropDestination(for: String.self) { ids, _ in
                        model.addToPlaylist(ids, playlistID: p.id)
                        return true
                    } isTargeted: { dropTarget = $0 ? p.id : (dropTarget == p.id ? nil : dropTarget) }
                    .contextMenu {
                        Button("Rename…") { newName = p.name; renaming = p }
                        Button("Delete", role: .destructive) {
                            if model.destination == .playlist(p.id) { model.destination = .library }
                            model.deletePlaylist(p.id)
                        }
                    }
                    .tag(Destination.playlist(p.id))
                }
                if model.state.playlists.isEmpty {
                    Text("Drag songs here, or import a Serato crate.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Tools") {
                Label("Add batch", systemImage: "tray.and.arrow.down").tag(Destination.batch)
                Label("Setup", systemImage: "gearshape").tag(Destination.setup)
                if !model.issues.isEmpty {
                    Label("Issues", systemImage: "exclamationmark.triangle")
                        .badge(model.issues.count)
                        .foregroundStyle(.orange)
                        .tag(Destination.issues)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 8) {
                Button {
                    model.destination = .playlist(model.addToPlaylist([], playlistID: nil))
                } label: { Label("New playlist", systemImage: "plus") }
                Spacer()
                Button {
                    if let url = pickFile(types: ["crate"], prompt: "Import crate") {
                        if let id = model.importSeratoCrate(url) { model.destination = .playlist(id) }
                    }
                } label: { Label("Import crate", systemImage: "square.and.arrow.down") }
                .help(model.songs.isEmpty ? "Scan your sources first" : "Import a Serato crate as a playlist")
                .disabled(model.songs.isEmpty || model.busy)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.bar)
        }
        .alert("Rename playlist", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let p = renaming { model.renamePlaylist(p.id, to: newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }
}

struct ReorganiseBox: Identifiable {
    let plan: ReorganisePlan
    var id: Int { plan.moves.count }
}

struct PlanBox: Identifiable {
    let plan: Plan
    var id: Int { plan.actions.count }
}

struct StatusBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if model.busy || !model.status.isEmpty || !model.issues.isEmpty {
            HStack(spacing: 10) {
                if let p = model.progress {
                    ProgressView(value: p).frame(width: 180)
                    Text("\(Int(p * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(model.status).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if !model.lastErrors.isEmpty {
                    Button("\(model.issues.count) issue\(model.issues.count == 1 ? "" : "s") — fix…") { model.showErrors = true }
                        .buttonStyle(.link)
                    Button {
                        model.copyToClipboard(model.lastErrors.joined(separator: "\n"), what: "\(model.lastErrors.count) issues")
                    } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless).help("Copy all issues")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
            .sheet(isPresented: $model.showErrors) { IssuesSheet().environmentObject(model).tint(.oykOrange) }
        }
    }
}

/// Small format label, e.g. FLAC · MP3.
struct FormatChip: View {
    let label: String
    var warning = false
    var color: Color? = nil
    var body: some View {
        let c = warning ? Color.orange : (color ?? Color.secondary)
        Text(label)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(warning || color != nil ? c : Color.primary.opacity(0.75))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(c.opacity(color != nil || warning ? 0.18 : 0.12), in: Capsule())
    }
}

extension AudioFormat {
    /// Lossless formats get the "best" colour, MP3 the MP3-library colour.
    var chipColor: Color? {
        if isLossless { return .oykOrange }
        if self == .mp3 { return .oykTeal }
        return nil
    }
}
