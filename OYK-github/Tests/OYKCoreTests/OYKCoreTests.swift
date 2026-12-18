import XCTest
@testable import OYKCore

// Tests for the engine. None of them need ffmpeg, so they run anywhere (also in CI).

func track(_ path: String, artist: String? = nil, title: String? = nil, genre: String? = nil,
           duration: Double? = nil, bitDepth: Int? = nil) -> Track {
    Track(path: path, format: .from(extension: URL(fileURLWithPath: path).pathExtension),
          tags: TrackTags(artist: artist, title: title, genre: genre),
          bitDepth: bitDepth, duration: duration, fileSize: 1, fileDate: Date())
}

final class IdentityTests: XCTestCase {
    func testCollabAndNumberedFilesAreSameSong() {
        let a = track("/L/Daft Punk, Todd Edwards/13. Face To Face.flac", artist: "Daft Punk, Todd Edwards", title: "Face To Face")
        let b = track("/L/Daft Punk, Todd Edwards/Daft Punk & Todd Edwards - Face To Face.flac", artist: "Daft Punk & Todd Edwards", title: "Face To Face")
        let songs = Identity.group([a, b])
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs[0].duplicatedFormats, [.flac])
    }

    func testNoiseIsStrippedButMixesKept() {
        XCTAssertEqual(Identity.cleanTitle("Smalltown Boy [GBAAP0200005]"), "Smalltown Boy")
        XCTAssertEqual(Identity.cleanTitle("Work It (Explicit)"), "Work It")
        XCTAssertEqual(Identity.cleanTitle("Girls on Film - 2010 Remaster"), "Girls on Film")
        XCTAssertEqual(Identity.cleanTitle("Starboy_spotdown.org"), "Starboy")
        XCTAssertNotEqual(Identity.key(for: track("/a.flac", artist: "Eric Prydz", title: "Proper Education - Club Mix")),
                          Identity.key(for: track("/b.flac", artist: "Eric Prydz", title: "Proper Education")))
    }

    func testFlacAndMp3AreChipsNotDuplicates() {
        let songs = Identity.group([track("/x/Cameo - Word Up.flac", artist: "Cameo", title: "Word Up"),
                                    track("/y/Cameo - Word Up.mp3", artist: "Cameo", title: "Word Up")])
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs[0].formats, [.flac, .mp3])
        XCTAssertFalse(songs[0].hasSameFormatDuplicates)
    }

    func testFallbackFromFileName() {
        XCTAssertEqual(Identity.fallbackArtist(for: track("/Lib/R Kelly/R Kelly - Fiesta.wav")), "R Kelly")
        XCTAssertEqual(Identity.fallbackTitle(for: track("/Lib/R Kelly/R Kelly - Fiesta.wav")), "Fiesta")
        // "01  Artist - Title" (number + two spaces) used to keep the number in the artist.
        XCTAssertEqual(Identity.fallbackArtist(for: track("/Lib/x/01  Amy Winehouse - Rehab.mp3")), "Amy Winehouse")
    }

    /// Patterns found in a real exported library (pairs that weren't recognised as duplicates).
    func testArtistInTitleAndSeparators() {
        let pairs: [(Track, Track)] = [
            (track("/a.mp3", artist: "INXS", title: "I Need You Tonight"),
             track("/b.mp3", artist: "INXS", title: "INXS - I need you tonight")),
            (track("/a.mp3", artist: "Daan", title: "Swedish Designer Drugs"),
             track("/b.mp3", artist: "Daan", title: "Daan - Daan - Swedish designer drugs")),
            (track("/a.mp3", artist: "Dizzee Rascal & Armand Van Helden", title: "Bonkers"),
             track("/b.mp3", artist: "Dizzee Rascal\u{2215}Armand Van Helden", title: "Bonkers")),
            (track("/a.mp3", artist: "Joe Dassin", title: "Aux Champs \u{00C9}lys\u{00E9}es"),
             track("/b.mp3", artist: "Joe Dassin", title: "Joe Dassin - Aux champs E\u{0301}lyse\u{0301}es")),
        ]
        for (a, b) in pairs { XCTAssertEqual(Identity.key(for: a), Identity.key(for: b), "\(a.tags.title!) vs \(b.tags.title!)") }
        XCTAssertEqual(Identity.mainArtist("AC/DC"), "AC/DC")
        XCTAssertEqual(Identity.stripArtistPrefix("Gloria Gaynor - I will survive", artist: "Gloria Gaynor"), "I will survive")
        XCTAssertEqual(Identity.stripArtistPrefix("Proper Education - Club Mix", artist: "Eric Prydz"), "Proper Education - Club Mix")
    }

    func testArtistWrittenWithoutSeparatorStillMatches() {
        let songs = Identity.group([
            track("/a.mp3", artist: "David Guetta & Akon", title: "Sexy Bitch", duration: 195),
            track("/b.mp3", artist: "David Guetta Akon", title: "Sexy Bitch", duration: 196),
        ])
        XCTAssertEqual(songs.count, 1)
        // Very different length: different versions, keep apart.
        XCTAssertEqual(Identity.group([
            track("/a.mp3", artist: "David Guetta & Akon", title: "Sexy Bitch", duration: 195),
            track("/b.mp3", artist: "David Guetta Akon", title: "Sexy Bitch", duration: 320),
        ]).count, 2)
    }

    func testAliasesMergeSongs() {
        let a = track("/a.mp3", artist: "Bob Sinclar feat. Steve Edwards", title: "World Hold On")
        let b = track("/b.mp3", artist: "Bob Sinclar feat. Steve Edwards", title: "Bob Sinclar")
        XCTAssertEqual(Identity.group([a, b]).count, 2)
        XCTAssertEqual(Identity.group([a, b], aliases: [Identity.key(for: b): Identity.key(for: a)]).count, 1)
    }

    func testVariantsSplitSongs() {
        let a = track("/a/Finally.flac", artist: "CeCe Peniston", title: "Finally", duration: 240)
        let b = track("/b/Finally.flac", artist: "CeCe Peniston", title: "Finally", duration: 400)
        XCTAssertEqual(Identity.group([a, b]).count, 1)
        XCTAssertEqual(Identity.group([a, b], variants: [b.path: "Extended"]).count, 2)
    }
}

