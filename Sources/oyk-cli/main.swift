import Foundation
import OYKCore

// oyk-cli — test OYK's engine from the terminal.
//
//   oyk-cli scan <folder>...                       summary of what's there
//   oyk-cli dupes <folder>... [--all]              songs with same-format duplicates
//   oyk-cli crate <file.crate> [--base <folder>] [--match <folder>...]
//   oyk-cli plan --best <dir> --mp3 <dir> [--rule "<template>"] [--limit N] [--out plan.json] <folder>...
//   oyk-cli run <plan.json>                        execute a saved plan (copies/converts, never moves)

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

struct Args {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []

    init(_ raw: [String], valued: Set<String>) {
        var i = 0
        while i < raw.count {
            let a = raw[i]
            if a.hasPrefix("--") {
                let name = String(a.dropFirst(2))
                if valued.contains(name), i + 1 < raw.count { options[name] = raw[i + 1]; i += 1 }
                else { flags.insert(name) }
            } else {
                positional.append(a)
            }
            i += 1
        }
    }
}

func scan(_ folders: [String]) -> [Song] {
    guard let tools = Tools.locate() else { fail("ffmpeg/ffprobe not found. Install with: brew install ffmpeg") }
    let urls = folders.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    let start = Date()
    let tracks = Scanner(tools: tools).scan(urls) { done, total in
        FileHandle.standardError.write("\rReading tags \(done)/\(total)".data(using: .utf8)!)
    }
    FileHandle.standardError.write("\n".data(using: .utf8)!)
    let songs = Identity.group(tracks)
    print(String(format: "Scanned %d files in %.0fs", tracks.count, Date().timeIntervalSince(start)))
    return songs
}

func formatCounts(_ tracks: [Track]) -> String {
    Dictionary(grouping: tracks, by: \.format).mapValues(\.count)
        .sorted { $0.value > $1.value }.map { "\($0.key.label) \($0.value)" }.joined(separator: ", ")
}

let argv = Array(CommandLine.arguments.dropFirst())
guard let command = argv.first else {
    print("""
    OYK — Organise Your Kollection
    Commands: scan, dupes, crate, plan, run   (see top of main.swift for usage)
    """)
    exit(0)
}
let args = Args(Array(argv.dropFirst()), valued: ["best", "mp3", "rule", "limit", "out", "base"])

switch command {
case "scan":
    guard !args.positional.isEmpty else { fail("Usage: oyk-cli scan <folder>...") }
    let songs = scan(args.positional)
    let tracks = songs.flatMap(\.tracks)
    print("Formats: \(formatCounts(tracks))")
    print("Unique songs: \(songs.count)")
    let multi = songs.filter { $0.formats.count > 1 }
    print("Songs in more than one format (shown as chips): \(multi.count)")
    let flagged = songs.filter(\.hasSameFormatDuplicates)
    print("Songs with same-format duplicates (flagged): \(flagged.count)")
    let notReady = tracks.filter { !$0.format.isDJReady }
    print("Files CDJs can't play (OGG/WMA): \(notReady.count)")
    let noArtist = tracks.filter { $0.tags.artist == nil }.count
    let noTitle = tracks.filter { $0.tags.title == nil }.count
    let noGenre = tracks.filter { $0.tags.genre == nil }.count
    print("Missing tags — artist: \(noArtist), title: \(noTitle), genre: \(noGenre)")
    let hiRes = tracks.filter { ($0.bitDepth ?? 16) > 16 || ($0.sampleRate ?? 44100) > 48000 }.count
    print("Hi-res files (>16-bit or >48 kHz): \(hiRes)")

case "dupes":
    let songs = scan(args.positional)
    let flagged = songs.filter(\.hasSameFormatDuplicates)
    print("\(flagged.count) songs with same-format duplicates\n")
    for s in flagged.prefix(args.flags.contains("all") ? Int.max : 25) {
        print("• \(s.displayArtist) — \(s.displayTitle)   [\(s.formats.map(\.label).joined(separator: " · "))]")
        for t in s.tracks.sorted(by: { $0.qualityScore > $1.qualityScore }) {
            let kb = t.bitRate.map { "\($0 / 1000)k" } ?? "-"
            print("    \(t.path == s.best.path ? "★" : " ") \(t.format.label) \(kb)  \(t.path)")
        }
    }

case "crate":
    guard let file = args.positional.first else { fail("Usage: oyk-cli crate <file.crate> [--base <folder>] [--match <folder>...]") }
    let paths = try SeratoCrate.read(URL(fileURLWithPath: file))
    print("\(paths.count) tracks in crate")
    let matchFolders = Array(args.positional.dropFirst())
    if matchFolders.isEmpty {
        paths.prefix(20).forEach { print("  \($0)") }
    } else {
        let songs = scan(matchFolders)
        let base = args.options["base"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        let result = PlaylistMatcher.match(paths: paths, base: base, songs: songs)
        print("Matched to \(result.songIDs.count) songs, \(result.missing.count) not found")
        result.missing.prefix(20).forEach { print("  missing: \($0)") }
    }

case "plan":
    guard let best = args.options["best"], let mp3 = args.options["mp3"], !args.positional.isEmpty else {
        fail("Usage: oyk-cli plan --best <dir> --mp3 <dir> [--rule \"…\"] [--limit N] [--out plan.json] <folder>...")
    }
    var songs = scan(args.positional)
    if let n = args.options["limit"].flatMap(Int.init) { songs = Array(songs.prefix(n)) }
    let rule = args.options["rule"].map(NamingRule.init(template:)) ?? .default
    let roots = LibraryRoots(best: URL(fileURLWithPath: (best as NSString).expandingTildeInPath),
                             mp3: URL(fileURLWithPath: (mp3 as NSString).expandingTildeInPath))
    let plan = Planner(rule: rule, roots: roots).plan(songs)
    let byKind = Dictionary(grouping: plan.actions, by: { "\($0.library.rawValue)/\($0.kind.rawValue)" }).mapValues(\.count)
    print("Plan for \(songs.count) songs: " + byKind.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    print("Flagged for review (same-format duplicates): \(plan.flaggedSongIDs.count)")
    print("\nFirst actions:")
    for a in plan.actions.prefix(12) {
        print("  [\(a.library.rawValue) \(a.kind.rawValue)] \(URL(fileURLWithPath: a.source).lastPathComponent)\n      → \(a.destination)")
    }
    if let out = args.options["out"] {
        let e = JSONEncoder(); e.outputFormatting = .prettyPrinted
        try e.encode(plan).write(to: URL(fileURLWithPath: out))
        print("\nSaved plan to \(out). Run it with: oyk-cli run \(out)")
    }

case "run":
    guard let file = args.positional.first else { fail("Usage: oyk-cli run <plan.json>") }
    guard let tools = Tools.locate() else { fail("ffmpeg not found. Install with: brew install ffmpeg") }
    let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
    print("Running \(plan.actions.count) actions. Source files are only read, never moved.")
    let results = Executor(tools: tools).run(plan.actions) { d, t in
        FileHandle.standardError.write("\r\(d)/\(t)".data(using: .utf8)!)
    }
    print("")
    let errors = results.filter { $0.error != nil }
    print("Done: \(results.count - errors.count) ok (\(results.filter(\.skipped).count) already existed), \(errors.count) failed")
    for e in errors.prefix(20) { print("  ✗ \(e.action.source)\n    \(e.error ?? "")") }

default:
    fail("Unknown command \(command)")
}
