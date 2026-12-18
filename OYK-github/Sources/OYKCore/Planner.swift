import Foundation

/// How a file gets into a library.
public enum ActionKind: String, Codable, Sendable {
    case copy           // already the right format
    case toAIFF         // WAV/ALAC → AIFF (lossless, tags work on CDJs)
    case toMP3          // anything → MP3 320
}

public struct PlannedAction: Codable, Hashable, Identifiable, Sendable {
    public var id: String { destination }
    public var songID: String
    public var kind: ActionKind
    public var source: String
    public var destination: String
    public var library: LibraryKind
    public var sourceBitDepth: Int? = nil
    /// Tags to write into the new file (corrected tags); nil = keep the source's tags.
    public var metadata: [String: String]? = nil
}

public enum LibraryKind: String, Codable, Sendable { case best, mp3 }

public struct LibraryRoots: Codable, Hashable, Sendable {
    public var best: URL
    /// nil = no MP3 library (it's optional).
    public var mp3: URL?
    public init(best: URL, mp3: URL? = nil) { self.best = best; self.mp3 = mp3 }
}

public struct Plan: Codable, Sendable {
    public var actions: [PlannedAction]
    /// Songs with two+ files of the same format — the user should review these.
    public var flaggedSongIDs: [String]
    /// Final paths per song, used to re-point playlists.
    public var bestPathBySong: [String: String]
    public var mp3PathBySong: [String: String]
}

/// Builds the copy/convert plan. Never touches the source files.
public struct Planner: Sendable {
    public var rule: NamingRule
    public var roots: LibraryRoots
    /// Optional manual choice from the duplicate review: songID → path to use as "best".
    public var chosenBest: [String: String]
    /// path → version label (see LibraryState.variants).
    public var variants: [String: String]
    /// path → corrected tags to write into the library copies.
    public var tagOverrides: [String: TrackTags]
    /// songID → your group; written as the genre tag and usable as {group} in the rule.
    public var groups: [String: String]
    /// Library files that already belong to other songs (lowercased paths). A new song never
    /// gets one of these names, so it can't be linked to another song's file by mistake.
    public var takenPaths: Set<String>

    public init(rule: NamingRule, roots: LibraryRoots, chosenBest: [String: String] = [:],
                variants: [String: String] = [:], tagOverrides: [String: TrackTags] = [:],
                groups: [String: String] = [:], takenPaths: Set<String> = []) {
        self.rule = rule; self.roots = roots; self.chosenBest = chosenBest
        self.variants = variants; self.tagOverrides = tagOverrides; self.groups = groups
        self.takenPaths = takenPaths
    }

    /// The best copy's tags, written out explicitly when they were corrected
    /// (so the MP3 made from another file carries the same tags too).
    func metadata(for song: Song, best: Track) -> [String: String]? {
        let group = groups[song.id]
        guard group != nil || song.tracks.contains(where: { tagOverrides[$0.path] != nil }) else { return nil }
        let t = best.tags
        var m: [String: String] = [:]
        if let v = t.artist { m["artist"] = v }
        if let v = t.title { m["title"] = v }
        if let v = t.album { m["album"] = v }
        if let v = group ?? t.genre { m["genre"] = v }
        if let v = t.year { m["date"] = v }
        return m
    }

    public func plan(_ songs: [Song]) -> Plan {
        var actions: [PlannedAction] = []
        var flagged: [String] = []
        var bestPaths: [String: String] = [:], mp3Paths: [String: String] = [:]
        var usedPaths = takenPaths

        func unique(_ base: String, _ ext: String) -> String {
            var candidate = base + "." + ext
            var n = 2
            while usedPaths.contains(candidate.lowercased()) {
                candidate = base + " (\(n))." + ext; n += 1
            }
            usedPaths.insert(candidate.lowercased())
            return candidate
        }

        for song in songs {
            if song.hasSameFormatDuplicates { flagged.append(song.id) }
            let best = chosenBest[song.id].flatMap { p in song.tracks.first { $0.path == p } } ?? song.best
            let rel = rule.relativePath(for: song, variant: song.tracks.lazy.compactMap { variants[$0.path] }.first,
                                        group: groups[song.id])

            // Best library: lossless stays lossless (FLAC/AIFF as-is, WAV/ALAC → AIFF);
            // MP3 stays MP3; other lossy formats (OGG, WMA, AAC) become MP3.
            let (bestKind, bestExt): (ActionKind, String) = switch best.format {
            case .flac: (.copy, "flac")
            case .aiff: (.copy, "aiff")
            case .wav, .alac: (.toAIFF, "aiff")
            case .mp3: (.copy, "mp3")
            default: (.toMP3, "mp3")
            }
            let bestDest = unique(roots.best.appendingPathComponent(rel).path, bestExt)
            let meta = metadata(for: song, best: best)
            actions.append(PlannedAction(songID: song.id, kind: bestKind, source: best.path,
                                         destination: bestDest, library: .best,
                                         sourceBitDepth: best.bitDepth, metadata: meta))
            bestPaths[song.id] = bestDest

            // MP3 library (optional): reuse an existing MP3 only if nothing lossless exists or
            // it's 320k; otherwise encode a fresh 320 from the best copy.
            guard let mp3Root = roots.mp3 else { continue }
            let mp3Dest = unique(mp3Root.appendingPathComponent(rel).path, "mp3")
            if let mp3 = song.bestMP3, (!best.format.isLossless || (mp3.bitRate ?? 0) >= 300_000) {
                actions.append(PlannedAction(songID: song.id, kind: .copy, source: mp3.path,
                                             destination: mp3Dest, library: .mp3, metadata: meta))
            } else {
                actions.append(PlannedAction(songID: song.id, kind: .toMP3, source: best.path,
                                             destination: mp3Dest, library: .mp3, metadata: meta))
            }
            mp3Paths[song.id] = mp3Dest
        }
        return Plan(actions: actions, flaggedSongIDs: flagged,
                    bestPathBySong: bestPaths, mp3PathBySong: mp3Paths)
    }
}
