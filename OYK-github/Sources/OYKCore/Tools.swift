import Foundation

/// Locates and runs ffmpeg/ffprobe. OYK does not bundle ffmpeg (licensing):
/// install it with `brew install ffmpeg`.
public struct Tools: Sendable {
    public var ffmpeg: String
    public var ffprobe: String
    /// Chromaprint's fpcalc (brew install chromaprint), for comparing by sound.
    public var fpcalc: String?

    public init(ffmpeg: String, ffprobe: String, fpcalc: String? = nil) {
        self.ffmpeg = ffmpeg; self.ffprobe = ffprobe; self.fpcalc = fpcalc
    }

    static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]

    public static func locate() -> Tools? {
        func find(_ name: String) -> String? {
            for dir in searchPaths {
                let p = dir + "/" + name
                if FileManager.default.isExecutableFile(atPath: p) { return p }
            }
            return nil
        }
        guard let ffmpeg = find("ffmpeg"), let ffprobe = find("ffprobe") else { return nil }
        return Tools(ffmpeg: ffmpeg, ffprobe: ffprobe, fpcalc: find("fpcalc"))
    }
}

public struct ProcessResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: String
}

public enum Shell {
    /// Runs a process synchronously. Arguments are passed directly (no shell),
    /// so file names with quotes or spaces are safe.
    public static func run(_ executable: String, _ arguments: [String]) throws -> ProcessResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        // Read stderr on another thread: if it fills its pipe buffer while we wait
        // on stdout, the process would hang (happens with damaged MP3s).
        var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        p.waitUntilExit()
        return ProcessResult(status: p.terminationStatus, stdout: outData,
                             stderr: String(decoding: errData, as: UTF8.self))
    }
}