final class TemporaryFileTests: XCTestCase {
    func testDetectsTemporaryNames() {
        XCTAssertTrue(Scanner.isTemporary("Diana Ross - Upside down.wav.tmp.wav"))
        XCTAssertTrue(Scanner.isTemporary("song.mp3.part"))
        XCTAssertTrue(Scanner.isTemporary("song.flac.crdownload"))
        XCTAssertTrue(Scanner.isTemporary("Song.aiff.oyk-part"))
        XCTAssertFalse(Scanner.isTemporary("Counterpart - Partial Eclipse.mp3"))
        XCTAssertFalse(Scanner.isTemporary("Tempo Party.flac"))
    }

    func testFindsCompleteVersionNextToTemporaryFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("A - B.wav").path, contents: Data([0]))
        FileManager.default.createFile(atPath: dir.appendingPathComponent("A - B.wav.tmp.wav").path, contents: Data([0]))
        FileManager.default.createFile(atPath: dir.appendingPathComponent("C - D.wav.tmp.wav").path, contents: Data([0]))
        let found = Scanner.temporaryFiles(in: [dir]).sorted { $0.temp.path < $1.temp.path }
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].complete?.lastPathComponent, "A - B.wav")
        XCTAssertNil(found[1].complete)
        XCTAssertEqual(Scanner.audioFiles(in: [dir]).map(\.lastPathComponent), ["A - B.wav"])
    }
}

final class NamingAndPlanTests: XCTestCase {
    let roots = LibraryRoots(best: URL(fileURLWithPath: "/B"), mp3: URL(fileURLWithPath: "/M"))

    func testRuleAndPlan() {
        let song = Identity.group([track("/src/Tiga - Hot in herre.wav", artist: "Tiga", title: "Hot in herre", bitDepth: 16)])[0]
        XCTAssertEqual(NamingRule.default.relativePath(for: song), "Tiga/Tiga - Hot in herre")
        let plan = Planner(rule: .default, roots: roots).plan([song])
        XCTAssertEqual(plan.actions.map(\.kind), [.toAIFF, .toMP3])
        XCTAssertEqual(plan.actions[0].destination, "/B/Tiga/Tiga - Hot in herre.aiff")
        XCTAssertEqual(plan.actions[1].destination, "/M/Tiga/Tiga - Hot in herre.mp3")
    }

