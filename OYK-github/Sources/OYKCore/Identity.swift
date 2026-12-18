import Foundation

/// Decides when two files are "the same song".
///
/// Key = normalised main artist + normalised title. Mix names stay part of the
/// title ("Original Mix" ≠ "Extended Mix"), but noise like ISRC codes,
/// "(Explicit)", "2010 Remaster", "(1)" and download-site suffixes is removed.
public enum Identity {

    public static func key(for track: Track) -> String {
        let fullArtist = track.tags.artist ?? fallbackArtist(for: track)
        let artist = mainArtist(fullArtist)
        let title = stripArtistPrefix(track.tags.title ?? fallbackTitle(for: track), artist: fullArtist)
        return normalise(artist) + "|" + normalise(cleanTitle(title))
    }

    /// "INXS - I Need You Tonight" (title field) → "I Need You Tonight", also when doubled
    /// ("INXS - INXS - …"). Only strips when the part before " - " is this track's artist.
    public static func stripArtistPrefix(_ title: String, artist: String) -> String {
        let candidates: Set<String> = [normalise(artist), normalise(mainArtist(artist))]
        var t = title
        for _ in 0..<3 {
            guard let r = t.range(of: " - ") else { break }
            let prefix = String(t[..<r.lowerBound])
            guard candidates.contains(normalise(prefix)) || candidates.contains(normalise(mainArtist(prefix))) else { break }
            let rest = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { break }
            t = rest
        }
        return t
    }

