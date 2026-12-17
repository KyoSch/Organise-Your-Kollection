import Foundation

public enum ExportVersion: String, Codable, CaseIterable, Sendable {
    case best, mp3
    public var label: String { self == .best ? "Best quality" : "MP3" }
    /// Added to exported playlist and file names, e.g. "Celtica Kyo (Best)".
    public var short: String { self == .best ? "Best" : "MP3" }
}

/// Turns an OYK playlist into files the DJ software or a player can use.
public struct Exporter: Sendable {
    public let tools: Tools
    public init(tools: Tools) { self.tools = tools }

    public struct Item: Sendable {
        public var songID: String, path: String, artist: String, title: String
        public var album: String?, genre: String?, duration: Double?
    }

    /// Resolves each song to the file of the requested version.
    /// Songs not yet filed in the library fall back to their best source file
    /// (best) or get converted into the MP3 library (mp3).
    public func items(for playlist: Playlist, version: ExportVersion, songs: [Song],
                      state: LibraryState) -> (items: [Item], toConvert: [PlannedAction]) {
        let byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        var items: [Item] = [], convert: [PlannedAction] = []
        for id in playlist.songIDs {
            guard let song = byID[id] else { continue }
            var path: String
            switch version {
            case .best:
                path = state.bestPath[id] ?? song.best.path
            case .mp3:
                if let p = state.mp3Path[id] { path = p }
                else if let mp3 = song.bestMP3 { path = mp3.path }
                else {
                    let root = URL(fileURLWithPath: state.mp3Root ?? NSTemporaryDirectory())
                    path = root.appendingPathComponent(state.rule.relativePath(for: song, group: state.songGroups[id])).path + ".mp3"
                    convert.append(PlannedAction(songID: id, kind: .toMP3, source: song.best.path,
                                                 destination: path, library: .mp3))
                }
            }
            let t = song.best
            items.append(Item(songID: id, path: path, artist: song.displayArtist, title: song.displayTitle,
                              album: t.tags.album, genre: t.tags.genre, duration: t.duration))
        }
        return (items, convert)
    }

    /// Playlist file (.m3u8) that rekordbox (File › Import › Playlist) and Serato can read.
    public func writeM3U(_ playlist: Playlist, items: [Item], to folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(NamingRule.sanitise(playlist.name) + ".m3u8")
        try M3U.write(name: playlist.name,
                      tracks: items.map { ($0.path, $0.artist, $0.title, $0.duration) }, to: url)
        return url
    }

    /// Serato crate on the volume that holds the files.
    public func writeSeratoCrate(_ playlist: Playlist, items: [Item]) throws -> URL {
        let volume = Exporter.volumeRoot(for: URL(fileURLWithPath: items.first?.path ?? "/"))
        return try SeratoCrate.write(name: playlist.name, paths: items.map(\.path), volumeRoot: volume)
    }

    /// Copies the files onto a stick/folder for players without DJ software,
    /// as "Artist - Title.ext", plus an .m3u8 with relative paths.
    public func copyToFolder(_ playlist: Playlist, items: [Item], destination: URL,
                             progress: (@Sendable (Int, Int) -> Void)? = nil) throws -> URL {
        let folder = destination.appendingPathComponent(NamingRule.sanitise(playlist.name), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var lines = "#EXTM3U\n#PLAYLIST:\(playlist.name)\n"
        for (i, item) in items.enumerated() {
            let ext = URL(fileURLWithPath: item.path).pathExtension
            let name = NamingRule.sanitise("\(item.artist) - \(item.title)") + "." + ext
            let dest = folder.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.copyItem(atPath: item.path, toPath: dest.path)
            }
            lines += "#EXTINF:\(Int(item.duration ?? -1)),\(item.artist) - \(item.title)\n\(name)\n"
            progress?(i + 1, items.count)
        }
        let m3u = folder.appendingPathComponent(NamingRule.sanitise(playlist.name) + ".m3u8")
        try lines.write(to: m3u, atomically: true, encoding: .utf8)
        return folder
    }

    /// "/Volumes/Ex. PatatOS/…" → "/Volumes/Ex. PatatOS"; anything else → "/".
    public static func volumeRoot(for url: URL) -> URL {
        let c = url.standardizedFileURL.pathComponents
        if c.count >= 3, c[1] == "Volumes" { return URL(fileURLWithPath: "/Volumes/" + c[2]) }
        return URL(fileURLWithPath: "/")
    }
}
