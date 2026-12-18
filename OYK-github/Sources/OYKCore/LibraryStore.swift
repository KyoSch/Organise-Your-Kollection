import Foundation

/// Everything OYK remembers between launches. Stored as JSON in
/// ~/Library/Application Support/OYK/library.json — easy to back up or inspect.
public struct LibraryState: Codable, Sendable {
    public var bestRoot: String?
    public var mp3Root: String?
    public var rule: NamingRule = .default
    public var tracks: [Track] = []
    /// songID → date it entered the library (sortable "date added").
    public var dateAdded: [String: Date] = [:]
    /// songID → path in the best / MP3 library once filed.
    public var bestPath: [String: String] = [:]
    public var mp3Path: [String: String] = [:]
    public var playlists: [Playlist] = []
    /// Sound-comparison results per song ID.
    public var checks: [String: SongCheck] = [:]
    /// path → version label, for files that turned out to be a different version.
    public var variants: [String: String] = [:]
    /// songID → path the user picked as the copy to keep.
    public var chosenBest: [String: String] = [:]
    /// path → corrected tags (e.g. from AcoustID). Source files are never edited;
    /// the corrected tags are written into the library copies.
    public var tagOverrides: [String: TrackTags] = [:]
    /// Your groups (nil until you pick a starter set).
    public var groupSet: GroupSet? = nil
    /// songID → group. One group per song.
    public var songGroups: [String: String] = [:]
    /// Normalised artist → tags found online (MusicBrainz), used for suggestions.
    public var artistTags: [String: [String]] = [:]
    /// Structure the library files are currently in (set by build/reorganise).
    public var appliedRule: NamingRule? = nil
    /// Group per song at the last build/reorganise — to notice when groups change.
    public var appliedGroups: [String: String]? = nil
    /// Last reorganise, so it can be undone.
    public var lastReorganise: ReorganiseResult? = nil
    /// Song key → song key: the same recording found under another title (matched by sound).
    public var aliases: [String: String] = [:]
    /// The MP3 library is optional. On by default (also for existing setups).
    public var mp3Enabled: Bool = true

    public init() {}

    /// Tracks with tag corrections applied.
    public var effectiveTracks: [Track] {
        guard !tagOverrides.isEmpty else { return tracks }
        return tracks.map { t in
            guard let o = tagOverrides[t.path] else { return t }
            var t = t
            t.tags = TrackTags(artist: o.artist ?? t.tags.artist, title: o.title ?? t.tags.title,
                               album: o.album ?? t.tags.album, genre: o.genre ?? t.tags.genre, year: o.year ?? t.tags.year)
            return t
        }
    }

    enum CodingKeys: String, CodingKey {
        case bestRoot, mp3Root, rule, tracks, dateAdded, bestPath, mp3Path, playlists, checks, variants, chosenBest, tagOverrides, groupSet, songGroups, artistTags, appliedRule, appliedGroups, lastReorganise, aliases, mp3Enabled
    }

