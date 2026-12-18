import Foundation

/// A possible identity for a file, from AcoustID / MusicBrainz.
public struct AcoustIDMatch: Identifiable, Hashable, Sendable {
    public var id: String          // MusicBrainz recording ID
    public var score: Double       // 0…1, how sure AcoustID is
    public var title: String
    public var artist: String
    public var duration: Double?
    public var album: String?

    /// The part in brackets, e.g. "Extended Mix" from "Finally (Extended Mix)".
    public var mixName: String? {
        guard let open = title.lastIndex(of: "("), let close = title.lastIndex(of: ")"), open < close else { return nil }
        let inner = title[title.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
        return inner.isEmpty ? nil : inner
    }
}

public enum AcoustIDError: Error, LocalizedError {
    case noKey, fingerprintFailed, service(String)
    public var errorDescription: String? {
        switch self {
        case .noKey: return "Add your free AcoustID key in Setup first (acoustid.org/new-application)."
        case .fingerprintFailed: return "Couldn't fingerprint this file."
        case .service(let m): return "AcoustID: \(m)"
        }
    }
}

/// Identifies a recording by its sound. Only the fingerprint and duration are sent —
/// never the audio itself. Free; needs an application key from acoustid.org.
public enum AcoustID {
    public static func lookup(path: String, duration: Double?, apiKey: String, tools: Tools) async throws -> [AcoustIDMatch] {
        guard !apiKey.trimmingCharacters(in: .whitespaces).isEmpty else { throw AcoustIDError.noKey }
        let (fingerprint, length) = try compressedFingerprint(path: path, duration: duration, tools: tools)

        var request = URLRequest(url: URL(string: "https://api.acoustid.org/v2/lookup")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-_.")
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        let body = "client=\(enc(apiKey))&duration=\(Int(length))&meta=recordings+releasegroups+compress&fingerprint=\(enc(fingerprint))"
        request.httpBody = body.data(using: .utf8)

        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AcoustIDError.service("unreadable answer")
        }
        if (json["status"] as? String) != "ok" {
            let msg = (json["error"] as? [String: Any])?["message"] as? String ?? "lookup failed"
            throw AcoustIDError.service(msg)
        }
        var matches: [AcoustIDMatch] = []
        for result in json["results"] as? [[String: Any]] ?? [] {
            let score = (result["score"] as? NSNumber)?.doubleValue ?? 0
            for rec in result["recordings"] as? [[String: Any]] ?? [] {
                guard let id = rec["id"] as? String, let title = rec["title"] as? String else { continue }
                let artists = (rec["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                let album = (rec["releasegroups"] as? [[String: Any]])?.first?["title"] as? String
                let match = AcoustIDMatch(id: id, score: score, title: title,
                                          artist: artists.joined(separator: ", "),
                                          duration: (rec["duration"] as? NSNumber)?.doubleValue, album: album)
                if !matches.contains(where: { $0.id == id }) { matches.append(match) }
            }
        }
        return Array(matches.sorted { $0.score > $1.score }.prefix(8))
    }

    /// AcoustID wants Chromaprint's compressed, base64 fingerprint (first 2 minutes).
    static func compressedFingerprint(path: String, duration: Double?, tools: Tools) throws -> (String, Double) {
        if let fpcalc = tools.fpcalc {
            let r = try Shell.run(fpcalc, ["-json", "-length", "120", path])
            guard r.status == 0,
                  let json = try JSONSerialization.jsonObject(with: r.stdout) as? [String: Any],
                  let fp = json["fingerprint"] as? String
            else { throw AcoustIDError.fingerprintFailed }
            return (fp, (json["duration"] as? NSNumber)?.doubleValue ?? duration ?? 0)
        }
        let r = try Shell.run(tools.ffmpeg, ["-v", "error", "-nostdin", "-i", path, "-t", "120",
                                             "-f", "chromaprint", "-fp_format", "base64", "-"])
        let fp = String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.status == 0, !fp.isEmpty else { throw AcoustIDError.fingerprintFailed }
        return (fp, duration ?? 0)
    }
}

/// Loudness outline of a file for drawing a waveform.
public enum Waveform {
    /// Decodes at low resolution (2 kHz mono) and returns `buckets` peak values 0…1,
    /// plus the decoded length in seconds.
    public static func peaks(path: String, buckets: Int = 500, tools: Tools) throws -> (peaks: [Float], seconds: Double) {
        let r = try Shell.run(tools.ffmpeg, ["-v", "error", "-nostdin", "-i", path,
                                             "-map", "0:a:0", "-vn", "-ac", "1", "-ar", "2000", "-f", "s16le", "-"])
        // Damaged MP3 frames make ffmpeg exit non-zero while still decoding most audio.
        guard r.stdout.count > 4000 else { return ([], 0) }
        // Kept in small, explicitly typed steps: older Swift compilers (e.g. Xcode 16)
        // give up type-checking this when it's written as one closure.
        let samples: [Int16] = r.stdout.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [Int16] in
            Array(raw.bindMemory(to: Int16.self))
        }
        let count = samples.count
        var out = [Float](repeating: 0, count: buckets)
        let per = max(1, count / buckets)
        for b in 0..<buckets {
            let start = b * per
            if start >= count { break }
            let end = min(count, start + per)
            var peak: Int32 = 0
            var sumSq: Double = 0
            for i in start..<end {
                let v = Int32(Int16(littleEndian: samples[i]))
                peak = max(peak, abs(v))
                let dv = Double(v)
                sumSq += dv * dv
            }
            // Mix of RMS and peak reads more like a DJ waveform than peak alone.
            let rms: Double = (sumSq / Double(end - start)).squareRoot()
            let mixed: Double = rms * 1.6 + Double(peak) * 0.4
            out[b] = Float(mixed / 2.0 / 32768.0)
        }
        let maxV = out.max() ?? 1
        let seconds = Double(count) / 2000
        return (maxV > 0 ? out.map { min(1, $0 / maxV) } : out, seconds)
    }
}
