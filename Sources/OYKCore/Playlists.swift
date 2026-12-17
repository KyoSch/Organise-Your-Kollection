import Foundation

/// An OYK playlist: an ordered list of songs, independent of format.
/// Exported as best or MP3 version on demand.
public struct Playlist: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var songIDs: [String]
    public var created: Date

    public init(id: UUID = UUID(), name: String, songIDs: [String], created: Date = Date()) {
        self.id = id; self.name = name; self.songIDs = songIDs; self.created = created
    }
}

// MARK: - Serato crates

/// Serato `.crate` files: a flat list of 4-byte tags + big-endian length,
/// strings in UTF-16BE. Track paths are relative to the root of the volume
/// the crate lives on (no leading slash).
public enum SeratoCrate {

    public static func read(_ url: URL) throws -> [String] {
        let d = try Data(contentsOf: url)
        var paths: [String] = []
        var i = d.startIndex
        while i + 8 <= d.endIndex {
            let tag = String(decoding: d[i..<i + 4], as: UTF8.self)
            let len = Int(d.readUInt32BE(at: i + 4))
            let bodyStart = i + 8, bodyEnd = min(bodyStart + len, d.endIndex)
            if tag == "otrk" {
                var j = bodyStart
                while j + 8 <= bodyEnd {
                    let t = String(decoding: d[j..<j + 4], as: UTF8.self)
                    let l = Int(d.readUInt32BE(at: j + 4))
                    if t == "ptrk" { paths.append(decodeUTF16BE(d[(j + 8)..<min(j + 8 + l, bodyEnd)])) }
                    j += 8 + l
                }
            }
            i = bodyStart + len
        }
        return paths
    }

    /// Writes a crate. `paths` are absolute; they are stored relative to `volumeRoot`.
    public static func write(name: String, paths: [String], volumeRoot: URL) throws -> URL {
        var d = Data()
        d.appendField("vrsn", utf16: "1.0/Serato ScratchLive Crate")
        d.appendField("osrt", children: { var c = Data(); c.appendField("tvcn", utf16: "song"); c.appendField("brev", raw: Data([0])); return c }())
        let columns = [("song", "360"), ("artist", "250"), ("bpm", "50"), ("key", "50"), ("album", "250"), ("length", "180")]
        for (col, width) in columns {
            d.appendField("ovct", children: { var c = Data(); c.appendField("tvcn", utf16: col); c.appendField("tvcw", utf16: width); return c }())
        }
        let rootPath = volumeRoot.standardizedFileURL.path
        for p in paths {
            var rel = p
            if rel.hasPrefix(rootPath) { rel = String(rel.dropFirst(rootPath.count)) }
            while rel.hasPrefix("/") { rel.removeFirst() }
            d.appendField("otrk", children: { var c = Data(); c.appendField("ptrk", utf16: rel); return c }())
        }
        let dir = volumeRoot.appendingPathComponent("_Serato_/Subcrates", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "%%", with: "-")
        let url = dir.appendingPathComponent(safe + ".crate")
        try d.write(to: url, options: .atomic)
        return url
    }

    static func decodeUTF16BE(_ data: Data) -> String {
        String(data: Data(data), encoding: .utf16BigEndian) ?? ""
    }
}

// MARK: - M3U8

public enum M3U {
    public static func write(name: String, tracks: [(path: String, artist: String, title: String, duration: Double?)],
                             to url: URL) throws {
        var s = "#EXTM3U\n#PLAYLIST:\(name)\n"
        for t in tracks {
            s += "#EXTINF:\(Int(t.duration ?? -1)),\(t.artist) - \(t.title)\n\(t.path)\n"
        }
        try s.write(to: url, atomically: true, encoding: .utf8)
    }

    public static func read(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8)
            .split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

// MARK: - rekordbox XML

/// rekordbox imports playlists via its XML bridge
/// (Preferences › Advanced › rekordbox xml). OYK never touches rekordbox's own database.
public enum RekordboxXML {
    public struct Entry {
        public var path: String, artist: String, title: String, album: String?, genre: String?
        public init(path: String, artist: String, title: String, album: String?, genre: String?) {
            self.path = path; self.artist = artist; self.title = title; self.album = album; self.genre = genre
        }
    }

    public static func write(playlists: [(name: String, entries: [Entry])], to url: URL) throws {
        var ids: [String: Int] = [:]
        var collection = ""
        for (_, entries) in playlists {
            for e in entries where ids[e.path] == nil {
                let id = ids.count + 1
                ids[e.path] = id
                collection += "    <TRACK TrackID=\"\(id)\" Name=\"\(esc(e.title))\" Artist=\"\(esc(e.artist))\""
                    + " Album=\"\(esc(e.album ?? ""))\" Genre=\"\(esc(e.genre ?? ""))\""
                    + " Location=\"\(location(e.path))\"/>\n"
            }
        }
        var lists = ""
        for (name, entries) in playlists {
            lists += "      <NODE Name=\"\(esc(name))\" Type=\"1\" KeyType=\"0\" Entries=\"\(entries.count)\">\n"
            for e in entries { lists += "        <TRACK Key=\"\(ids[e.path]!)\"/>\n" }
            lists += "      </NODE>\n"
        }
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DJ_PLAYLISTS Version="1.0.0">
          <PRODUCT Name="OYK" Version="\(AppInfo.version)" Company="OYK"/>
          <COLLECTION Entries="\(ids.count)">
        \(collection)  </COLLECTION>
          <PLAYLISTS>
            <NODE Type="0" Name="ROOT" Count="\(playlists.count)">
        \(lists)    </NODE>
          </PLAYLISTS>
        </DJ_PLAYLISTS>

        """
        try xml.write(to: url, atomically: true, encoding: .utf8)
    }

    static func location(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "&'\"<>")
        return "file://localhost" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path)
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - Binary helpers

extension Data {
    func readUInt32BE(at i: Index) -> UInt32 {
        guard i + 4 <= endIndex else { return 0 }
        return self[i..<i + 4].reduce(0) { ($0 << 8) | UInt32($1) }
    }

    mutating func appendField(_ tag: String, raw: Data) {
        append(contentsOf: Array(tag.utf8))
        var len = UInt32(raw.count).bigEndian
        append(Data(bytes: &len, count: 4))
        append(raw)
    }

    mutating func appendField(_ tag: String, utf16 s: String) {
        appendField(tag, raw: s.data(using: .utf16BigEndian) ?? Data())
    }

    mutating func appendField(_ tag: String, children: Data) {
        appendField(tag, raw: children)
    }
}
