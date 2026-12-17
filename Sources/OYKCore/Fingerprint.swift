import Foundation

/// Acoustic fingerprint (Chromaprint): ~8 values per second of audio.
public struct Fingerprint: Codable, Sendable {
    public var values: [UInt32]
    public var duration: Double

    /// Seconds of audio per fingerprint value (Chromaprint's default config).
    public static let itemDuration = 0.1238
}

public enum FingerprintError: Error, LocalizedError {
    case noTool, failed(String)
    public var errorDescription: String? {
        switch self {
        case .noTool: return "Comparing by sound needs Chromaprint. Install it in Terminal with: brew install chromaprint"
        case .failed(let s): return "Fingerprint failed: \(s)"
        }
    }
}

public struct Fingerprinter: Sendable {
    public let tools: Tools
    /// Only the first 15 minutes are fingerprinted — enough for DJ tracks.
    public var maxSeconds = 900

    public init(tools: Tools) { self.tools = tools }

    /// Uses `fpcalc` (brew install chromaprint) when present, otherwise ffmpeg's
    /// chromaprint muxer if this ffmpeg build has it.
    public func fingerprint(_ path: String, duration: Double?) throws -> Fingerprint {
        if let fpcalc = tools.fpcalc {
            let r = try Shell.run(fpcalc, ["-raw", "-json", "-length", String(maxSeconds), path])
            guard r.status == 0,
                  let json = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any],
                  let raw = json["fingerprint"] as? [NSNumber]
            else { throw FingerprintError.failed(String(r.stderr.suffix(300))) }
            let d = (json["duration"] as? NSNumber)?.doubleValue ?? duration ?? 0
            return Fingerprint(values: raw.map { UInt32(truncatingIfNeeded: $0.int64Value) }, duration: d)
        }
        let r = try Shell.run(tools.ffmpeg, ["-v", "error", "-nostdin", "-i", path, "-t", String(maxSeconds),
                                             "-f", "chromaprint", "-fp_format", "raw", "-"])
        guard r.status == 0, r.stdout.count >= 4 else {
            throw r.stderr.contains("chromaprint") ? FingerprintError.noTool : FingerprintError.failed(String(r.stderr.suffix(300)))
        }
        var values = [UInt32](repeating: 0, count: r.stdout.count / 4)
        _ = values.withUnsafeMutableBytes { r.stdout.copyBytes(to: $0) }
        return Fingerprint(values: values.map { UInt32(littleEndian: $0) }, duration: duration ?? 0)
    }
}

/// How two recordings relate.
public struct Comparison: Codable, Hashable, Sendable {
    public var a: String            // path
    public var b: String            // path
    public var similarity: Double   // 0.5 ≈ unrelated, 1.0 = identical audio
    public var offset: Double       // seconds b is shifted against a
    public var lengthDifference: Double   // b - a, seconds
    /// Time ranges (in b's timeline) where the audio differs from a.
    public var differences: [ClosedRange<Double>]

    public var sameRecording: Bool { similarity >= SoundCompare.sameThreshold }
}

public enum SoundCompare {
    public static let sameThreshold = 0.85
    public static let differentThreshold = 0.65
    /// Same recording and lengths within this many seconds → a true duplicate.
    public static let lengthTolerance = 4.0

    /// Best alignment of two fingerprints within ±maxOffset values (~±15 s).
    public static func compare(_ a: Fingerprint, _ b: Fingerprint, pathA: String, pathB: String,
                               maxOffset: Int = 120) -> Comparison {
        let x = a.values, y = b.values
        var best = (score: 0.0, offset: 0)
        for off in -maxOffset...maxOffset {
            let (xs, ys) = off >= 0 ? (off, 0) : (0, -off)
            let n = min(x.count - xs, y.count - ys)
            if n < 50 { continue }
            var bits = 0
            for i in 0..<n { bits += (x[xs + i] ^ y[ys + i]).nonzeroBitCount }
            let score = 1 - Double(bits) / Double(32 * n)
            if score > best.score { best = (score, off) }
        }
        let item = Fingerprint.itemDuration
        let differences = differingRanges(x, y, offset: best.offset)
        return Comparison(a: pathA, b: pathB, similarity: best.score, offset: Double(best.offset) * item,
                          lengthDifference: b.duration - a.duration, differences: differences)
    }

