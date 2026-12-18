import SwiftUI
import AppKit
import OYKCore

/// Something that went wrong, with enough information to fix it.
struct Issue: Identifiable, Hashable, Codable {
    enum Kind: String, CaseIterable, Codable {
        case tagRead, build, fingerprint, playlistMatch, move, orphan, tempFile

        var title: String {
            switch self {
            case .tagRead: return "Tags couldn't be read"
            case .build: return "Files couldn't be copied or converted"
            case .fingerprint: return "Couldn't compare by sound"
            case .playlistMatch: return "Playlist tracks not found"
            case .move: return "Files couldn't be moved"
            case .orphan: return "Library files not linked to a song"
            case .tempFile: return "Incomplete temporary files in your music"
            }
        }
        var explanation: String {
            switch self {
            case .tagRead: return "OYK fell back on the file name. Fix reads them again, one at a time, with a more tolerant reader."
            case .build: return "Usually a damaged file. Fix retries and skips over the damaged parts."
            case .fingerprint: return "Fix tries again. Very short or damaged files sometimes can't be fingerprinted."
            case .playlistMatch: return "These crate entries didn't match a song. Fix searches by artist and title instead of the exact file."
            case .move: return "Fix tries the move again (e.g. after a drive was reconnected)."
            case .orphan: return "Left over after a rescan merged two songs into one. Fix links the file to its song if there is one, otherwise moves it to a “_Leftovers” folder in that library so you can check it. Copies of temporary files go to the Trash."
            case .tempFile: return "Half-finished copies left by a download or conversion tool (e.g. “Song.wav.tmp.wav”). The complete file is right next to each one. Fix moves the temporary file to the Trash — you can still restore it from there."
            }
        }
        var icon: String {
            switch self {
            case .tagRead: return "tag.slash"
            case .build: return "doc.badge.gearshape"
            case .fingerprint: return "waveform.slash"
            case .playlistMatch: return "music.note.list"
            case .move: return "folder.badge.questionmark"
            case .orphan: return "link.badge.plus"
            case .tempFile: return "trash"
            }
        }
    }

    var id = UUID()
    let kind: Kind
    let path: String
    let message: String
    var action: PlannedAction? = nil
    var move: Move? = nil
    var playlistID: UUID? = nil

    var line: String { "[\(kind.rawValue)] \(path): \(message)" }

