import Foundation

/// Audio container/codec as OYK cares about it.
public enum AudioFormat: String, Codable, CaseIterable, Sendable {
    case flac, wav, aiff, alac, mp3, aac, ogg, wma, unknown

    public var label: String {
        switch self {
        case .flac: return "FLAC"
        case .wav: return "WAV"
        case .aiff: return "AIFF"
        case .alac: return "ALAC"
        case .mp3: return "MP3"
        case .aac: return "AAC"
        case .ogg: return "OGG"
        case .wma: return "WMA"
        case .unknown: return "?"
        }
    }

    public var isLossless: Bool {
        switch self {
        case .flac, .wav, .aiff, .alac: return true
        default: return false
        }
    }

    /// Plays on common Pioneer/Serato setups without conversion.
    public var isDJReady: Bool {
        switch self {
        case .flac, .wav, .aiff, .mp3, .aac, .alac: return true
        default: return false
        }
    }

    /// Higher is better when choosing the "best" copy of a song.
    public var qualityRank: Int {
        switch self {
        case .flac: return 100
        case .aiff: return 95
        case .alac: return 92
        case .wav: return 90
        case .mp3: return 50
        case .aac: return 45
        case .ogg: return 30
        case .wma: return 20
        case .unknown: return 0
        }
    }

    public static let audioExtensions: Set<String> = [
        "flac", "wav", "wave", "aif", "aiff", "mp3", "m4a", "aac", "ogg", "oga", "wma",
    ]

    /// Guess from extension; refined by `TagReader` using the codec.
    public static func from(extension ext: String) -> AudioFormat {
        switch ext.lowercased() {
        case "flac": return .flac
        case "wav", "wave": return .wav
        case "aif", "aiff": return .aiff
        case "mp3": return .mp3
        case "m4a", "aac": return .aac
        case "ogg", "oga": return .ogg
        case "wma": return .wma
        default: return .unknown
        }
    }
}

public struct TrackTags: Codable, Hashable, Sendable {
    public var artist: String?
    public var title: String?
    public var album: String?
    public var genre: String?
    public var year: String?

    public init(artist: String? = nil, title: String? = nil, album: String? = nil,
                genre: String? = nil, year: String? = nil) {
        self.artist = artist; self.title = title; self.album = album
        self.genre = genre; self.year = year
    }
}

/// One audio file on disk.
public struct Track: Codable, Hashable, Identifiable, Sendable {
    public var id: String { path }
    public var path: String
    public var format: AudioFormat
    public var tags: TrackTags
    public var sampleRate: Int?
    public var bitDepth: Int?
    public var bitRate: Int?          // bits per second
    public var duration: Double?      // seconds
    public var fileSize: Int64
    public var fileDate: Date         // creation date of the file
    /// Why tags couldn't be read (nil = read fine).
    public var readError: String? = nil

    public var url: URL { URL(fileURLWithPath: path) }
    public var fileName: String { url.lastPathComponent }

    public init(path: String, format: AudioFormat, tags: TrackTags, sampleRate: Int? = nil,
                bitDepth: Int? = nil, bitRate: Int? = nil, duration: Double? = nil,
                fileSize: Int64, fileDate: Date) {
        self.path = path; self.format = format; self.tags = tags
        self.sampleRate = sampleRate; self.bitDepth = bitDepth; self.bitRate = bitRate
        self.duration = duration; self.fileSize = fileSize; self.fileDate = fileDate
    }

    /// Score used to pick the best copy among several.
    public var qualityScore: Double {
        var s = Double(format.qualityRank) * 1_000_000
        if format.isLossless {
            s += Double(bitDepth ?? 16) * 10_000 + Double(sampleRate ?? 44_100) / 10
        } else {
            s += Double(bitRate ?? 0) / 10
        }
        // Prefer files that actually carry tags.
        if tags.artist != nil { s += 50 }
        if tags.title != nil { s += 50 }
        if tags.genre != nil { s += 10 }
        return s
    }
}

/// A song = every file that is the same recording, in any format.
/// Derived values are computed once, so big libraries stay fast in the UI.
public struct Song: Identifiable, Hashable, Sendable {
    public let id: String          // identity key
    public let tracks: [Track]
    public let best: Track
    public let bestMP3: Track?
    /// Format chips, best first, e.g. [FLAC, MP3].
    public let formats: [AudioFormat]
    /// Formats that occur more than once — these get flagged for review.
    public let duplicatedFormats: [AudioFormat]
    public let displayArtist: String
    public let displayTitle: String
    public let genre: String?
    /// Earliest file date among the copies — used as "date added" on first import.
    public let earliestFileDate: Date

    public init(id: String, tracks: [Track]) {
        self.id = id
        self.tracks = tracks
        let best = tracks.max { $0.qualityScore < $1.qualityScore }!
        self.best = best
        bestMP3 = tracks.filter { $0.format == .mp3 }.max { ($0.bitRate ?? 0) < ($1.bitRate ?? 0) }
        formats = Array(Set(tracks.map(\.format))).sorted { $0.qualityRank > $1.qualityRank }
        let counts = Dictionary(grouping: tracks, by: \.format).mapValues(\.count)
        duplicatedFormats = counts.filter { $0.value > 1 }.map(\.key).sorted { $0.qualityRank > $1.qualityRank }
        displayArtist = best.tags.artist ?? Identity.fallbackArtist(for: best)
        displayTitle = Identity.stripArtistPrefix(best.tags.title ?? Identity.fallbackTitle(for: best), artist: displayArtist)
        genre = best.tags.genre ?? tracks.compactMap(\.tags.genre).first
        earliestFileDate = tracks.map(\.fileDate).min() ?? Date()
    }

    public var hasSameFormatDuplicates: Bool { !duplicatedFormats.isEmpty }

    public static func == (a: Song, b: Song) -> Bool { a.id == b.id && a.tracks == b.tracks }
    public func hash(into h: inout Hasher) { h.combine(id) }
}