    /// Sliding 5-second windows; returns where they stop matching, in b's time.
    static func differingRanges(_ x: [UInt32], _ y: [UInt32], offset: Int) -> [ClosedRange<Double>] {
        let item = Fingerprint.itemDuration
        let window = 40
        let (xs, ys) = offset >= 0 ? (offset, 0) : (0, -offset)
        var ranges: [ClosedRange<Double>] = []
        var start: Int? = nil
        var j = 0
        while ys + j < y.count {
            let i = xs + j
            var matches = false
            if i + window <= x.count, ys + j + window <= y.count {
                var bits = 0
                for k in 0..<window { bits += (x[i + k] ^ y[ys + j + k]).nonzeroBitCount }
                matches = 1 - Double(bits) / Double(32 * window) >= 0.75
            }
            if !matches, start == nil { start = ys + j }
            if matches, let s = start {
                if ys + j - s > window / 2 { ranges.append(Double(s) * item...Double(ys + j) * item) }
                start = nil
            }
            j += window / 2
        }
        if let s = start, y.count - s > window / 2 {
            ranges.append(Double(s) * item...Double(y.count) * item)
        }
        return ranges
    }
}

// MARK: - Checking a song's files

public enum Verdict: String, Codable, Sendable {
    case identical          // same recording, same length → OYK keeps the best copy
    case differentVersions  // different recordings → OYK keeps them as separate songs
    case uncertain          // needs a listen
}

public struct SongCheck: Codable, Hashable, Sendable {
    public var songID: String
    public var verdict: Verdict
    /// Groups of paths that are the same recording. First group holds the best copy.
    public var groups: [[String]]
    public var comparisons: [Comparison]
    /// One-line explanation in plain words.
    public var summary: String
    public var resolvedByUser = false

    public init(songID: String, verdict: Verdict, groups: [[String]], comparisons: [Comparison],
                summary: String, resolvedByUser: Bool = false) {
        self.songID = songID; self.verdict = verdict; self.groups = groups
        self.comparisons = comparisons; self.summary = summary; self.resolvedByUser = resolvedByUser
    }
}

public enum VersionChecker {
    /// Compares every file of a song against the best copy, then groups them.
    public static func check(_ song: Song, fingerprints: [String: Fingerprint]) -> SongCheck {
        let ordered = song.tracks.sorted { $0.qualityScore > $1.qualityScore }
        var groups: [[Track]] = []
        var comparisons: [Comparison] = []
        var uncertain = false
        var notes: [String] = []

        for t in ordered {
            guard let fp = fingerprints[t.path] else { continue }
            var placed = false
            for gi in groups.indices {
                let rep = groups[gi][0]
                guard let rfp = fingerprints[rep.path] else { continue }
                let c = SoundCompare.compare(rfp, fp, pathA: rep.path, pathB: t.path)
                comparisons.append(c)
                if c.sameRecording && abs(c.lengthDifference) <= SoundCompare.lengthTolerance {
                    groups[gi].append(t); placed = true; break
                }
                if c.similarity >= SoundCompare.differentThreshold || c.sameRecording {
                    // Same sound but different length, or in-between similarity.
                    uncertain = true
                    notes.append(describe(c, rep: rep, other: t))
                    groups[gi].append(t); placed = true; break
                }
            }
            if !placed { groups.append([t]) }
        }

        let verdict: Verdict
        let summary: String
        if uncertain {
            verdict = .uncertain
            summary = notes.first ?? "These files are similar but not identical."
        } else if groups.count > 1 {
            verdict = .differentVersions
            summary = "\(groups.count) different recordings — kept as separate songs."
        } else {
            verdict = .identical
            summary = "Same recording \(ordered.count)× — OYK keeps the best copy."
        }
        return SongCheck(songID: song.id, verdict: verdict, groups: groups.map { $0.map(\.path) },
                         comparisons: comparisons, summary: summary)
    }

    static func describe(_ c: Comparison, rep: Track, other: Track) -> String {
        let name = other.fileName
        let d = c.lengthDifference
        if c.sameRecording {
            let where_ = c.differences.first.map { " — differs from \(clock($0.lowerBound))" } ?? ""
            if d > 0 { return "Same recording, but “\(name)” is \(clock(d)) longer\(where_). Extended version?" }
            return "Same recording, but “\(name)” is \(clock(-d)) shorter\(where_). Edit or incomplete file?"
        }
        return "“\(name)” sounds partly the same (\(Int(c.similarity * 100))% match) — remix or different mix?"
    }

    public static func clock(_ s: Double) -> String {
        let t = Int(s.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
