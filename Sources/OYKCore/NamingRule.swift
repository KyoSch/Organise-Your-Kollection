import Foundation

/// Folder + file name template, e.g. "{mainArtist}/{artist} - {title}".
///
/// Tokens: {artist} {mainArtist} {title} {album} {genre} {group} {year}
/// Missing values become "Unknown <Field>". The extension is added by OYK.
public struct NamingRule: Codable, Hashable, Sendable {
    public var template: String

    public static let `default` = NamingRule(template: "{mainArtist}/{artist} - {title}")
    public struct Preset: Hashable, Sendable {
        public let name: String
        public let template: String
    }

    public static let presets: [Preset] = [
        Preset(name: "Artist / Artist - Title", template: NamingRule.default.template),
        Preset(name: "Group / Artist - Title", template: "{group}/{artist} - {title}"),
        Preset(name: "Genre / Artist - Title", template: "{genre}/{artist} - {title}"),
        Preset(name: "Flat: Artist - Title", template: "{artist} - {title}"),
        Preset(name: "Artist / Album / Title", template: "{mainArtist}/{album}/{title}"),
    ]

    public init(template: String) { self.template = template }

    /// Relative path without extension.
    public func relativePath(for song: Song, variant: String? = nil, group: String? = nil) -> String {
        let t = song.best.tags
        let artist = song.displayArtist
        let values: [String: String] = [
            "artist": artist,
            "mainArtist": Identity.mainArtist(artist),
            "title": {
                let title = Identity.cleanTitle(song.displayTitle)
                guard let v = variant, !v.isEmpty, !title.localizedCaseInsensitiveContains(v) else { return title }
                return "\(title) (\(v))"
            }(),
            "group": group ?? GroupSet.unsorted,
            "album": t.album ?? "Unknown Album",
            "genre": t.genre ?? song.tracks.compactMap(\.tags.genre).first ?? "Unknown Genre",
            "year": String((t.year ?? "").prefix(4)).isEmpty ? "Unknown Year" : String((t.year ?? "").prefix(4)),
        ]
        var out = template
        for (k, v) in values { out = out.replacingOccurrences(of: "{\(k)}", with: v.replacingOccurrences(of: "/", with: "∕")) }
        return out.split(separator: "/").map { Self.sanitise(String($0)) }.joined(separator: "/")
    }

    /// Characters that break exFAT/NTFS drives or confuse CDJs.
    public static func sanitise(_ component: String) -> String {
        let bad = CharacterSet(charactersIn: ":*?\"<>|\\\u{0}")
        var s = String(component.unicodeScalars.map { bad.contains($0) ? "_" : Character($0) })
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if s.isEmpty { s = "_" }
        // Keep path components short enough for older players.
        if s.count > 120 { s = String(s.prefix(120)) }
        return s
    }
}
