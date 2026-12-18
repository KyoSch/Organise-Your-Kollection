import Foundation

public struct ActionResult: Sendable {
    public let action: PlannedAction
    public let error: String?   // nil = success or already done
    public let skipped: Bool    // destination already existed
}

/// Runs a plan. Sources are only read; existing destinations are skipped,
/// so a run can be stopped and resumed safely.
public struct Executor: Sendable {
    public let tools: Tools
    public var mp3Bitrate = "320k"
    /// Skip over damaged parts of a file instead of failing (used by "Fix").
    public var tolerant = false

    public init(tools: Tools) { self.tools = tools }

    public func run(_ actions: [PlannedAction], concurrency: Int = ProcessInfo.processInfo.activeProcessorCount,
                    progress: (@Sendable (Int, Int) -> Void)? = nil) -> [ActionResult] {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(1, concurrency)
        let lock = NSLock()
        var results: [ActionResult] = []
        var done = 0
        for action in actions {
            queue.addOperation {
                let r = self.perform(action)
                lock.lock()
                results.append(r); done += 1
                let d = done
                lock.unlock()
                progress?(d, actions.count)
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return results
    }

    public func perform(_ a: PlannedAction) -> ActionResult {
        let fm = FileManager.default
        if fm.fileExists(atPath: a.destination) {
            return ActionResult(action: a, error: nil, skipped: true)
        }
        let dir = URL(fileURLWithPath: a.destination).deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return ActionResult(action: a, error: "Can't create folder: \(error.localizedDescription)", skipped: false)
        }
        // Write to a temp name first so an interrupted run never leaves half files.
        let tmp = a.destination + ".oyk-part"
        try? fm.removeItem(atPath: tmp)
        do {
            switch a.kind {
            case .copy where a.metadata == nil:
                try fm.copyItem(atPath: a.source, toPath: tmp)
            case .copy, .toAIFF, .toMP3:
                let r = try Shell.run(tools.ffmpeg, ffmpegArguments(a, output: tmp))
                if r.status != 0 {
                    try? fm.removeItem(atPath: tmp)
                    return ActionResult(action: a, error: String(r.stderr.suffix(400)), skipped: false)
                }
            }
            try fm.moveItem(atPath: tmp, toPath: a.destination)
            return ActionResult(action: a, error: nil, skipped: false)
        } catch {
            try? fm.removeItem(atPath: tmp)
            return ActionResult(action: a, error: error.localizedDescription, skipped: false)
        }
    }

    func ffmpegArguments(_ a: PlannedAction, output: String) -> [String] {
        // Keep tags and embedded artwork ("0:v?" = artwork if present).
        var args = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y"]
        if tolerant { args += ["-err_detect", "ignore_err", "-fflags", "+discardcorrupt"] }
        args += ["-i", a.source, "-map", "0:a:0", "-map", "0:v?", "-map_metadata", "0",
                    "-c:v", "copy", "-disposition:v", "attached_pic"]
        switch a.kind {
        case .toMP3:
            args += ["-c:a", "libmp3lame", "-b:a", mp3Bitrate, "-id3v2_version", "3", "-f", "mp3"]
        case .toAIFF:
            // Keep the source bit depth: 24-bit stays 24-bit, everything else 16-bit.
            let codec = (a.sourceBitDepth ?? 16) > 16 ? "pcm_s24be" : "pcm_s16be"
            args += ["-c:a", codec, "-write_id3v2", "1", "-id3v2_version", "3", "-f", "aiff"]
        case .copy:
            // Remux without re-encoding, only to write corrected tags.
            let ext = URL(fileURLWithPath: a.destination).pathExtension.lowercased()
            args += ["-c:a", "copy"]
            if ext == "mp3" { args += ["-id3v2_version", "3", "-f", "mp3"] }
            else if ext == "aiff" { args += ["-write_id3v2", "1", "-f", "aiff"] }
            else { args += ["-f", ext] }
        }
        for (k, v) in (a.metadata ?? [:]).sorted(by: { $0.key < $1.key }) { args += ["-metadata", "\(k)=\(v)"] }
        return args + [output]
    }
}
