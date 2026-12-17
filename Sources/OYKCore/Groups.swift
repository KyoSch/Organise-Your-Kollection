import Foundation

/// Your own genre-like groups. Every song is in at most one group.
public struct GroupSet: Codable, Hashable, Sendable {
    public var name: String
    public var groups: [String]
    /// Ordered keyword → group rules used to translate genre tags (from files or
    /// online) into your groups. More specific keywords come first.
    public var rules: [GroupRule]

    public init(name: String, groups: [String], rules: [GroupRule]) {
        self.name = name; self.groups = groups; self.rules = rules
    }

    public static let unsorted = "Unsorted"
}

public struct GroupRule: Codable, Hashable, Sendable {
    public var keyword: String
    public var group: String
    public init(_ keyword: String, _ group: String) { self.keyword = keyword; self.group = group }
}

public struct GroupSuggestion: Codable, Hashable, Sendable {
    public var group: String
    public var reason: String
}

/// Ready-made sets to start from. Everything stays editable.
public enum StarterSets {
    public static var all: [GroupSet] { [openFormat, electronic, urban, empty] }

    public static let empty = GroupSet(name: "Start empty", groups: [], rules: [])

    public static let openFormat: GroupSet = {
        let r: [(String, String)] = [
            ("neo soul", "Hip-hop & R&B"), ("italo", "New Wave & Synth"), ("synthpop", "New Wave & Synth"), ("synth-pop", "New Wave & Synth"),
            ("new wave", "New Wave & Synth"), ("post-punk", "New Wave & Synth"), ("darkwave", "New Wave & Synth"),
            ("coldwave", "New Wave & Synth"), ("new romantic", "New Wave & Synth"),
            ("eurodance", "90s Dance"), ("euro house", "90s Dance"), ("euro-dance", "90s Dance"), ("happy hardcore", "90s Dance"),
            ("electro house", "Club & EDM"), ("big room", "Club & EDM"), ("progressive house", "Club & EDM"),
            ("edm", "Club & EDM"), ("future house", "Club & EDM"), ("tropical house", "Club & EDM"),
            ("dance-punk", "Indie & Dance-rock"), ("dance punk", "Indie & Dance-rock"), ("nu rave", "Indie & Dance-rock"),
            ("big beat", "Indie & Dance-rock"), ("indie", "Indie & Dance-rock"), ("alternative", "Indie & Dance-rock"),
            ("techno", "Techno & Electro"), ("electroclash", "Techno & Electro"), ("minimal", "Techno & Electro"),
            ("acid", "Techno & Electro"), ("electro", "Techno & Electro"),
            ("deep house", "House"), ("tech house", "House"), ("garage", "House"), ("house", "House"),
            ("disco", "Disco & Funk"), ("funk", "Disco & Funk"), ("soul", "Disco & Funk"), ("boogie", "Disco & Funk"), ("motown", "Disco & Funk"),
            ("hip hop", "Hip-hop & R&B"), ("hip-hop", "Hip-hop & R&B"), ("rap", "Hip-hop & R&B"), ("r&b", "Hip-hop & R&B"),
            ("rnb", "Hip-hop & R&B"), ("trap", "Hip-hop & R&B"), ("grime", "Hip-hop & R&B"),
            ("reggaeton", "Latin"), ("latin", "Latin"), ("salsa", "Latin"), ("bachata", "Latin"), ("cumbia", "Latin"),
            ("schlager", "Party Classics"), ("chanson", "Party Classics"), ("levenslied", "Party Classics"),
            ("variété", "Party Classics"), ("kleinkunst", "Party Classics"), ("carnival", "Party Classics"),
            ("hard rock", "Rock"), ("metal", "Rock"), ("punk", "Rock"), ("grunge", "Rock"), ("rock", "Rock"),
            ("dance-pop", "Pop"), ("dance pop", "Pop"),
            ("dance", "Club & EDM"), ("pop", "Pop"),
        ]
        return GroupSet(name: "Open format / party",
                        groups: ["Disco & Funk", "New Wave & Synth", "90s Dance", "House", "Club & EDM", "Techno & Electro",
                                 "Indie & Dance-rock", "Hip-hop & R&B", "Pop", "Rock", "Latin", "Party Classics"],
                        rules: r.map { GroupRule($0.0, $0.1) })
    }()

    public static let electronic: GroupSet = {
        let r: [(String, String)] = [
            ("deep house", "Deep House"), ("tech house", "Tech House"), ("progressive house", "Progressive"),
            ("melodic techno", "Melodic & Progressive"), ("progressive", "Melodic & Progressive"),
            ("drum and bass", "Drum & Bass"), ("drum & bass", "Drum & Bass"), ("dnb", "Drum & Bass"), ("jungle", "Drum & Bass"),
            ("dubstep", "Bass"), ("bass", "Bass"), ("hardstyle", "Hard"), ("hardcore", "Hard"), ("gabber", "Hard"),
            ("trance", "Trance"), ("breakbeat", "Breaks"), ("breaks", "Breaks"), ("uk garage", "UK Garage"), ("garage", "UK Garage"),
            ("downtempo", "Downtempo"), ("ambient", "Downtempo"), ("chill", "Downtempo"), ("trip hop", "Downtempo"),
            ("techno", "Techno"), ("electro", "Electro"), ("disco", "Disco & Nu-disco"), ("house", "House"),
        ]
        return GroupSet(name: "Electronic",
                        groups: ["House", "Deep House", "Tech House", "Melodic & Progressive", "Techno", "Electro", "Trance",
                                 "Drum & Bass", "Bass", "Breaks", "UK Garage", "Hard", "Disco & Nu-disco", "Downtempo"],
                        rules: r.map { GroupRule($0.0, $0.1) })
    }()

