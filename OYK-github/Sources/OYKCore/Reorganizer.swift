import Foundation

/// One file moving to its new place in the library.
public struct Move: Codable, Hashable, Identifiable, Sendable {
    public var id: String { from }
    public var songID: String
    public var library: LibraryKind
    public var from: String
    public var to: String

    public init(songID: String, library: LibraryKind, from: String, to: String) {
        self.songID = songID; self.library = library; self.from = from; self.to = to
    }
}

public struct ReorganisePlan: Codable, Sendable {
    public var moves: [Move]
    public var unchanged: Int
    /// Library files OYK expected but couldn't find.
    public var missing: [String]
}

public struct ReorganiseResult: Codable, Sendable {
    public var done: [Move]
    public var errors: [String]
    public var date: Date
    /// The structure before this reorganise, restored on undo.
    public var previousRule: NamingRule? = nil
    public var previousGroups: [String: String]? = nil
    /// Moves that failed, so they can be retried.
    public var failed: [Move]? = nil
}

/// Moves library files to match a new folder/file structure. On the same drive a move
/// is just a rename, so this takes seconds — nothing is copied or converted.
public enum Reorganizer {

    public static func plan(songs: [Song], state: LibraryState, rule: NamingRule, roots: LibraryRoots) -> ReorganisePlan {
        let fm = FileManager.default
        var moves: [Move] = []
        var unchanged = 0
        var missing: [String] = []
        var taken = Set<String>()

        // Every current library file that is not going to move blocks its own path.
        var current: [(Song, LibraryKind, String)] = []
        for song in songs {
            if let p = state.bestPath[song.id] { current.append((song, .best, p)) }
            if let p = state.mp3Path[song.id] { current.append((song, .mp3, p)) }
        }

        var proposals: [(Song, LibraryKind, String, String)] = []   // song, lib, from, base (without ext)
        for (song, lib, from) in current {
            guard fm.fileExists(atPath: from) else { missing.append(from); continue }
            let variant = song.tracks.lazy.compactMap { state.variants[$0.path] }.first
            let rel = rule.relativePath(for: song, variant: variant, group: state.songGroups[song.id])
            // No MP3 library set up any more: leave those files where they are.
            guard let root = lib == .best ? roots.best : roots.mp3 else { continue }
            proposals.append((song, lib, from, root.appendingPathComponent(rel).path))
        }
        // Files that stay where they are keep their names.
        for (_, _, from, base) in proposals {
            let ext = (from as NSString).pathExtension
            if from == base + "." + ext { taken.insert(from.lowercased()) }
        }
        for (song, lib, from, base) in proposals {
            let ext = (from as NSString).pathExtension
            if from == base + "." + ext { unchanged += 1; continue }
            var candidate = base + "." + ext
            var n = 2
            while taken.contains(candidate.lowercased())
                    || (fm.fileExists(atPath: candidate) && !current.contains { $0.2 == candidate }) {
                candidate = base + " (\(n))." + ext; n += 1
            }
            taken.insert(candidate.lowercased())
            if candidate == from { unchanged += 1; continue }
            moves.append(Move(songID: song.id, library: lib, from: from, to: candidate))
        }
        return ReorganisePlan(moves: moves, unchanged: unchanged, missing: missing)
    }