    func testWithoutMP3Library() {
        let song = Identity.group([track("/src/Tiga - Hot in herre.flac", artist: "Tiga", title: "Hot in herre")])[0]
        let plan = Planner(rule: .default, roots: LibraryRoots(best: URL(fileURLWithPath: "/B"))).plan([song])
        XCTAssertEqual(plan.actions.map(\.kind), [.copy])
        XCTAssertTrue(plan.mp3PathBySong.isEmpty)
    }

    func testGroupTokenAndGenreTag() {
        let song = Identity.group([track("/s/Yazoo - Don't Go.flac", artist: "Yazoo", title: "Don't Go")])[0]
        let rule = NamingRule(template: "{group}/{artist} - {title}")
        XCTAssertEqual(rule.relativePath(for: song, group: "New Wave & Synth"), "New Wave & Synth/Yazoo - Don't Go")
        XCTAssertEqual(rule.relativePath(for: song), "Unsorted/Yazoo - Don't Go")
        let plan = Planner(rule: rule, roots: roots, groups: [song.id: "New Wave & Synth"]).plan([song])
        XCTAssertEqual(plan.actions.first?.metadata?["genre"], "New Wave & Synth")
    }

    /// A new song must never get the file name of another song's existing library file.
    func testTakenPathsAreAvoided() {
        let song = Identity.group([track("/s/Cameo - Word Up.flac", artist: "Cameo", title: "Word Up")])[0]
        let plan = Planner(rule: .default, roots: roots, takenPaths: ["/b/cameo/cameo - word up.flac"]).plan([song])
        XCTAssertEqual(plan.actions[0].destination, "/B/Cameo/Cameo - Word Up (2).flac")
    }

    func testSanitise() {
        XCTAssertEqual(NamingRule.sanitise("AC/DC: Live?"), "AC/DC_ Live_")
    }
}

final class GroupTests: XCTestCase {
    func testWholeWordMatching() {
        let set = StarterSets.openFormat
        XCTAssertEqual(GroupSuggester.match(["Synthpop"], set: set)?.group, "New Wave & Synth")
        XCTAssertNil(GroupSuggester.match(["Electronic"], set: set), "'electro' must not match 'Electronic'")
        XCTAssertEqual(GroupSuggester.match(["Trap"], set: set)?.group, "Hip-hop & R&B")
        XCTAssertEqual(GroupSuggester.match(["Electronic; New Wave"], set: set)?.group, "New Wave & Synth")
        XCTAssertEqual(GroupSuggester.match(["Deep House"], set: set)?.group, "House")
    }

    func testSameArtistSuggestion() {
        let songs = Identity.group([
            track("/a.flac", artist: "Depeche Mode", title: "Enjoy the Silence"),
            track("/b.flac", artist: "Depeche Mode", title: "Personal Jesus"),
        ])
        let first = songs.first { $0.displayTitle == "Enjoy the Silence" }!
        let other = songs.first { $0.displayTitle == "Personal Jesus" }!
        let s = GroupSuggester.suggest(songs: songs, assigned: [first.id: "New Wave & Synth"],
                                       set: StarterSets.openFormat, artistTags: [:])
        XCTAssertEqual(s[other.id]?.group, "New Wave & Synth")
    }
}

final class CrateTests: XCTestCase {
    func testRoundTripAndRewrite() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = [dir.path + "/Best/Daft Punk/Daft Punk - One More Time.flac",
                     dir.path + "/Best/Édith Piaf/Édith Piaf - Non, je ne regrette rien.aiff"]
        let url = try SeratoCrate.write(name: "Test", paths: paths, volumeRoot: dir)
        XCTAssertEqual(try SeratoCrate.read(url), ["Best/Daft Punk/Daft Punk - One More Time.flac",
                                                   "Best/Édith Piaf/Édith Piaf - Non, je ne regrette rien.aiff"])
        let changed = try SeratoCrate.rewritePaths(url, map: ["Best/Daft Punk/Daft Punk - One More Time.flac":
                                                                "Best/House/Daft Punk - One More Time.flac"])
        XCTAssertTrue(changed)
        XCTAssertEqual(try SeratoCrate.read(url).first, "Best/House/Daft Punk - One More Time.flac")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path + ".oyk-bak"))
    }
}