    public static let urban: GroupSet = {
        let r: [(String, String)] = [
            ("amapiano", "Amapiano"), ("afrobeat", "Afrobeats"), ("afro", "Afrobeats"),
            ("dancehall", "Dancehall & Reggae"), ("reggae", "Dancehall & Reggae"), ("reggaeton", "Reggaeton & Latin"),
            ("latin", "Reggaeton & Latin"), ("uk garage", "UK Garage & Grime"), ("grime", "UK Garage & Grime"), ("drill", "Drill"),
            ("trap", "Trap"), ("r&b", "R&B"), ("rnb", "R&B"), ("soul", "R&B"), ("hip hop", "Hip-hop"), ("hip-hop", "Hip-hop"),
            ("rap", "Hip-hop"), ("pop", "Pop"),
        ]
        return GroupSet(name: "Urban",
                        groups: ["Hip-hop", "Trap", "Drill", "R&B", "Afrobeats", "Amapiano", "Dancehall & Reggae",
                                 "Reggaeton & Latin", "UK Garage & Grime", "Pop"],
                        rules: r.map { GroupRule($0.0, $0.1) })
    }()
}

public enum GroupSuggester {
    /// Translates free-form genre tags ("Synthpop", "electronic; new wave") into one of your groups.
    /// Keywords match whole words: "electro" matches "Electro House" but not "Electronic",
    /// "rap" doesn't match "Trap".
    public static func match(_ tags: [String], set: GroupSet) -> (group: String, tag: String)? {
        // Genre tags often hold several values: "Electronic; New Wave".
        let parts = tags.flatMap { $0.split(whereSeparator: { ";,/|".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) } }
        let lowered = parts.map { " " + $0.lowercased().replacingOccurrences(of: "_", with: " ") + " " }
        for rule in set.rules where set.groups.contains(rule.group) {
            let k = rule.keyword.lowercased()
            if let t = lowered.firstIndex(where: { containsWord($0, k) }) { return (rule.group, parts[t]) }
        }
        return nil
    }

    static func containsWord(_ text: String, _ word: String) -> Bool {
        var search = text.startIndex..<text.endIndex
        while let r = text.range(of: word, range: search) {
            let before = r.lowerBound > text.startIndex ? text[text.index(before: r.lowerBound)] : " "
            let after = r.upperBound < text.endIndex ? text[r.upperBound] : " "
            if !before.isLetter && !after.isLetter { return true }
            search = r.upperBound..<text.endIndex
        }
        return false
    }

    public static func artistKey(_ artist: String) -> String {
        Identity.normalise(Identity.mainArtist(artist))
    }

    /// Suggestions for songs without a group: same artist first (your own choices),
    /// then the genre tag in the files, then online artist tags.
    public static func suggest(songs: [Song], assigned: [String: String], set: GroupSet,
                               artistTags: [String: [String]]) -> [String: GroupSuggestion] {
        // What you already decided, per artist.
        var byArtist: [String: [String: Int]] = [:]
        for s in songs {
            guard let g = assigned[s.id] else { continue }
            byArtist[artistKey(s.displayArtist), default: [:]][g, default: 0] += 1
        }
        var out: [String: GroupSuggestion] = [:]
        for s in songs where assigned[s.id] == nil {
            let key = artistKey(s.displayArtist)
            if let counts = byArtist[key], let top = counts.max(by: { $0.value < $1.value }) {
                out[s.id] = GroupSuggestion(group: top.key,
                                            reason: "Same artist: \(top.value) song\(top.value == 1 ? "" : "s") in \(top.key)")
                continue
            }
            let fileGenres = s.tracks.compactMap(\.tags.genre)
            if let m = match(fileGenres, set: set) {
                out[s.id] = GroupSuggestion(group: m.group, reason: "Genre tag “\(m.tag)”")
                continue
            }
            if let tags = artistTags[key], let m = match(tags, set: set) {
                out[s.id] = GroupSuggestion(group: m.group, reason: "Online: artist tagged “\(m.tag)”")
            }
        }
        return out
    }
}

/// Looks up how MusicBrainz users tag an artist. Free, no key; max 1 request/second.
public enum MusicBrainz {
    public static func artistTags(_ name: String) async throws -> [String] {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: " -_.")
        let q = "artist:\"\(name.replacingOccurrences(of: "\"", with: ""))\""
        let encoded = q.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: " ", with: "%20") ?? q
        var request = URLRequest(url: URL(string: "https://musicbrainz.org/ws/2/artist?fmt=json&limit=1&query=\(encoded)")!)
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let artist = (json["artists"] as? [[String: Any]])?.first,
              ((artist["score"] as? NSNumber)?.intValue ?? 0) >= 90
        else { return [] }
        let tags = (artist["tags"] as? [[String: Any]] ?? [])
            .sorted { ((($0["count"] as? NSNumber)?.intValue) ?? 0) > ((($1["count"] as? NSNumber)?.intValue) ?? 0) }
            .compactMap { $0["name"] as? String }
        return Array(tags.prefix(8))
    }
}