    /// Two passes (everything to a temporary name, then to the final name) so files
    /// can swap places safely. Failed moves are put back.
    public static func run(_ moves: [Move], progress: (@Sendable (Int, Int) -> Void)? = nil) -> ReorganiseResult {
        let fm = FileManager.default
        var staged: [(Move, String)] = []
        var errors: [String] = []
        var failed: [Move] = []
        let token = UUID().uuidString.prefix(8)
        for m in moves {
            let tmp = m.from + ".oyk-moving-\(token)"
            do { try fm.moveItem(atPath: m.from, toPath: tmp); staged.append((m, tmp)) }
            catch { errors.append("\(m.from): \(error.localizedDescription)"); failed.append(m) }
        }
        var done: [Move] = []
        for (i, (m, tmp)) in staged.enumerated() {
            do {
                try fm.createDirectory(at: URL(fileURLWithPath: m.to).deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try fm.moveItem(atPath: tmp, toPath: m.to)
                done.append(m)
            } catch {
                try? fm.moveItem(atPath: tmp, toPath: m.from)
                errors.append("\(m.from): \(error.localizedDescription)")
                failed.append(m)
            }
            progress?(i + 1, staged.count)
        }
        return ReorganiseResult(done: done, errors: errors, date: Date(), failed: failed)
    }

    /// The reverse of a finished reorganise.
    public static func undoMoves(_ result: ReorganiseResult) -> [Move] {
        result.done.map { Move(songID: $0.songID, library: $0.library, from: $0.to, to: $0.from) }
    }

    /// Removes folders left empty (only inside the given roots; .DS_Store doesn't count).
    public static func removeEmptyFolders(under root: URL) {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        var dirs: [URL] = []
        for case let url as URL in e where (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            dirs.append(url)
        }
        for dir in dirs.sorted(by: { $0.path.count > $1.path.count }) {
            let items = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? ["?"]
            if items.allSatisfy({ $0 == ".DS_Store" || $0.hasPrefix("._") }) {
                for i in items { try? fm.removeItem(at: dir.appendingPathComponent(i)) }
                try? fm.removeItem(at: dir)
            }
        }
    }

    /// Points every Serato crate on the drive at the new locations. Each changed crate
    /// is backed up first (".oyk-bak"). Returns how many crates changed.
    public static func updateSeratoCrates(for moves: [Move]) -> Int {
        let byVolume = Dictionary(grouping: moves, by: { Exporter.volumeRoot(for: URL(fileURLWithPath: $0.to)).path })
        var changed = 0
        for (volume, vMoves) in byVolume {
            let root = URL(fileURLWithPath: volume)
            func rel(_ p: String) -> String {
                var r = p.hasPrefix(volume) ? String(p.dropFirst(volume.count)) : p
                while r.hasPrefix("/") { r.removeFirst() }
                return r
            }
            let map = Dictionary(vMoves.map { (rel($0.from), rel($0.to)) }, uniquingKeysWith: { a, _ in a })
            let dir = root.appendingPathComponent("_Serato_/Subcrates")
            let crates = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for crate in crates where crate.pathExtension == "crate" {
                if (try? SeratoCrate.rewritePaths(crate, map: map)) == true { changed += 1 }
            }
        }
        return changed
    }
}

extension SeratoCrate {
    /// Replaces track paths in a crate, keeping everything else (columns, sorting) as is.
    public static func rewritePaths(_ url: URL, map: [String: String]) throws -> Bool {
        let d = try Data(contentsOf: url)
        var out = Data()
        var changed = false
        var i = d.startIndex
        while i + 8 <= d.endIndex {
            let tag = String(decoding: d[i..<i + 4], as: UTF8.self)
            let len = Int(d.readUInt32BE(at: i + 4))
            let bodyStart = i + 8, bodyEnd = min(bodyStart + len, d.endIndex)
            if tag == "otrk" {
                var child = Data()
                var j = bodyStart
                while j + 8 <= bodyEnd {
                    let t = String(decoding: d[j..<j + 4], as: UTF8.self)
                    let l = Int(d.readUInt32BE(at: j + 4))
                    let value = d[(j + 8)..<min(j + 8 + l, bodyEnd)]
                    if t == "ptrk" {
                        var path = decodeUTF16BE(value)
                        let lead = path.hasPrefix("/")
                        let key = lead ? String(path.dropFirst()) : path
                        if let new = map[key] { path = (lead ? "/" : "") + new; changed = true }
                        child.appendField("ptrk", utf16: path)
                    } else {
                        child.appendField(t, raw: Data(value))
                    }
                    j += 8 + l
                }
                out.appendField("otrk", children: child)
            } else {
                out.append(d[i..<bodyEnd])
            }
            i = bodyStart + len
        }
        guard changed else { return false }
        let backup = url.appendingPathExtension("oyk-bak")
        try? FileManager.default.removeItem(at: backup)
        try FileManager.default.copyItem(at: url, to: backup)
        try out.write(to: url, options: .atomic)
        return true
    }
}
