import Foundation
import SwiftUI
import AppKit
import OYKCore

struct LibraryStats {
    var files = 0
    var formats: [FormatCount] = []
    var inBest = 0
    var inMP3 = 0
    var notBuilt: [String] = []
    var ungrouped = 0
}

final class ProgressThrottle: @unchecked Sendable {
    private var last = -1.0
    private let lock = NSLock()
    func shouldReport(_ p: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard p >= 1 || p - last >= 0.005 || p < last else { return false }
        last = p
        return true
    }
}

struct WaveformData: Sendable {
    let peaks: [Float]
    let seconds: Double
}

struct ReorganiseOutcome: Sendable {
    let result: ReorganiseResult
    let crates: Int
}

struct FailedPath: Sendable {
    let path: String
    let message: String
}

struct CompareResult: Sendable {
    let checks: [SongCheck]
    let failures: [FailedPath]
}

/// UI state + the long-running jobs. Heavy work runs off the main thread.
@MainActor
final class AppModel: ObservableObject {
    let store = LibraryStore()
    let tools = Tools.locate()

    @Published var songs: [Song] = [] { didSet { refreshDerived() } }
    /// Cached for the UI — recomputed only when songs or library state change.
    @Published private(set) var rows: [SongRow] = []
    private(set) var rowByID: [String: SongRow] = [:]
    private(set) var songByID: [String: Song] = [:]
    @Published private(set) var flaggedSongs: [Song] = []
    /// Counts for the overview and sidebar, computed once per change instead of on every redraw.
    @Published private(set) var stats = LibraryStats()
    /// Goes up whenever `rows` changes, so screens know when to re-sort.
    @Published private(set) var rowsRevision = 0
    @Published var sources: [String] = UserDefaults.standard.stringArray(forKey: "sources") ?? [] {
        didSet { UserDefaults.standard.set(sources, forKey: "sources") }
    }
    @Published var status: String = ""
    @Published var progress: Double? = nil      // 0…1 while busy, nil when idle
    /// songID → the copy you picked to keep (saved with the library).
    var chosenBest: [String: String] {
        get { store.state.chosenBest }
        set { try? store.update { $0.chosenBest = newValue }; objectWillChange.send() }
    }
    /// Songs whose files were compared by sound.
    @Published private(set) var checkedSongs: [Song] = []
    /// songID → suggested group, for songs without one.
    @Published private(set) var groupSuggestions: [String: GroupSuggestion] = [:]
    @Published var lookingUpArtists = false
    @Published var pendingReorganise: ReorganisePlan? = nil
    @Published var lastReorganiseSummary: String? = nil
    let fingerprints = FingerprintCache()
    @Published var pendingPlan: Plan? = nil
    @Published var pendingIsBatch = false
    /// Files a batch added to OYK, removed again if you cancel the batch.
    private var pendingBatchPaths: Set<String> = []
    /// Problems from the last scan/build/compare/import/move — each one fixable.
    @Published var issues: [Issue] = AppModel.loadIssues() { didSet { saveIssues() } }
    var lastErrors: [String] { issues.map(\.line) }
    @Published var showErrors = false
    @Published var destination: Destination? = .library

    var state: LibraryState { store.state }
    var busy: Bool { progress != nil }