    // Tolerant decoding: older library.json files lack the newer fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bestRoot = (try? c.decodeIfPresent(String.self, forKey: .bestRoot)) ?? nil
        mp3Root = (try? c.decodeIfPresent(String.self, forKey: .mp3Root)) ?? nil
        rule = ((try? c.decodeIfPresent(NamingRule.self, forKey: .rule)) ?? nil) ?? .default
        tracks = ((try? c.decodeIfPresent([Track].self, forKey: .tracks)) ?? nil) ?? []
        dateAdded = ((try? c.decodeIfPresent([String: Date].self, forKey: .dateAdded)) ?? nil) ?? [:]
        bestPath = ((try? c.decodeIfPresent([String: String].self, forKey: .bestPath)) ?? nil) ?? [:]
        mp3Path = ((try? c.decodeIfPresent([String: String].self, forKey: .mp3Path)) ?? nil) ?? [:]
        playlists = ((try? c.decodeIfPresent([Playlist].self, forKey: .playlists)) ?? nil) ?? []
        checks = ((try? c.decodeIfPresent([String: SongCheck].self, forKey: .checks)) ?? nil) ?? [:]
        variants = ((try? c.decodeIfPresent([String: String].self, forKey: .variants)) ?? nil) ?? [:]
        chosenBest = ((try? c.decodeIfPresent([String: String].self, forKey: .chosenBest)) ?? nil) ?? [:]
        tagOverrides = ((try? c.decodeIfPresent([String: TrackTags].self, forKey: .tagOverrides)) ?? nil) ?? [:]
        groupSet = (try? c.decodeIfPresent(GroupSet.self, forKey: .groupSet)) ?? nil
        songGroups = ((try? c.decodeIfPresent([String: String].self, forKey: .songGroups)) ?? nil) ?? [:]
        artistTags = ((try? c.decodeIfPresent([String: [String]].self, forKey: .artistTags)) ?? nil) ?? [:]
        appliedRule = (try? c.decodeIfPresent(NamingRule.self, forKey: .appliedRule)) ?? nil
        appliedGroups = (try? c.decodeIfPresent([String: String].self, forKey: .appliedGroups)) ?? nil
        lastReorganise = (try? c.decodeIfPresent(ReorganiseResult.self, forKey: .lastReorganise)) ?? nil
        aliases = ((try? c.decodeIfPresent([String: String].self, forKey: .aliases)) ?? nil) ?? [:]
        mp3Enabled = ((try? c.decodeIfPresent(Bool.self, forKey: .mp3Enabled)) ?? nil) ?? true
    }

    /// After a rescan, songs can get a new identity (e.g. tags that couldn't be read before
    /// now can). This carries everything keyed by song over to the new identity, matched
    /// through the files the songs consist of.
    @discardableResult
    public mutating func remapSongIDs(old: [Song], new: [Song]) -> [LostPlaylistEntry] {
        var oldByPath: [String: String] = [:]
        for s in old { for t in s.tracks { oldByPath[t.path] = s.id } }
        var map: [String: String] = [:]
        for s in new {
            for t in s.tracks {
                if let o = oldByPath[t.path], map[o] == nil, o != s.id { map[o] = s.id }
            }
        }
        // Playlist entries whose song disappeared entirely (e.g. a temporary file that's now skipped).
        let newIDs = Set(new.map(\.id))
        let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var lost: [LostPlaylistEntry] = []
        for i in playlists.indices {
            for id in playlists[i].songIDs where map[id] == nil && !newIDs.contains(id) {
                if let song = oldByID[id] {
                    lost.append(LostPlaylistEntry(playlistID: playlists[i].id, songID: id,
                                                  name: "\(song.displayArtist) - \(song.displayTitle)",
                                                  path: song.best.path))
                }
            }
            let lostIDs = Set(lost.filter { $0.playlistID == playlists[i].id }.map(\.songID))
            playlists[i].songIDs.removeAll { lostIDs.contains($0) }
        }
        guard !map.isEmpty else { return lost }
        func remap<V>(_ d: [String: V]) -> [String: V] {
            var out: [String: V] = [:]
            for (k, v) in d where map[k] == nil { out[k] = v }          // unchanged keys win
            for (k, v) in d { if let n = map[k], out[n] == nil { out[n] = v } }
            return out
        }
        bestPath = remap(bestPath)
        mp3Path = remap(mp3Path)
        dateAdded = remap(dateAdded)
        chosenBest = remap(chosenBest)
        songGroups = remap(songGroups)
        if let g = appliedGroups { appliedGroups = remap(g) }
        checks = remap(checks)
        for (k, var c) in checks where c.songID != k { c.songID = k; checks[k] = c }
        for i in playlists.indices {
            var seen = Set<String>()
            playlists[i].songIDs = playlists[i].songIDs.map { map[$0] ?? $0 }.filter { seen.insert($0).inserted }
        }
        if var last = lastReorganise {
            last.done = last.done.map { m in var m = m; m.songID = map[m.songID] ?? m.songID; return m }
            lastReorganise = last
        }
        return lost
    }

    /// True when the folder structure on disk no longer matches your settings.
    public var structureOutdated: Bool {
        guard !bestPath.isEmpty || !mp3Path.isEmpty else { return false }
        if let applied = appliedRule, applied != rule { return true }
        if rule.template.contains("{group}"), let g = appliedGroups, g != songGroups { return true }
        return false
    }
}