    /// First artist of a collab: "Daft Punk, Todd Edwards" → "Daft Punk".
    public static func mainArtist(_ artist: String) -> String {
        let separators = [",", ";", " & ", " + ", " / ", " feat. ", " feat ", " ft. ", " featuring ",
                          " with ", " x ", " vs ", " vs. ", " and "]
        var result = artist
        for sep in separators {
            if let r = result.range(of: sep, options: .caseInsensitive) {
                result = String(result[..<r.lowerBound])
            }
        }
        // A slash without spaces only separates full names ("Dizzee Rascal∕Armand Van Helden"),
        // never short band names like "AC/DC".
        for sep in ["/", "\u{2215}", "\\"] {
            if let r = result.range(of: sep) {
                let before = result[..<r.lowerBound], after = result[r.upperBound...]
                if before.count >= 4 && (before.contains(" ") || after.contains(" ")) {
                    result = String(before)
                }
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// Strip noise from a title but keep mix/remix names.
    public static func cleanTitle(_ title: String) -> String {
        var t = title
        for re in titleNoise { t = re.replace(in: t) }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// Compiled once — building these per call was the slowest part of grouping big libraries.
    static let titleNoise: [NSRegularExpression] = [
        #"\[[A-Z]{2}[A-Z0-9]{3}\d{7}\]"#,          // ISRC like [GBAAP0200005]
        #"\[[A-Z0-9]{8,}\]"#,                       // other bracketed codes
        #"\((?i:explicit|clean)\)"#,
        #"\(\d\)$"#,                                // " (1)"
        #"(?i)_?spotdown\.org"#,
        #"(?i)\s*-\s*www\.[^\s]+"#,
        #"(?i)\s*-\s*(\d{4}\s*)?remaster(ed)?(\s*\d{4})?"#,
        #"(?i)\((\d{4}\s*)?remaster(ed)?(\s*\d{4})?\)"#,
        #"(?i)\s*\((feat|ft)\.?[^)]*\)"#,
        #"(?i)\s+(feat|ft)\.\s.*$"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    static let leadingTrackNumber = try! NSRegularExpression(pattern: #"^\d{1,3}(\s*[-.]\s*|\s{2,})"#)

    /// Lowercase, strip accents and everything that isn't a letter or digit.
    public static func normalise(_ s: String) -> String {
        // Decompose first so "É" and "E" + combining accent end up the same, then drop the marks.
        let folded = s.decomposedStringWithCanonicalMapping
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let keep = CharacterSet.alphanumerics.subtracting(.nonBaseCharacters)
        return String(folded.unicodeScalars.filter { keep.contains($0) }.map(Character.init)).lowercased()
    }

    /// Without tags: use the parent folder name (the drive is organised per artist).
    public static func fallbackArtist(for track: Track) -> String {
        let fromName = splitArtistTitle(stem(track)).artist
        return fromName ?? track.url.deletingLastPathComponent().lastPathComponent
    }

    public static func fallbackTitle(for track: Track) -> String {
        splitArtistTitle(stem(track)).title
    }

    static func stem(_ track: Track) -> String {
        var s = track.url.deletingPathExtension().lastPathComponent
        s = leadingTrackNumber.replace(in: s)   // "01. " / "014 - " / "01  "
        return s
    }

    /// "Artist - Title" → (Artist, Title). Only splits on the first " - ".
    static func splitArtistTitle(_ s: String) -> (artist: String?, title: String) {
        if let r = s.range(of: " - ") {
            return (String(s[..<r.lowerBound]), String(s[r.upperBound...]))
        }
        return (nil, s)
    }

    /// Group tracks into songs. `variants` (path → label, e.g. "Extended Mix") splits
    /// files that sound different into their own song.
    public static func group(_ tracks: [Track], variants: [String: String] = [:],
                             aliases: [String: String] = [:]) -> [Song] {
        let byKey = Dictionary(grouping: tracks, by: { t -> String in
            var k = key(for: t)
            if let a = aliases[k] { k = a }          // same song found under another title (by sound)
            if let v = variants[t.path], !v.isEmpty { return k + "|" + normalise(v) }
            return k
        })
        return mergeArtistVariants(byKey)
            .map { Song(id: $0.key, tracks: $0.value) }
            .sorted { $0.displayArtist.localizedCaseInsensitiveCompare($1.displayArtist) == .orderedAscending }
    }

    /// "David Guetta & Akon" and "David Guetta Akon" can't be split the same way, so they get
    /// different keys. Same title + one artist key is the start of the other + about the same
    /// length → one song. The shorter artist key wins, so the result is the same every time.
    static func mergeArtistVariants(_ groups: [String: [Track]]) -> [String: [Track]] {
        var byTitle: [String: [String]] = [:]
        for k in groups.keys {
            let parts = k.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[1].isEmpty, !k.hasSuffix("|") else { continue }
            // Keys with a variant label have 3 parts — leave those alone.
            if k.split(separator: "|", omittingEmptySubsequences: false).count > 2 { continue }
            byTitle[String(parts[1]), default: []].append(k)
        }
        var out = groups
        for (_, keys) in byTitle where keys.count > 1 {
            let sorted = keys.sorted { $0.count == $1.count ? $0 < $1 : $0.count < $1.count }
            for (i, short) in sorted.enumerated() {
                guard let shortTracks = out[short] else { continue }
                let shortArtist = String(short.split(separator: "|")[0])
                guard shortArtist.count >= 3 else { continue }
                for long in sorted[(i + 1)...] {
                    guard let longTracks = out[long] else { continue }
                    let longArtist = String(long.split(separator: "|")[0])
                    guard longArtist.hasPrefix(shortArtist) else { continue }
                    let d1 = shortTracks.compactMap(\.duration).max() ?? 0
                    let d2 = longTracks.compactMap(\.duration).max() ?? 0
                    guard d1 == 0 || d2 == 0 || abs(d1 - d2) <= 4 else { continue }
                    out[short] = shortTracks + longTracks
                    out[long] = nil
                }
            }
        }
        return out
    }
}

extension NSRegularExpression {
    func replace(in s: String, with template: String = "") -> String {
        stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}

extension String {
    func replacingRegex(_ pattern: String, with template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return self }
        let range = NSRange(startIndex..., in: self)
        return re.stringByReplacingMatches(in: self, range: range, withTemplate: template)
    }
}
