import Foundation

/// Decides when two files are "the same song".
///
/// Key = normalised main artist + normalised title. Mix names stay part of the
/// title ("Original Mix" ≠ "Extended Mix"), but noise like ISRC codes,
/// "(Explicit)", "2010 Remaster", "(1)" and download-site suffixes is removed.
public enum Identity {

    public static func key(for track: Track) -> String {
        let artist = mainArtist(track.tags.artist ?? fallbackArtist(for: track))
        let title = track.tags.title ?? fallbackTitle(for: track)
        return normalise(artist) + "|" + normalise(cleanTitle(title))
    }

    /// First artist of a collab: "Daft Punk, Todd Edwards" → "Daft Punk".
    public static func mainArtist(_ artist: String) -> String {
        let separators = [",", ";", " & ", " feat. ", " feat ", " ft. ", " x ", " vs ", " vs. ", " and "]
        var result = artist
        for sep in separators {
            if let r = result.range(of: sep, options: .caseInsensitive) {
                result = String(result[..<r.lowerBound])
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
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(Character.init)).lowercased()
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
    public static func group(_ tracks: [Track], variants: [String: String] = [:]) -> [Song] {
        Dictionary(grouping: tracks, by: { t in
            let k = key(for: t)
            if let v = variants[t.path], !v.isEmpty { return k + "|" + normalise(v) }
            return k
        })
            .map { Song(id: $0.key, tracks: $0.value) }
            .sorted { $0.displayArtist.localizedCaseInsensitiveCompare($1.displayArtist) == .orderedAscending }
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
