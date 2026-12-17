import Foundation

/// Finds audio files and reads their tags with ffprobe.
public struct Scanner: Sendable {
    public let tools: Tools

    public init(tools: Tools) { self.tools = tools }

    /// All audio files under the given folders. Skips hidden files, the macOS
    /// "._" metadata files that appear on exFAT/NTFS drives, and DJ-software
    /// folders (PIONEER, _Serato_, …).
    public static func audioFiles(in roots: [URL]) -> [URL] {
        let skipDirs: Set<String> = ["PIONEER", "PIONEER REC", "_Serato_", "_Serato_Backup",
                                     "System Volume Information", "$RECYCLE.BIN", ".Trashes"]
        var result: [URL] = []
        let fm = FileManager.default
        for root in roots {
            guard let e = fm.enumerator(at: root,
                                        includingPropertiesForKeys: [.isDirectoryKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in e {
                let name = url.lastPathComponent
                if skipDirs.contains(name) { e.skipDescendants(); continue }
                if name.hasPrefix("._") || Scanner.isTemporary(name) { continue }
                if AudioFormat.audioExtensions.contains(url.pathExtension.lowercased()) {
                    result.append(url)
                }
            }
        }
        return result
    }

    /// Leftovers from downloads/conversions: "x.wav.tmp.wav", "x.part", "x.crdownload", OYK's own temp names.
    public static func isTemporary(_ name: String) -> Bool {
        let n = name.lowercased()
        if n.contains(".oyk-part") || n.contains(".oyk-moving") { return true }
        for marker in [".tmp", ".part", ".crdownload", ".download", ".partial"] {
            if n.hasSuffix(marker) || n.contains(marker + ".") { return true }
        }
        return false
    }

    /// Temporary audio files in the sources, each with the complete file it belongs to (if that exists).
    /// "Song.wav.tmp.wav" belongs to "Song.wav".
    public static func temporaryFiles(in roots: [URL]) -> [(temp: URL, complete: URL?)] {
        var out: [(URL, URL?)] = []
        let fm = FileManager.default
        for root in roots {
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in e {
                let name = url.lastPathComponent
                guard !name.hasPrefix("._"), isTemporary(name), !name.contains(".oyk-") else { continue }
                var base = name
                let lower = name.lowercased()
                for marker in [".tmp", ".part", ".crdownload", ".download", ".partial"] {
                    if let r = lower.range(of: marker) {
                        base = String(name.prefix(lower.distance(from: lower.startIndex, to: r.lowerBound)))
                        break
                    }
                }
                let complete = url.deletingLastPathComponent().appendingPathComponent(base)
                out.append((url, fm.fileExists(atPath: complete.path) && complete.path != url.path ? complete : nil))
            }
        }
        return out
    }

    /// Reads every file in parallel (a few at a time), then retries failures one by one.
    /// `progress` is called with (done, total).
    public func scan(_ roots: [URL], progress: (@Sendable (Int, Int) -> Void)? = nil) -> [Track] {
        let files = Scanner.audioFiles(in: roots)
        let lock = NSLock()
        var tracks: [Track?] = Array(repeating: nil, count: files.count)
        var done = 0
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2))
        for i in files.indices {
            queue.addOperation {
                let t = self.readTrack(files[i])
                lock.lock(); tracks[i] = t; done += 1; let d = done; lock.unlock()
                if d % 50 == 0 || d == files.count { progress?(d, files.count) }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        // Second chance, one at a time, for anything that failed.
        for i in tracks.indices where tracks[i]?.readError != nil {
            Thread.sleep(forTimeInterval: 0.02)
            if let t = readTrack(files[i]), t.readError == nil { tracks[i] = t }
        }
        return tracks.compactMap { $0 }.sorted { $0.path < $1.path }
    }

    /// Reads tags with `ffmpeg -f ffmetadata` (tolerant of damaged files). nil if nothing useful.
    func readMetadataFallback(_ path: String) -> TrackTags? {
        guard let r = try? Shell.run(tools.ffmpeg, ["-v", "quiet", "-nostdin", "-err_detect", "ignore_err",
                                                    "-i", path, "-f", "ffmetadata", "-"]) else { return nil }
        var tags: [String: String] = [:]
        for line in String(decoding: r.stdout, as: UTF8.self).split(separator: "\n") {
            guard !line.hasPrefix(";"), let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].lowercased()
            let value = line[line.index(after: eq)...].replacingOccurrences(of: "\\", with: "").trimmingCharacters(in: .whitespaces)
            if !value.isEmpty, tags[key] == nil { tags[key] = value }
        }
        guard tags["artist"] != nil || tags["title"] != nil else { return nil }
        return TrackTags(artist: tags["artist"], title: tags["title"], album: tags["album"],
                         genre: tags["genre"], year: tags["date"] ?? tags["year"])
    }

    public func readTrack(_ url: URL) -> Track? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let date = (attrs?[.creationDate] as? Date) ?? (attrs?[.modificationDate] as? Date) ?? Date()
        var track = Track(path: url.path, format: .from(extension: url.pathExtension),
                          tags: TrackTags(), fileSize: size, fileDate: date)

        let r: ProcessResult
        do {
            r = try Shell.run(tools.ffprobe, ["-v", "error", "-print_format", "json",
                                              "-show_format", "-show_streams", url.path])
        } catch {
            track.readError = "couldn't start ffprobe: \(error.localizedDescription)"
            return track
        }
        // Tags sometimes hold invalid UTF-8; repair before parsing so one bad byte doesn't lose all tags.
        let text = String(decoding: r.stdout, as: UTF8.self)
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            // Fallback: ask ffmpeg for just the metadata, which copes with more damaged files.
            if let meta = readMetadataFallback(url.path) {
                track.tags = meta
                return track
            }
            let reason = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            track.readError = "ffprobe exit \(r.status): " + (reason.isEmpty ? "no readable output" : String(reason.suffix(200)))
            return track
        }

        let format = json["format"] as? [String: Any] ?? [:]
        let streams = json["streams"] as? [[String: Any]] ?? []
        let audio = streams.first { ($0["codec_type"] as? String) == "audio" } ?? [:]

        // Tags can sit on the container or (OGG) on the stream; keys vary in case.
        var tags: [String: String] = [:]
        for source in [audio["tags"], format["tags"]] {
            for (k, v) in (source as? [String: Any]) ?? [:] {
                if let s = v as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty {
                    tags[k.lowercased()] = s.trimmingCharacters(in: .whitespaces)
                }
            }
        }
        track.tags = TrackTags(artist: tags["artist"], title: tags["title"], album: tags["album"],
                               genre: tags["genre"], year: tags["date"] ?? tags["year"])

        let codec = audio["codec_name"] as? String ?? ""
        if codec == "alac" { track.format = .alac }
        track.sampleRate = Int(audio["sample_rate"] as? String ?? "")
        let rawBits = Int(audio["bits_per_raw_sample"] as? String ?? "")
        let bits = audio["bits_per_sample"] as? Int
        track.bitDepth = (rawBits ?? 0) > 0 ? rawBits : ((bits ?? 0) > 0 ? bits : nil)
        track.bitRate = Int(format["bit_rate"] as? String ?? "")
        track.duration = Double(format["duration"] as? String ?? "")
        return track
    }
}