    init() {
        songs = store.songs
        refreshDerived()
        if pruneIssues() > 0 { songs = store.songs; refreshDerived() }
        detectOrphans()
        if tools == nil { status = "ffmpeg not found — install it with: brew install ffmpeg" }
        let store = self.store
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            store.flush()     // write any change that's still waiting to be saved
        }
        detectDanglingPlaylistEntries()
    }

    /// Playlist entries pointing at songs that no longer exist (from before OYK tracked this).
    /// They're taken out of the playlist and listed as fixable issues.
    func detectDanglingPlaylistEntries() {
        let ids = Set(songs.map(\.id))
        var found: [Issue] = []
        try? store.update { s in
            for i in s.playlists.indices {
                let dangling = s.playlists[i].songIDs.filter { !ids.contains($0) }
                guard !dangling.isEmpty else { continue }
                for d in dangling {
                    found.append(Issue(kind: .playlistMatch, path: d,
                                       message: "was in “\(s.playlists[i].name)” but no longer exists in your library",
                                       playlistID: s.playlists[i].id))
                }
                s.playlists[i].songIDs.removeAll { !ids.contains($0) }
            }
        }
        if !found.isEmpty { issues += found; objectWillChange.send() }
    }

    func updateStats() {
        var formats: [AudioFormat: Int] = [:]
        var files = 0
        for song in songs { for t in song.tracks { formats[t.format, default: 0] += 1; files += 1 } }
        var st = LibraryStats()
        let mp3 = state.mp3Enabled
        st.files = files
        st.formats = formats.sorted { $0.key.qualityRank > $1.key.qualityRank }.map { FormatCount(format: $0.key, count: $0.value) }
        for r in rows {
            if r.inBest { st.inBest += 1 }
            if r.inMP3 { st.inMP3 += 1 }
            if !r.inBest || (mp3 && !r.inMP3) { st.notBuilt.append(r.id) }
            if r.group.isEmpty { st.ungrouped += 1 }
        }
        stats = st
        rowsRevision += 1
    }

    func refreshDerived() {
        let st = store.state
        songByID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        rows = songs.map { SongRow($0, state: st) }
        rowByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        updateStats()
        let checks = st.checks
        // "Needs you": same-format duplicates not compared yet, or compared but uncertain.
        flaggedSongs = songs.filter { song in
            if let c = checks[song.id] { return c.verdict == .uncertain && !c.resolvedByUser }
            return song.hasSameFormatDuplicates
        }
        checkedSongs = songs.filter { checks[$0.id] != nil }
        refreshGroupSuggestions()
    }

    // MARK: Settings

    func setRoot(_ kind: LibraryKind, _ url: URL) {
        try? store.update { s in
            if kind == .best { s.bestRoot = url.path } else { s.mp3Root = url.path }
        }
        objectWillChange.send()
    }

    func setRule(_ rule: NamingRule) {
        try? store.update { $0.rule = rule }
        objectWillChange.send()
    }

    var roots: LibraryRoots? {
        guard let b = state.bestRoot else { return nil }
        if !state.mp3Enabled { return LibraryRoots(best: URL(fileURLWithPath: b)) }
        guard let m = state.mp3Root else { return nil }
        return LibraryRoots(best: URL(fileURLWithPath: b), mp3: URL(fileURLWithPath: m))
    }

    var mp3Enabled: Bool { state.mp3Enabled }

    /// The MP3 library is optional. Turning it off keeps existing MP3 files where they are;
    /// OYK just stops making new ones and hides the MP3 parts.
    func setMP3Enabled(_ on: Bool) {
        try? store.update { $0.mp3Enabled = on }
        refreshDerived()
        objectWillChange.send()
    }

    /// "Best and MP3" or just "Best", for messages.
    var librariesName: String { mp3Enabled ? "Best and MP3 library folders" : "Best library folder" }

    // MARK: Scanning

    /// Scans the source folders (your existing music) into the library index.
    func scanSources() {
        guard let tools else { return }
        let urls = sources.map { URL(fileURLWithPath: $0) }
        run("Reading tags") { report in
            Scanner(tools: tools).scan(urls) { d, t in report(Double(d) / Double(max(t, 1))) }
        } done: { tracks in
            let oldSongs = self.songs
            var lost: [LostPlaylistEntry] = []
            try? self.store.update { s in
                s.tracks = tracks
                // Keep playlists, decisions and library paths attached when identities change.
                lost = s.remapSongIDs(old: oldSongs, new: Identity.group(s.effectiveTracks, variants: s.variants, aliases: s.aliases))
            }
            self.songs = self.store.songs
            let failed = tracks.filter { $0.readError != nil }
            self.issues = failed.map { Issue(kind: .tagRead, path: $0.path, message: $0.readError ?? "") }
                + lost.map { l in
                    let name = self.state.playlists.first { $0.id == l.playlistID }?.name ?? "a playlist"
                    return Issue(kind: .playlistMatch, path: l.path,
                                 message: "\(l.name) was in “\(name)” but no longer exists in your library", playlistID: l.playlistID)
                }
            self.detectOrphans()
            self.detectTemporaryFiles()
            self.status = "\(tracks.count) files, \(self.songs.count) songs"
                + (failed.isEmpty ? "" : " — \(failed.count) files' tags couldn't be read (see issues)")
        }
    }

    // MARK: Building the library (one-time merge) and adding batches

    func preparePlan(for songs: [Song], isBatch: Bool) {
        guard let roots else { status = "Choose the \(librariesName) in Setup first."; return }
        let planned = Set(songs.map(\.id))
        let otherBest = state.bestPath.filter { !planned.contains($0.key) }.map { $0.value.lowercased() }
        let otherMP3 = state.mp3Path.filter { !planned.contains($0.key) }.map { $0.value.lowercased() }
        let taken = Set(otherBest + otherMP3)
        var plan = Planner(rule: state.rule, roots: roots, chosenBest: chosenBest,
                           variants: state.variants, tagOverrides: state.tagOverrides,
                           groups: state.songGroups, takenPaths: taken).plan(songs)
        // Only warn about duplicates you haven't decided on yet.
        let openIDs = Set(flaggedSongs.map(\.id))
        plan.flaggedSongIDs = plan.flaggedSongIDs.filter { openIDs.contains($0) }
        pendingPlan = plan
        pendingIsBatch = isBatch
    }

    /// Scans a new batch folder and shows its plan for review. Nothing is written yet.
    func previewBatch(_ folder: URL) {
        guard let tools else { return }
        run("Reading new tracks") { report in
            Scanner(tools: tools).scan([folder]) { d, t in report(Double(d) / Double(max(t, 1))) }
        } done: { tracks in
            var added: [Track] = []
            try? self.store.update { s in
                let known = Set(s.tracks.map(\.path))
                added = tracks.filter { !known.contains($0.path) }
                s.tracks += added
            }
            self.pendingBatchPaths = Set(added.map(\.path))
            self.songs = self.store.songs
            let failed = tracks.filter { $0.readError != nil }
            self.issues = failed.map { Issue(kind: .tagRead, path: $0.path, message: $0.readError ?? "") }
            let ids = Set(tracks.map(Identity.key(for:)))
            self.preparePlan(for: self.songs.filter { ids.contains($0.id) }, isBatch: true)
        }
    }

    /// Cancel in the review window. For a batch this also takes its new songs back
    /// out of OYK, as if you never added it. Nothing on disk is touched.
    func cancelPendingPlan() {
        pendingPlan = nil
        guard pendingIsBatch, !pendingBatchPaths.isEmpty else { return }
        let paths = pendingBatchPaths
        pendingBatchPaths = []
        try? store.update { s in s.tracks.removeAll { paths.contains($0.path) } }
        songs = store.songs
        status = "Batch cancelled — \(paths.count) file\(paths.count == 1 ? "" : "s") not added"
    }

    /// Executes the reviewed plan: copies/converts into the libraries.
    func applyPendingPlan() {
        guard let plan = pendingPlan, let tools else { return }
        pendingBatchPaths = []          // the batch is being kept
        let isBatch = pendingIsBatch
        let songsByID = songByID
        run("Filing into your libraries") { report in
            Executor(tools: tools).run(plan.actions) { d, t in report(Double(d) / Double(max(t, 1))) }
        } done: { results in
            let failedSongs = Set(results.filter { $0.error != nil }.map(\.action.songID))
            try? self.store.update { s in
                for (id, p) in plan.bestPathBySong where !failedSongs.contains(id) { s.bestPath[id] = p }
                for (id, p) in plan.mp3PathBySong where !failedSongs.contains(id) { s.mp3Path[id] = p }
                s.appliedRule = s.rule
                s.appliedGroups = s.songGroups
                for id in plan.bestPathBySong.keys where s.dateAdded[id] == nil {
                    // First build keeps the original file date; new batches get "now".
                    s.dateAdded[id] = isBatch ? Date() : (songsByID[id]?.earliestFileDate ?? Date())
                }
            }
            self.issues = results.compactMap { r in
                r.error.map { Issue(kind: .build, path: r.action.source, message: $0, action: r.action) }
            }
            self.pendingPlan = nil
            self.status = "Done — \(results.count - self.issues.count) files ok, \(self.issues.count) failed"
            self.refreshDerived()
        }
    }

    // MARK: Comparing duplicates by sound

    /// Fingerprints the files of each candidate song, then decides per song:
    /// identical → keep best copy; different recordings → split; unclear → ask.
    func compareBySound(includeMultiFormat: Bool, acceptAfter: Bool = false) {
        guard let tools else { return }
        let candidates = songs.filter { s in
            guard s.tracks.count > 1, state.checks[s.id]?.resolvedByUser != true else { return false }
            return includeMultiFormat || s.hasSameFormatDuplicates
        }
        guard !candidates.isEmpty else { status = "Nothing to compare."; return }
        let cache = fingerprints
        let fingerprinter = Fingerprinter(tools: tools)
        run("Comparing \(candidates.count) songs by sound") { report in
            let tracks = candidates.flatMap(\.tracks).filter { cache[$0] == nil }
            let lock = NSLock()
            var done = 0
            var failures: [FailedPath] = []
            var noTool = false
            DispatchQueue.concurrentPerform(iterations: tracks.count) { i in
                let t = tracks[i]
                do { cache[t] = try fingerprinter.fingerprint(t.path, duration: t.duration) }
                catch FingerprintError.noTool { lock.lock(); noTool = true; lock.unlock() }
                catch { lock.lock(); failures.append(FailedPath(path: t.path, message: error.localizedDescription)); lock.unlock() }
                lock.lock(); done += 1; let d = done; lock.unlock()
                if d % 10 == 0 { report(Double(d) / Double(max(tracks.count, 1)) * 0.95) }
            }
            cache.save()
            if noTool { throw FingerprintError.noTool }
            var checks: [SongCheck] = []
            for song in candidates {
                var fps: [String: Fingerprint] = [:]
                for t in song.tracks { if let f = cache[t] { fps[t.path] = f } }
                checks.append(VersionChecker.check(song, fingerprints: fps))
            }
            return CompareResult(checks: checks, failures: failures)
        } done: { result in
            let checks = result.checks, failures = result.failures
            let byID = self.songByID
            try? self.store.update { s in
                for c in checks {
                    s.checks[c.songID] = c
                    guard c.verdict == .differentVersions, let song = byID[c.songID] else { continue }
                    // Give every extra recording its own label so it becomes its own song.
                    let main = c.groups.first?.first.flatMap { p in song.tracks.first { $0.path == p } }
                    var used = Set<String>()
                    for group in c.groups.dropFirst() {
                        guard let first = group.first, let t = song.tracks.first(where: { $0.path == first }) else { continue }
                        var label = AppModel.versionLabel(t, main: main)
                        var n = 2
                        while used.contains(label) { label = "Version \(n)"; n += 1 }
                        used.insert(label)
                        for p in group { s.variants[p] = label }
                    }
                }
            }
            self.songs = self.store.songs
            let counts = Dictionary(grouping: checks, by: \.verdict).mapValues(\.count)
            self.status = "Compared \(checks.count) songs: \(counts[.identical] ?? 0) true duplicates, "
                + "\(counts[.differentVersions] ?? 0) split into versions, \(counts[.uncertain] ?? 0) need you"
            self.issues = failures.map { Issue(kind: .fingerprint, path: $0.path, message: $0.message) }
            if acceptAfter { self.acceptAllSuggestions() }
        }
    }

    /// Runs the title search (optional) and then the normal sound comparison.
    func compareAll(includeMultiFormat: Bool, sameArtist: Bool, acceptAfter: Bool) {
        if sameArtist {
            findSameSongUnderOtherTitles { [weak self] in
                self?.compareBySound(includeMultiFormat: includeMultiFormat, acceptAfter: acceptAfter)
            }
        } else {
            compareBySound(includeMultiFormat: includeMultiFormat, acceptAfter: acceptAfter)
        }
    }

    /// Finds the same recording saved under two titles by the same artist (e.g. a file whose
    /// title tag is just the artist name). Compares each artist's songs with each other by sound
    /// and links matches, so they show up as ordinary duplicates.
    func findSameSongUnderOtherTitles(then next: (() -> Void)? = nil) {
        guard let tools else { return }
        let plain = songs.filter { $0.id.split(separator: "|", omittingEmptySubsequences: false).count == 2 }
        let groups = Dictionary(grouping: plain, by: { GroupSuggester.artistKey($0.displayArtist) })
            .filter { !$0.key.isEmpty && $0.value.count > 1 }
            .map(\.value)
        guard !groups.isEmpty else { next?(); return }
        let cache = fingerprints
        let fingerprinter = Fingerprinter(tools: tools)
        run("Looking for the same song under another title") { report in
            let tracks = groups.flatMap { $0.map(\.best) }.filter { cache[$0] == nil }
            let lock = NSLock()
            var done = 0
            DispatchQueue.concurrentPerform(iterations: tracks.count) { i in
                if let f = try? fingerprinter.fingerprint(tracks[i].path, duration: tracks[i].duration) { cache[tracks[i]] = f }
                lock.lock(); done += 1; let d = done; lock.unlock()
                if d % 10 == 0 { report(Double(d) / Double(max(tracks.count, 1)) * 0.8) }
            }
            cache.save()
            var found: [String: String] = [:]
            for (gi, group) in groups.enumerated() {
                for i in group.indices {
                    for j in group.indices where j > i {
                        let a = group[i], b = group[j]
                        guard found[a.id] == nil, found[b.id] == nil,
                              let fa = cache[a.best], let fb = cache[b.best] else { continue }
                        let c = SoundCompare.compare(fa, fb, pathA: a.best.path, pathB: b.best.path)
                        guard c.sameRecording, abs(c.lengthDifference) <= SoundCompare.lengthTolerance else { continue }
                        let pick = AppModel.preferredTitle(a, b)
                        found[pick.merge.id] = pick.keep.id
                    }
                }
                report(0.8 + 0.2 * Double(gi + 1) / Double(groups.count))
            }
            return found
        } done: { found in
            if !found.isEmpty {
                let oldSongs = self.songs
                try? self.store.update { s in
                    for (k, v) in found { s.aliases[k] = v }
                    s.remapSongIDs(old: oldSongs, new: Identity.group(s.effectiveTracks, variants: s.variants, aliases: s.aliases))
                }
                self.songs = self.store.songs
            }
            self.status = found.isEmpty ? "No songs found under another title"
                                        : "Found \(found.count) song\(found.count == 1 ? "" : "s") under another title — now listed as duplicates"
            next?()
        }
    }

    /// Of two files that are the same recording, keep the song whose title isn't just the
    /// artist's name, then the one with more copies.
    nonisolated static func preferredTitle(_ a: Song, _ b: Song) -> (keep: Song, merge: Song) {
        func score(_ s: Song) -> Int {
            let titleIsArtist = Identity.normalise(s.displayTitle) == Identity.normalise(Identity.mainArtist(s.displayArtist))
                || Identity.normalise(s.displayTitle) == Identity.normalise(s.displayArtist)
            return (titleIsArtist ? 0 : 100) + s.tracks.count
        }
        let sa = score(a), sb = score(b)
        if sa != sb { return sa > sb ? (a, b) : (b, a) }
        return a.id < b.id ? (a, b) : (b, a)
    }

    /// Longer than the main copy → "Extended", shorter → "Edit".
    static func versionLabel(_ t: Track, main: Track?) -> String {
        let d = (t.duration ?? 0) - (main?.duration ?? 0)
        if d > 20 { return "Extended" }
        if d < -20 { return "Edit" }
        return "Version 2"
    }

    /// Your decision on an uncertain song.
    func resolve(_ songID: String, sameSong: Bool, labels: [String: String] = [:], keep: String? = nil) {
        try? store.update { s in
            if sameSong {
                if let keep { s.chosenBest[songID] = keep }
            } else {
                for (path, label) in labels where !label.trimmingCharacters(in: .whitespaces).isEmpty {
                    s.variants[path] = label.trimmingCharacters(in: .whitespaces)
                }
            }
            s.checks[songID]?.resolvedByUser = true
            s.checks[songID]?.verdict = sameSong ? .identical : .differentVersions
        }
        songs = store.songs
    }

    // MARK: Identify (AcoustID) and waveforms

    var acoustIDKey: String {
        get { UserDefaults.standard.string(forKey: "acoustidKey") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "acoustidKey"); objectWillChange.send() }
    }

    func identify(_ track: Track) async throws -> [AcoustIDMatch] {
        guard let tools else { throw FingerprintError.noTool }
        return try await AcoustID.lookup(path: track.path, duration: track.duration, apiKey: acoustIDKey, tools: tools)
    }

    /// Use a match's artist/title for this file (written into the library copies, not the original).
    func applyTags(_ match: AcoustIDMatch, to path: String) {
        try? store.update { s in
            var o = s.tagOverrides[path] ?? TrackTags()
            o.artist = match.artist
            o.title = match.title
            if o.album == nil { o.album = match.album }
            s.tagOverrides[path] = o
        }
        songs = store.songs
        status = "Tags corrected: \(match.artist) — \(match.title)"
    }

    private var waveformCache: [String: WaveformData] = [:]

    func waveform(for path: String) async -> WaveformData {
        if let w = waveformCache[path] { return w }
        guard let tools else { return WaveformData(peaks: [], seconds: 0) }
        let result = await Task.detached(priority: .utility) { () -> WaveformData in
            let r = (try? Waveform.peaks(path: path, tools: tools)) ?? (peaks: [], seconds: 0)
            return WaveformData(peaks: r.peaks, seconds: r.seconds)
        }.value
        waveformCache[path] = result
        return result
    }

    // MARK: Suggestions for uncertain songs

    enum Suggestion {
        /// Same song: keep this copy (e.g. the other one is cut off).
        case keep(path: String, reason: String)
        /// Different versions: keep all, with these labels for the extra files.
        case split(labels: [String: String], reason: String)

        var text: String {
            switch self {
            case .keep(_, let r), .split(_, let r): return r
            }
        }
    }

    /// What OYK would do with an uncertain song if you let it decide.
    func suggestion(for song: Song, tracks: [Track], check: SongCheck) -> Suggestion {
        let byPath = Dictionary(uniqueKeysWithValues: tracks.map { ($0.path, $0) })
        var labels: [String: String] = [:]
        for c in check.comparisons {
            guard let a = byPath[c.a], let b = byPath[c.b] else { continue }
            if c.sameRecording && abs(c.lengthDifference) <= SoundCompare.lengthTolerance { continue }
            let shortest = min(a.duration ?? 0, b.duration ?? 0)
            let onlyAtEnd = c.differences.allSatisfy { $0.lowerBound >= shortest - 10 }
            if c.sameRecording && onlyAtEnd {
                continue                    // one copy is cut off or has a few extra seconds
            } else {
                labels[b.path] = AppModel.versionLabel(b, main: a)
            }
        }
        if labels.isEmpty {
            let longest = tracks.max { a, b in
                let da = a.duration ?? 0, db = b.duration ?? 0
                return abs(da - db) <= 2 ? a.qualityScore < b.qualityScore : da < db
            } ?? song.best
            return .keep(path: longest.path,
                         reason: "Suggestion: same song — keep the longest copy (\(longest.format.label), \(VersionChecker.clock(longest.duration ?? 0)))")
        }
        let names = Array(Set(labels.values)).sorted().joined(separator: ", ")
        return .split(labels: labels, reason: "Suggestion: keep both — the other file becomes “\(names)”")
    }

    /// Keep the ★ copy of each song without comparing by sound (fast, less careful).
    func keepBestForAll(_ list: [Song]) {
        try? store.update { s in
            for song in list where s.checks[song.id] == nil {
                let keep = s.chosenBest[song.id] ?? song.best.path
                s.chosenBest[song.id] = keep
                s.checks[song.id] = SongCheck(songID: song.id, verdict: .identical,
                                              groups: [song.tracks.map(\.path)], comparisons: [],
                                              summary: "Kept ★ without comparing", resolvedByUser: true)
            }
        }
        songs = store.songs
        status = "Kept the ★ copy for \(list.count) songs"
    }

    func accept(_ suggestion: Suggestion, for songID: String) {
        switch suggestion {
        case .keep(let path, _): resolve(songID, sameSong: true, keep: path)
        case .split(let labels, _): resolve(songID, sameSong: false, labels: labels)
        }
    }

    /// Applies OYK's suggestion to every compared song that still needs you (one save).
    func acceptAllSuggestions() {
        let checks = state.checks
        var decisions: [(String, Suggestion)] = []
        for song in flaggedSongs {
            guard let c = checks[song.id], c.verdict == .uncertain else { continue }
            let paths = Set(c.groups.flatMap { $0 })
            let tracks = state.effectiveTracks.filter { paths.contains($0.path) }
            decisions.append((song.id, suggestion(for: song, tracks: tracks.isEmpty ? song.tracks : tracks, check: c)))
        }
        try? store.update { s in
            for (id, suggestion) in decisions {
                switch suggestion {
                case .keep(let path, _):
                    s.chosenBest[id] = path
                    s.checks[id]?.verdict = .identical
                case .split(let labels, _):
                    for (p, l) in labels { s.variants[p] = l }
                    s.checks[id]?.verdict = .differentVersions
                }
                s.checks[id]?.resolvedByUser = true
            }
        }
        songs = store.songs
        status = "Accepted \(decisions.count) suggestions — change any of them under Decided automatically"
    }

    // MARK: Dragging songs to other apps

    /// One dragged song: its library file (so Serato/rekordbox/Finder can take it) plus its
    /// ID (so it can be dropped on one of OYK's own playlists).
    func dragProvider(for songID: String, version: ExportVersion) -> NSItemProvider {
        let song = songByID[songID]
        let path = version == .best
            ? (state.bestPath[songID] ?? song?.best.path)
            : (state.mp3Path[songID] ?? song?.bestMP3?.path ?? state.bestPath[songID] ?? song?.best.path)
        let provider = path.flatMap { NSItemProvider(contentsOf: URL(fileURLWithPath: $0)) } ?? NSItemProvider()
        provider.registerObject(songID as NSString, visibility: .ownProcess)
        return provider
    }

    // MARK: Diagnostics (to paste into a chat or a GitHub issue)

    func diagnosticsText() -> String {
        let st = state
        var out: [String] = []
        out.append("OYK diagnostics — \(Date().formatted(date: .abbreviated, time: .shortened))")
        out.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        out.append("ffmpeg: \(tools?.ffmpeg ?? "not found") · fpcalc: \(tools?.fpcalc ?? "not found")")
        out.append("Sources: \(sources.joined(separator: " | "))")
        out.append("Best library: \(st.bestRoot ?? "not set") · MP3 library: \(st.mp3Enabled ? (st.mp3Root ?? "not set") : "off")")
        out.append("Rule: \(st.rule.template) · applied: \(st.appliedRule?.template ?? "unknown") · outdated: \(st.structureOutdated)")
        out.append("")
        let tracks = songs.flatMap(\.tracks)
        let ids = Set(songs.map(\.id))
        out.append("Songs: \(songs.count) · files: \(tracks.count) · in Best: \(st.bestPath.keys.filter { ids.contains($0) }.count) · in MP3: \(st.mp3Path.keys.filter { ids.contains($0) }.count)")
        let stale = st.bestPath.filter { !ids.contains($0.key) }.map(\.value) + st.mp3Path.filter { !ids.contains($0.key) }.map(\.value)
        out.append("Library files not linked to a song: \(stale.count)")
        for p in stale.prefix(10) { out.append("    \(p)") }
        let unreadable = tracks.filter { $0.readError != nil }
        let untagged = tracks.filter { $0.tags.artist == nil && $0.tags.title == nil }
        out.append("Files whose tags couldn't be read: \(unreadable.count) · files without artist+title tags: \(untagged.count) · without genre: \(tracks.filter { $0.tags.genre == nil }.count)")
        for t in unreadable.prefix(5) { out.append("    \(t.path): \(t.readError ?? "")") }
        let sameFormat = songs.filter(\.hasSameFormatDuplicates)
        let verdicts = Dictionary(grouping: st.checks.values, by: { "\($0.verdict.rawValue)\($0.resolvedByUser ? " (you decided)" : "")" }).mapValues(\.count)
        out.append("Songs with 2+ files of the same format: \(sameFormat.count)")
        out.append("Compared by sound: \(st.checks.count) — " + verdicts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))
        out.append("Needs you (sidebar badge): \(flaggedSongs.count) — not compared: \(flaggedSongs.filter { st.checks[$0.id] == nil }.count), uncertain: \(flaggedSongs.filter { st.checks[$0.id] != nil }.count)")
        out.append("Split versions: \(Set(st.variants.values).count) labels on \(st.variants.count) files · tag corrections: \(st.tagOverrides.count)")
        out.append("Groups: \(st.groupSet?.name ?? "none") · grouped songs: \(st.songGroups.count) · suggestions: \(groupSuggestions.count)")
        out.append("Playlists: " + st.playlists.map { "\($0.name) (\($0.songIDs.count))" }.joined(separator: ", "))
        if let plan = pendingPlan { out.append("Pending build plan: \(plan.actions.count) actions, flagged \(plan.flaggedSongIDs.count)") }
        out.append("")
        out.append("First songs that need you:")
        for song in flaggedSongs.prefix(15) {
            let c = st.checks[song.id]
            out.append("• \(song.displayArtist) — \(song.displayTitle) [\(c.map { "\($0.verdict.rawValue)\($0.resolvedByUser ? ", decided" : "")" } ?? "not compared")]")
            if let c { out.append("    \(c.summary)") }
            for t in song.tracks {
                out.append("    \(t.format.label) \(t.duration.map(VersionChecker.clock) ?? "?") \(t.path)")
            }
        }
        if !lastErrors.isEmpty {
            out.append("")
            out.append("Last issues (\(lastErrors.count)):")
            out.append(contentsOf: lastErrors.prefix(50).map { "  \($0)" })
        }
        out.append("")
        out.append("Status: \(status)")
        return out.joined(separator: "\n")
    }

    func copyToClipboard(_ text: String, what: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        status = "\(what) copied — paste it in the chat"
    }

    // MARK: Reorganise (folder structure changed)

    /// Works out which library files need to move for the current settings.
    func prepareReorganise() {
        guard let roots else { status = "Choose the \(librariesName) in Setup first."; return }
        let songs = self.songs, st = state
        let rule = st.rule
        run("Working out the new structure") { _ in
            Reorganizer.plan(songs: songs, state: st, rule: rule, roots: roots)
        } done: { plan in
            if plan.moves.isEmpty {
                try? self.store.update { s in s.appliedRule = s.rule; s.appliedGroups = s.songGroups }
                self.status = "Everything is already in the right place."
                self.objectWillChange.send()
            } else {
                self.pendingReorganise = plan
            }
        }
    }

    func applyReorganise() {
        guard let plan = pendingReorganise else { return }
        pendingReorganise = nil
        let roots = self.roots
        let previousRule = state.appliedRule, previousGroups = state.appliedGroups
        run("Moving \(plan.moves.count) files") { report in
            let result = Reorganizer.run(plan.moves) { d, t in report(Double(d) / Double(max(t, 1)) * 0.9) }
            let crates = Reorganizer.updateSeratoCrates(for: result.done)
            if let roots {
                Reorganizer.removeEmptyFolders(under: roots.best)
                if let mp3 = roots.mp3 { Reorganizer.removeEmptyFolders(under: mp3) }
            }
            return ReorganiseOutcome(result: result, crates: crates)
        } done: { outcome in
            var result = outcome.result
            result.previousRule = previousRule
            result.previousGroups = previousGroups
            self.recordMoves(result, undo: false)
            self.issues = (outcome.result.failed ?? []).map {
                Issue(kind: .move, path: $0.from, message: "couldn't be moved to \($0.to)", move: $0)
            }
            self.lastReorganiseSummary = "Moved \(outcome.result.done.count) files"
                + (outcome.crates > 0 ? ", updated \(outcome.crates) Serato crate\(outcome.crates == 1 ? "" : "s")" : "")
                + (outcome.result.errors.isEmpty ? "." : ". \(outcome.result.errors.count) couldn't be moved.")
            self.status = self.lastReorganiseSummary ?? ""
        }
    }

    func undoLastReorganise() {
        guard let last = state.lastReorganise else { return }
        let moves = Reorganizer.undoMoves(last)
        let roots = self.roots
        run("Putting \(moves.count) files back") { report in
            let result = Reorganizer.run(moves) { d, t in report(Double(d) / Double(max(t, 1))) }
            let crates = Reorganizer.updateSeratoCrates(for: result.done)
            if let roots {
                Reorganizer.removeEmptyFolders(under: roots.best)
                if let mp3 = roots.mp3 { Reorganizer.removeEmptyFolders(under: mp3) }
            }
            return ReorganiseOutcome(result: result, crates: crates)
        } done: { outcome in
            self.recordMoves(outcome.result, undo: true)
            self.issues = (outcome.result.failed ?? []).map {
                Issue(kind: .move, path: $0.from, message: "couldn't be moved back to \($0.to)", move: $0)
            }
            self.lastReorganiseSummary = nil
            self.status = "Undone: \(outcome.result.done.count) files are back where they were."
        }
    }

    private func recordMoves(_ result: ReorganiseResult, undo: Bool) {
        try? store.update { s in
            for m in result.done {
                if m.library == .best { s.bestPath[m.songID] = m.to } else { s.mp3Path[m.songID] = m.to }
            }
            if undo {
                s.appliedRule = s.lastReorganise?.previousRule
                s.appliedGroups = s.lastReorganise?.previousGroups
                s.lastReorganise = nil
            } else {
                s.lastReorganise = result
                s.appliedRule = s.rule
                s.appliedGroups = s.songGroups
            }
        }
        refreshDerived()
    }

    /// One rekordbox XML with every playlist, pointing at the current library files.
    func exportAllPlaylistsForRekordbox(version: ExportVersion, to folder: URL) {
        guard let tools else { return }
        let exporter = Exporter(tools: tools)
        let st = state, songs = self.songs
        run("Exporting all playlists") { report in
            var lists: [(name: String, entries: [RekordboxXML.Entry])] = []
            var convert: [PlannedAction] = []
            for p in st.playlists {
                let (items, toConvert) = exporter.items(for: p, version: version, songs: songs, state: st)
                convert += toConvert
                lists.append(("\(p.name) (\(version.short))", items.map { RekordboxXML.Entry(path: $0.path, artist: $0.artist, title: $0.title,
                                                                      album: $0.album, genre: st.songGroups[$0.songID] ?? $0.genre) }))
            }
            if !convert.isEmpty { _ = Executor(tools: tools).run(convert) { d, t in report(Double(d) / Double(max(t, 1))) } }
            let url = folder.appendingPathComponent("OYK rekordbox (\(version.short)).xml")
            try RekordboxXML.write(playlists: lists, to: url)
            return url.path
        } done: { path in
            self.status = "Exported all playlists to \(path)"
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    // MARK: Groups (your own genres)

    func refreshGroupSuggestions() {
        guard let set = state.groupSet else { groupSuggestions = [:]; return }
        groupSuggestions = GroupSuggester.suggest(songs: songs, assigned: state.songGroups, set: set,
                                                  artistTags: state.artistTags)
    }

    private func updateGroups(_ change: (inout LibraryState) -> Void) {
        try? store.update(change)
        rows = songs.map { SongRow($0, state: store.state) }
        rowByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        updateStats()
        refreshGroupSuggestions()
    }

    func chooseGroupSet(_ set: GroupSet) {
        updateGroups { $0.groupSet = set }
    }

    func addGroup(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        updateGroups { s in
            if s.groupSet == nil { s.groupSet = StarterSets.empty }
            if !(s.groupSet!.groups.contains(n)) { s.groupSet!.groups.append(n) }
        }
    }

    func renameGroup(_ old: String, to new: String) {
        let n = new.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != old else { return }
        updateGroups { s in
            guard var set = s.groupSet, let i = set.groups.firstIndex(of: old) else { return }
            set.groups[i] = n
            set.rules = set.rules.map { $0.group == old ? GroupRule($0.keyword, n) : $0 }
            s.groupSet = set
            for (id, g) in s.songGroups where g == old { s.songGroups[id] = n }
        }
    }

    func deleteGroup(_ name: String) {
        updateGroups { s in
            s.groupSet?.groups.removeAll { $0 == name }
            s.groupSet?.rules.removeAll { $0.group == name }
            for (id, g) in s.songGroups where g == name { s.songGroups[id] = nil }
        }
    }

    func moveGroups(from: IndexSet, to: Int) {
        updateGroups { $0.groupSet?.groups.move(fromOffsets: from, toOffset: to) }
    }

    /// nil removes the group.
    func setGroup(_ songIDs: [String], to group: String?) {
        updateGroups { s in for id in songIDs { s.songGroups[id] = group } }
        if let group { status = "\(songIDs.count) song\(songIDs.count == 1 ? "" : "s") → \(group)" }
    }

    func acceptGroupSuggestions(_ ids: [String]? = nil) {
        let picks = (ids ?? Array(groupSuggestions.keys)).compactMap { id in groupSuggestions[id].map { (id, $0.group) } }
        updateGroups { s in for (id, g) in picks { s.songGroups[id] = g } }
        status = "Grouped \(picks.count) songs"
    }

    /// Asks MusicBrainz how artists without a suggestion are tagged (1 per second).
    func lookUpArtistsOnline() {
        guard !lookingUpArtists else { return }
        var seen = Set<String>()
        var names: [(key: String, name: String)] = []
        for s in songs where state.songGroups[s.id] == nil && groupSuggestions[s.id] == nil {
            let key = GroupSuggester.artistKey(s.displayArtist)
            guard state.artistTags[key] == nil, !key.isEmpty, seen.insert(key).inserted else { continue }
            names.append((key, Identity.mainArtist(s.displayArtist)))
        }
        guard !names.isEmpty else { status = "No artists left to look up."; return }
        lookingUpArtists = true
        progress = 0
        Task {
            var found: [String: [String]] = [:]
            for (i, a) in names.enumerated() {
                if !lookingUpArtists { break }
                status = "Looking up artists online… \(i + 1)/\(names.count) (\(a.name))"
                found[a.key] = (try? await MusicBrainz.artistTags(a.name)) ?? []
                progress = Double(i + 1) / Double(names.count)
                if i % 25 == 24 || i == names.count - 1 {
                    let batch = found
                    updateGroups { s in for (k, v) in batch { s.artistTags[k] = v } }
                    found = [:]
                }
                try? await Task.sleep(nanoseconds: 1_100_000_000)   // MusicBrainz asks for max 1 request/second
            }
            if !found.isEmpty { let batch = found; updateGroups { s in for (k, v) in batch { s.artistTags[k] = v } } }
            lookingUpArtists = false
            progress = nil
            status = "Online lookup done — \(groupSuggestions.count) suggestions"
        }
    }

    func stopArtistLookup() { lookingUpArtists = false }

    /// Undo a split: the files count as one song again.
    func mergeVersions(_ paths: [String]) {
        try? store.update { s in for p in paths { s.variants[p] = nil } }
        songs = store.songs
    }

    // MARK: Playlists

    @discardableResult
    func importSeratoCrate(_ url: URL) -> UUID? {
        do {
            let paths = try SeratoCrate.read(url)
            // A crate in <root>/_Serato_/Subcrates/ stores paths relative to <root>.
            let base = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let r = PlaylistMatcher.match(paths: paths, base: base, songs: songs)
            let name = url.deletingPathExtension().lastPathComponent
            let playlist = Playlist(name: name, songIDs: r.songIDs)
            try store.update { $0.playlists.append(playlist) }
            status = "Imported “\(name)”: \(r.songIDs.count) songs" + (r.missing.isEmpty ? "" : ", \(r.missing.count) not found in your sources")
            issues = r.missing.map {
                Issue(kind: .playlistMatch, path: $0, message: "not found in your sources", playlistID: playlist.id)
            }
            objectWillChange.send()
            return playlist.id
        } catch {
            status = "Couldn't read crate: \(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    func addToPlaylist(_ songIDs: [String], playlistID: UUID?, newName: String? = nil) -> UUID {
        var resultID = playlistID ?? UUID()
        try? store.update { s in
            if let id = playlistID, let i = s.playlists.firstIndex(where: { $0.id == id }) {
                for sid in songIDs where !s.playlists[i].songIDs.contains(sid) { s.playlists[i].songIDs.append(sid) }
            } else {
                let existing = Set(s.playlists.map(\.name))
                var name = newName ?? "New playlist"
                var n = 2
                while existing.contains(name) { name = (newName ?? "New playlist") + " \(n)"; n += 1 }
                let p = Playlist(name: name, songIDs: songIDs)
                resultID = p.id
                s.playlists.append(p)
            }
        }
        if let id = playlistID, songIDs.count > 0 {
            let name = state.playlists.first { $0.id == id }?.name ?? ""
            status = "Added \(songIDs.count) song\(songIDs.count == 1 ? "" : "s") to “\(name)”"
        }
        objectWillChange.send()
        return resultID
    }

    func removeFromPlaylist(_ playlistID: UUID, songIDs: Set<String>) {
        try? store.update { s in
            if let i = s.playlists.firstIndex(where: { $0.id == playlistID }) {
                s.playlists[i].songIDs.removeAll { songIDs.contains($0) }
            }
        }
        objectWillChange.send()
    }

    func renamePlaylist(_ id: UUID, to name: String) {
        try? store.update { s in
            if let i = s.playlists.firstIndex(where: { $0.id == id }) { s.playlists[i].name = name }
        }
        objectWillChange.send()
    }

    func deletePlaylist(_ id: UUID) {
        try? store.update { $0.playlists.removeAll { $0.id == id } }
        objectWillChange.send()
    }

    enum ExportTarget: String, CaseIterable, Identifiable {
        case m3u = "Playlist file (.m3u8)"
        case serato = "Serato crate"
        case rekordbox = "rekordbox XML"
        case folder = "Copy files to a folder / stick"
        var id: String { rawValue }
    }

    func export(_ playlist: Playlist, version: ExportVersion, target: ExportTarget, destination: URL?) {
        guard let tools else { return }
        let exporter = Exporter(tools: tools)
        let (items, toConvert) = exporter.items(for: playlist, version: version, songs: songs, state: state)
        // Name the export after its quality, so Best and MP3 versions can live side by side.
        let playlist: Playlist = { var p = playlist; p.name = "\(p.name) (\(version.short))"; return p }()
        run("Exporting “\(playlist.name)”") { report in
            if !toConvert.isEmpty {
                _ = Executor(tools: tools).run(toConvert) { d, t in report(Double(d) / Double(max(t, 1)) * 0.5) }
            }
            switch target {
            case .m3u:
                return try exporter.writeM3U(playlist, items: items, to: destination!).path
            case .serato:
                return try exporter.writeSeratoCrate(playlist, items: items).path
            case .rekordbox:
                let entries = items.map { RekordboxXML.Entry(path: $0.path, artist: $0.artist, title: $0.title,
                                                             album: $0.album, genre: $0.genre) }
                let url = destination!.appendingPathComponent(NamingRule.sanitise(playlist.name) + ".xml")
                try RekordboxXML.write(playlists: [(playlist.name, entries)], to: url)
                return url.path
            case .folder:
                return try exporter.copyToFolder(playlist, items: items, destination: destination!) { d, t in
                    report(0.5 + Double(d) / Double(max(t, 1)) * 0.5)
                }.path
            }
        } done: { path in
            self.status = "Exported to \(path)"
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    // MARK: Background job helper

    func run<T: Sendable>(_ label: String,
                                  work: @escaping @Sendable (@escaping @Sendable (Double) -> Void) throws -> T,
                                  done: @escaping @MainActor (T) -> Void) {
        guard !busy else { return }
        status = label + "…"
        progress = 0
        Task.detached(priority: .userInitiated) {
            // Progress is reported per file; only redraw when it moved at least half a percent.
            let last = ProgressThrottle()
            let report: @Sendable (Double) -> Void = { p in
                guard last.shouldReport(p) else { return }
                Task { @MainActor in self.progress = p }
            }
            do {
                let result = try work(report)
                await MainActor.run {
                    self.progress = nil
                    done(result)
                }
            } catch {
                await MainActor.run {
                    self.progress = nil
                    self.status = "Failed: \(error.localizedDescription)"
                }
            }
        }
    }
}