    /// File name, or for a song that no longer exists its "artist — title" key.
    var displayName: String {
        if path.contains("|") && !path.contains("/") { return path.replacingOccurrences(of: "|", with: " — ") }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    static func == (a: Issue, b: Issue) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

extension AppModel {
    nonisolated static var issuesFile: URL {
        LibraryStore.defaultURL.deletingLastPathComponent().appendingPathComponent("issues.json")
    }

    /// Issues are saved, so they survive a restart until they're fixed.
    func saveIssues() {
        try? JSONEncoder().encode(issues).write(to: AppModel.issuesFile, options: .atomic)
    }

    nonisolated static func loadIssues() -> [Issue] {
        guard let d = try? Data(contentsOf: issuesFile) else { return [] }
        return (try? JSONDecoder().decode([Issue].self, from: d)) ?? []
    }

    var issuesByKind: [IssueGroup] {
        Issue.Kind.allCases.compactMap { k in
            let list = issues.filter { $0.kind == k }
            return list.isEmpty ? nil : IssueGroup(kind: k, list: list)
        }
    }

    /// Removes issues without fixing them.
    func dismiss(_ list: [Issue]) {
        let ids = Set(list.map(\.id))
        forgetOrphanEntries(list.filter { $0.kind == .orphan })
        issues.removeAll { ids.contains($0.id) }
        if issues.isEmpty { showErrors = false }
    }

    /// Issues about files that no longer exist are solved by definition: drop them,
    /// and forget those files in OYK too (as a rescan would). Returns how many were dropped.
    @discardableResult
    func pruneIssues() -> Int {
        let gone = issues.filter { $0.kind != .playlistMatch && !FileManager.default.fileExists(atPath: $0.path) }
        guard !gone.isEmpty else { return 0 }
        let paths = Set(gone.map(\.path))
        let ids = Set(gone.map(\.id))
        issues.removeAll { ids.contains($0.id) }
        if state.tracks.contains(where: { paths.contains($0.path) }) {
            try? store.update { s in s.tracks.removeAll { paths.contains($0.path) } }
            songs = store.songs
        }
        if issues.isEmpty { showErrors = false }
        return gone.count
    }

    /// Library files OYK still has on record for a song that no longer exists
    /// (e.g. two songs merged after a rescan). Adds an issue for each new one.
    func detectOrphans() {
        let existing = Set(songs.map(\.id))
        let known = Set(issues.filter { $0.kind == .orphan }.map(\.path))
        var found: [Issue] = []
        for (lib, map) in [(LibraryKind.best, state.bestPath), (LibraryKind.mp3, state.mp3Path)] {
            for (songID, path) in map where !existing.contains(songID) && !known.contains(path) {
                guard FileManager.default.fileExists(atPath: path) else { continue }
                found.append(Issue(kind: .orphan, path: path,
                                   message: "in your \(lib == .best ? "Best" : "MP3") library, but no song points to it",
                                   move: Move(songID: songID, library: lib, from: path, to: "")))
            }
        }
        // Entries whose file is gone too: just forget them.
        try? store.update { s in
            s.bestPath = s.bestPath.filter { existing.contains($0.key) || FileManager.default.fileExists(atPath: $0.value) }
            s.mp3Path = s.mp3Path.filter { existing.contains($0.key) || FileManager.default.fileExists(atPath: $0.value) }
        }
        if !found.isEmpty { issues += found }
    }

    /// Temporary files in the sources (skipped by scans). Only those with a complete
    /// version next to them can be fixed.
    func detectTemporaryFiles() {
        let roots = sources.map { URL(fileURLWithPath: $0) }
        let known = Set(issues.filter { $0.kind == .tempFile }.map(\.path))
        let found = Scanner.temporaryFiles(in: roots).filter { !known.contains($0.temp.path) }.map { t in
            Issue(kind: .tempFile, path: t.temp.path,
                  message: t.complete.map { "complete version: \($0.lastPathComponent)" }
                      ?? "no complete version found next to it — kept")
        }
        if !found.isEmpty { issues += found }
    }

    func forgetOrphanEntries(_ list: [Issue]) {
        guard !list.isEmpty else { return }
        try? store.update { s in
            for i in list {
                guard let m = i.move else { continue }
                if m.library == .best, s.bestPath[m.songID] == i.path { s.bestPath[m.songID] = nil }
                if m.library == .mp3, s.mp3Path[m.songID] == i.path { s.mp3Path[m.songID] = nil }
            }
        }
    }

    /// Fixes a set of issues of one kind; whatever is fixed disappears from the list.
    func fix(_ list: [Issue]) {
        let dropped = pruneIssues()
        let list = list.filter { i in issues.contains { $0.id == i.id } }
        guard let kind = list.first?.kind, let tools else {
            if dropped > 0 { status = "\(dropped) issue\(dropped == 1 ? "" : "s") solved — the file no longer exists" }
            return
        }
        let ids = Set(list.map(\.id))
        switch kind {
        case .tagRead:
            let paths = list.map(\.path)
            run("Reading tags again") { report in
                let scanner = Scanner(tools: tools)
                var out: [Track] = []
                for (i, p) in paths.enumerated() {
                    if let t = scanner.readTrack(URL(fileURLWithPath: p)) { out.append(t) }
                    report(Double(i + 1) / Double(max(paths.count, 1)))
                }
                return out
            } done: { reread in
                let oldSongs = self.songs
                let byPath = Dictionary(uniqueKeysWithValues: reread.map { ($0.path, $0) })
                try? self.store.update { s in
                    s.tracks = s.tracks.map { byPath[$0.path] ?? $0 }
                    s.remapSongIDs(old: oldSongs, new: Identity.group(s.effectiveTracks, variants: s.variants, aliases: s.aliases))
                }
                self.songs = self.store.songs
                let stillFailing = Set(reread.filter { $0.readError != nil }.map(\.path))
                self.resolveIssues(ids) { !stillFailing.contains($0.path) }
                self.status = "Read tags again: \(paths.count - stillFailing.count) fixed, \(stillFailing.count) still unreadable"
            }

        case .build:
            let actions = list.compactMap(\.action)
            let executor: Executor = { var e = Executor(tools: tools); e.tolerant = true; return e }()
            run("Retrying \(actions.count) files") { report in
                executor.run(actions) { d, t in report(Double(d) / Double(max(t, 1))) }
            } done: { results in
                let ok = results.filter { $0.error == nil }
                try? self.store.update { s in
                    for r in ok {
                        if r.action.library == .best { s.bestPath[r.action.songID] = r.action.destination }
                        else { s.mp3Path[r.action.songID] = r.action.destination }
                    }
                }
                let fixed = Set(ok.map(\.action.source))
                self.resolveIssues(ids) { fixed.contains($0.path) }
                self.refreshDerived()
                self.status = "Retried: \(ok.count) fixed, \(results.count - ok.count) still failing"
            }

        case .fingerprint:
            resolveIssues(ids) { _ in true }
            compareBySound(includeMultiFormat: UserDefaults.standard.bool(forKey: "compareAllFormats"))

        case .playlistMatch:
            var fixed = Set<UUID>()
            let index = songIndexForMatching()
            try? store.update { s in
                for issue in list {
                    guard let pid = issue.playlistID, let pi = s.playlists.firstIndex(where: { $0.id == pid }),
                          let songID = index.match(path: issue.path) else { continue }
                    if !s.playlists[pi].songIDs.contains(songID) { s.playlists[pi].songIDs.append(songID) }
                    fixed.insert(issue.id)
                }
            }
            resolveIssues(ids) { fixed.contains($0.id) }
            objectWillChange.send()
            status = "Matched \(fixed.count) of \(list.count) tracks by artist and title"

        case .orphan:
            let index = songIndexForMatching()
            var relinked = 0, parked = 0, trashed = 0
            try? store.update { s in
                for issue in list {
                    guard let m = issue.move else { continue }
                    // Same song under its new identity, without a file in that library yet?
                    if let songID = index.match(path: issue.path),
                       (m.library == .best ? s.bestPath[songID] : s.mp3Path[songID]) == nil {
                        if m.library == .best { s.bestPath[songID] = issue.path } else { s.mp3Path[songID] = issue.path }
                        relinked += 1
                    } else if Scanner.isTemporary(URL(fileURLWithPath: (issue.path as NSString).deletingPathExtension).lastPathComponent)
                                || issue.path.lowercased().contains(".tmp.") {
                        // A library copy of a temporary file: nothing worth keeping.
                        guard (try? FileManager.default.trashItem(at: URL(fileURLWithPath: issue.path), resultingItemURL: nil)) != nil
                        else { continue }
                        trashed += 1
                    } else if let rootPath = (m.library == .best ? s.bestRoot : s.mp3Root) {
                        let dir = URL(fileURLWithPath: rootPath).appendingPathComponent("_Leftovers")
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        var dest = dir.appendingPathComponent(URL(fileURLWithPath: issue.path).lastPathComponent)
                        var n = 2
                        while FileManager.default.fileExists(atPath: dest.path) {
                            dest = dir.appendingPathComponent("\(n) " + URL(fileURLWithPath: issue.path).lastPathComponent); n += 1
                        }
                        guard (try? FileManager.default.moveItem(atPath: issue.path, toPath: dest.path)) != nil else { continue }
                        parked += 1
                    }
                    if m.library == .best { s.bestPath[m.songID] = nil } else { s.mp3Path[m.songID] = nil }
                }
            }
            resolveIssues(ids) { _ in true }
            refreshDerived()
            status = "Re-linked \(relinked), moved \(parked) to _Leftovers, \(trashed) temporary copies to the Trash"

        case .tempFile:
            var trashed = 0
            for issue in list where issue.message.hasPrefix("complete version:") {
                if (try? FileManager.default.trashItem(at: URL(fileURLWithPath: issue.path), resultingItemURL: nil)) != nil {
                    trashed += 1
                }
            }
            resolveIssues(ids) { !FileManager.default.fileExists(atPath: $0.path) }
            status = "Moved \(trashed) temporary file\(trashed == 1 ? "" : "s") to the Trash"

        case .move:
            let moves = list.compactMap(\.move)
            run("Retrying \(moves.count) moves") { report in
                Reorganizer.run(moves) { d, t in report(Double(d) / Double(max(t, 1))) }
            } done: { result in
                try? self.store.update { s in
                    for m in result.done {
                        if m.library == .best { s.bestPath[m.songID] = m.to } else { s.mp3Path[m.songID] = m.to }
                    }
                }
                let fixed = Set(result.done.map(\.from))
                self.resolveIssues(ids) { fixed.contains($0.path) }
                self.refreshDerived()
                self.status = "Retried moves: \(result.done.count) fixed, \(result.errors.count) still failing"
            }
        }
    }

    /// Fixes one kind at a time (each runs in the background); call again for the next kind.
    func fixAll() {
        if let first = issuesByKind.first { fix(first.list) }
    }

    /// Removes issues from `ids` for which `isFixed` is true.
    func resolveIssues(_ ids: Set<UUID>, where isFixed: (Issue) -> Bool) {
        issues.removeAll { ids.contains($0.id) && isFixed($0) }
        if issues.isEmpty { showErrors = false }
    }

    /// Matches a crate path like ".../Daft Punk - One More Time.mp3" to a song by artist + title.
    func songIndexForMatching() -> SongNameIndex { SongNameIndex(songs: songs) }
}

struct IssueGroup: Identifiable {
    let kind: Issue.Kind
    let list: [Issue]
    var id: String { kind.rawValue }
}

struct SongNameIndex {
    private var byKey: [String: String] = [:]
    private var byTitle: [String: [String]] = [:]

    init(songs: [Song]) {
        for s in songs {
            let artist = Identity.normalise(Identity.mainArtist(s.displayArtist))
            let title = Identity.normalise(Identity.cleanTitle(s.displayTitle))
            byKey[artist + "|" + title] = s.id
            byTitle[title, default: []].append(s.id)
        }
    }

    func match(path: String) -> String? {
        // A song key ("artist|title") from a playlist entry whose song disappeared.
        if path.contains("|") && !path.contains("/") {
            if let id = byKey[path] { return id }
            let title = String(path.split(separator: "|", maxSplits: 1).last ?? "")
            if let ids = byTitle[title], ids.count == 1 { return ids[0] }
            return nil
        }
        let fake = Track(path: path, format: .from(extension: (path as NSString).pathExtension),
                         tags: TrackTags(), fileSize: 0, fileDate: Date())
        let artist = Identity.normalise(Identity.mainArtist(Identity.fallbackArtist(for: fake)))
        let title = Identity.normalise(Identity.cleanTitle(Identity.fallbackTitle(for: fake)))
        if let id = byKey[artist + "|" + title] { return id }
        // Title alone, but only when it's unambiguous.
        if let ids = byTitle[title], ids.count == 1 { return ids[0] }
        return nil
    }
}

/// The issues window: grouped, explained, fixable, copyable.
struct IssuesSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    /// Shown as a page in the main window instead of a pop-up.
    var inline = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Issues").font(.title2.weight(.semibold))
                Text("\(model.issues.count)").font(.title3.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Dismiss all") { model.dismiss(model.issues) }
                    .disabled(model.busy || model.issues.isEmpty)
                    .help("Clear the list without fixing anything")
                Button(model.issuesByKind.count > 1 ? "Fix next group" : "Fix all") { model.fixAll() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || model.issues.isEmpty)
            }
            if model.issues.isEmpty {
                ContentUnavailableView("No issues", systemImage: "checkmark.circle",
                                       description: Text("Everything worked."))
            } else {
                List {
                    ForEach(model.issuesByKind) { group in
                        let kind = group.kind, list = group.list
                        Section {
                            ForEach(list.prefix(300)) { issue in
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(issue.displayName).lineLimit(1)
                                        Text(issue.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                            .textSelection(.enabled)
                                    }
                                    Spacer()
                                    if FileManager.default.fileExists(atPath: issue.path) {
                                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: issue.path)]) } label: {
                                            Image(systemName: "folder")
                                        }.buttonStyle(.borderless).help("Show in Finder")
                                    }
                                    Button("Fix") { model.fix([issue]) }.disabled(model.busy)
                                    Button { model.dismiss([issue]) } label: { Image(systemName: "xmark.circle") }
                                        .buttonStyle(.borderless).help("Dismiss — remove from the list without fixing")
                                }
                            }
                            if list.count > 300 {
                                Text("…and \(list.count - 300) more").font(.caption).foregroundStyle(.secondary)
                            }
                        } header: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Label("\(kind.title) (\(list.count))", systemImage: kind.icon).font(.headline)
                                    Spacer()
                                    Button("Dismiss") { model.dismiss(list) }.disabled(model.busy)
                                    Button("Fix \(list.count)") { model.fix(list) }.disabled(model.busy)
                                }
                                Text(kind.explanation).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            HStack {
                Button {
                    model.copyToClipboard(model.issues.map(\.line).joined(separator: "\n"), what: "\(model.issues.count) issues")
                } label: { Label("Copy all issues", systemImage: "doc.on.doc") }
                    .disabled(model.issues.isEmpty)
                Button {
                    model.copyToClipboard(model.diagnosticsText(), what: "Diagnostics")
                } label: { Label("Copy diagnostics", systemImage: "stethoscope") }
                Spacer()
                if model.busy, let p = model.progress {
                    ProgressView(value: p).frame(width: 140)
                    Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if !inline { Button("Close") { dismiss() }.keyboardShortcut(.defaultAction) }
            }
        }
        .padding(18)
        .onAppear { model.pruneIssues() }
        .frame(minWidth: 640, idealWidth: 760, maxWidth: inline ? .infinity : 760,
               minHeight: 420, idealHeight: 520, maxHeight: inline ? .infinity : 520)
    }
}