final class LibraryStateTests: XCTestCase {
    /// When a rescan changes a song's identity, everything attached to it follows.
    func testRemapKeepsDecisionsAndPlaylists() {
        let file = "/L/Amy/track01.mp3"   // without tags this becomes "Amy — track01"
        let before = Identity.group([track(file)])                                        // tags unreadable
        let after = Identity.group([track(file, artist: "Amy Winehouse", title: "Rehab")]) // tags read
        var state = LibraryState()
        let oldID = before[0].id
        state.bestPath[oldID] = "/Best/x.mp3"
        state.songGroups[oldID] = "Pop"
        state.playlists = [Playlist(name: "P", songIDs: [oldID])]
        XCTAssertNotEqual(before[0].id, after[0].id)
        let lost = state.remapSongIDs(old: before, new: after)
        XCTAssertTrue(lost.isEmpty)
        XCTAssertEqual(state.bestPath[after[0].id], "/Best/x.mp3")
        XCTAssertEqual(state.songGroups[after[0].id], "Pop")
        XCTAssertEqual(state.playlists[0].songIDs, [after[0].id])
    }

    func testSongsThatDisappearAreReportedNotSilentlyDropped() {
        let before = Identity.group([track("/L/A - B.wav.tmp.wav", artist: "A", title: "B.wav.tmp")])
        var state = LibraryState()
        state.playlists = [Playlist(name: "P", songIDs: [before[0].id])]
        let lost = state.remapSongIDs(old: before, new: [])
        XCTAssertEqual(lost.count, 1)
        XCTAssertTrue(state.playlists[0].songIDs.isEmpty)
    }

    func testOldLibraryFilesStillLoad() throws {
        let json = #"{"tracks":[],"bestPath":{"a|b":"/x.flac"},"rule":{"template":"{artist} - {title}"}}"#
        let state = try JSONDecoder().decode(LibraryState.self, from: Data(json.utf8))
        XCTAssertEqual(state.bestPath["a|b"], "/x.flac")
        XCTAssertEqual(state.rule.template, "{artist} - {title}")
        XCTAssertTrue(state.playlists.isEmpty)
    }
}

final class ReorganizeTests: XCTestCase {
    func testMoveAndUndo() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let best = root.appendingPathComponent("Best"), mp3 = root.appendingPathComponent("MP3")
        let old = best.appendingPathComponent("Yazoo/Yazoo - Don't Go.flac")
        try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: mp3, withIntermediateDirectories: true)
        fm.createFile(atPath: old.path, contents: Data([1, 2, 3]))

        let song = Identity.group([track("/src/Yazoo - Don't Go.flac", artist: "Yazoo", title: "Don't Go")])[0]
        var state = LibraryState()
        state.bestPath[song.id] = old.path
        state.songGroups[song.id] = "New Wave & Synth"
        let plan = Reorganizer.plan(songs: [song], state: state,
                                    rule: NamingRule(template: "{group}/{artist} - {title}"),
                                    roots: LibraryRoots(best: best, mp3: mp3))
        XCTAssertEqual(plan.moves.count, 1)
        let result = Reorganizer.run(plan.moves)
        XCTAssertEqual(result.done.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: best.appendingPathComponent("New Wave & Synth/Yazoo - Don't Go.flac").path))
        XCTAssertFalse(fm.fileExists(atPath: old.path))

        Reorganizer.removeEmptyFolders(under: best)
        XCTAssertFalse(fm.fileExists(atPath: best.appendingPathComponent("Yazoo").path))

        let back = Reorganizer.run(Reorganizer.undoMoves(result))
        XCTAssertEqual(back.done.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: old.path))
    }
}

final class SoundCompareTests: XCTestCase {
    func testIdenticalAndDifferentFingerprints() {
        var rng = SystemRandomNumberGenerator()
        let values = (0..<800).map { _ in UInt32.random(in: .min ... .max, using: &rng) }
        let a = Fingerprint(values: values, duration: 100)
        let same = SoundCompare.compare(a, Fingerprint(values: values, duration: 100), pathA: "a", pathB: "b")
        XCTAssertGreaterThan(same.similarity, 0.99)
        XCTAssertTrue(same.differences.isEmpty)
        let other = Fingerprint(values: (0..<800).map { _ in UInt32.random(in: .min ... .max, using: &rng) }, duration: 100)
        XCTAssertLessThan(SoundCompare.compare(a, other, pathA: "a", pathB: "c").similarity, SoundCompare.differentThreshold)
    }
}