public final class LibraryStore: @unchecked Sendable {
    public private(set) var state: LibraryState
    public let fileURL: URL

    public init(fileURL: URL = LibraryStore.defaultURL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let s = try? LibraryStore.decoder.decode(LibraryState.self, from: data) {
            state = s
        } else {
            state = LibraryState()
        }
    }

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".oyk")
        return base.appendingPathComponent("OYK/library.json")
    }

    private var pendingSave: DispatchWorkItem?
    private let saveLock = NSLock()

    /// Changes the state and saves shortly after. Many quick changes (★ clicks, group
    /// picks) are written once instead of rewriting the whole library file every time.
    public func update(_ change: (inout LibraryState) -> Void) throws {
        change(&state)
        scheduleSave()
    }

    private func scheduleSave() {
        saveLock.lock(); defer { saveLock.unlock() }
        pendingSave?.cancel()
        let item = DispatchWorkItem { [weak self] in try? self?.save() }
        pendingSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    /// Writes any pending change now (call before quitting).
    public func flush() {
        saveLock.lock()
        let had = pendingSave != nil
        pendingSave?.cancel(); pendingSave = nil
        saveLock.unlock()
        if had { try? save() }
    }

    public func save() throws {
        saveLock.lock(); pendingSave = nil; saveLock.unlock()
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        // Keep one backup of the previous state.
        let backup = fileURL.appendingPathExtension("bak")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: fileURL, to: backup)
        }
        try LibraryStore.encoder.encode(state).write(to: fileURL, options: .atomic)
    }

    public var songs: [Song] { Identity.group(state.effectiveTracks, variants: state.variants, aliases: state.aliases) }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()
}

/// A playlist entry whose song no longer exists after a rescan.
public struct LostPlaylistEntry: Hashable, Sendable {
    public var playlistID: UUID
    public var songID: String
    public var name: String
    public var path: String
}

/// Fingerprints are cached on disk (they take a second per file to compute).
public final class FingerprintCache: @unchecked Sendable {
    private var items: [String: Fingerprint] = [:]
    private let lock = NSLock()
    public let fileURL: URL

    public init(fileURL: URL = LibraryStore.defaultURL.deletingLastPathComponent().appendingPathComponent("fingerprints.json")) {
        self.fileURL = fileURL
        if let d = try? Data(contentsOf: fileURL), let i = try? JSONDecoder().decode([String: Fingerprint].self, from: d) {
            items = i
        }
    }

    static func key(_ t: Track) -> String { "\(t.path)|\(t.fileSize)" }

    public subscript(_ t: Track) -> Fingerprint? {
        get { lock.lock(); defer { lock.unlock() }; return items[Self.key(t)] }
        set { lock.lock(); items[Self.key(t)] = newValue; lock.unlock() }
    }

    public func save() {
        lock.lock(); let copy = items; lock.unlock()
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(copy).write(to: fileURL, options: .atomic)
    }
}

/// Maps playlist/crate track paths onto OYK songs.
public enum PlaylistMatcher {
    /// `paths` may be absolute or relative to `base` (Serato crates on a stick are relative).
    /// Returns matched song IDs in order, plus the paths that couldn't be matched.
    public static func match(paths: [String], base: URL?, songs: [Song]) -> (songIDs: [String], missing: [String]) {
        var byPath: [String: String] = [:]
        var byName: [String: String] = [:]
        // Paths can store "É" as one character or as E + accent; compare in one form.
        func nfc(_ s: String) -> String { s.precomposedStringWithCanonicalMapping }
        for s in songs {
            for t in s.tracks {
                byPath[nfc(t.path)] = s.id
                byName[nfc(t.fileName.lowercased())] = s.id
            }
        }
        var ids: [String] = [], missing: [String] = []
        for p in paths {
            let abs = nfc(p.hasPrefix("/") ? p : (base?.appendingPathComponent(p).path ?? p))
            let name = nfc(URL(fileURLWithPath: p).lastPathComponent.lowercased())
            if let id = byPath[abs] ?? byName[name] {
                if !ids.contains(id) { ids.append(id) }
            } else {
                missing.append(p)
            }
        }
        return (ids, missing)
    }
}
