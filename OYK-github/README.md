# OYK — Organise Your Kollection

**One DJ library, in two qualities.** OYK is a free, open-source Mac app that turns a messy music collection into two tidy libraries with the same structure:

- **Best** — the highest quality you have. FLAC stays FLAC; WAV becomes AIFF (same quality, but tags and artwork actually show up on CDJs).
- **MP3** (optional) — the same library as MP3 320, for players that don't read FLAC. Turn it off in Setup if you only need the Best library.

OYK only ever **reads** your original files. It copies and converts into the new libraries and never moves, edits or deletes your originals.

![Library](docs/screenshots/library.png)

## Features

**Library**
- Scans your music folders and groups files into songs. A song you have as FLAC *and* MP3 shows both as format chips.
- Builds the Best library (and the MP3 library, if you use it) in one go — with a full preview of every file first. Resumable: stop any time, run again, finished files are skipped.
- **Add batch**: drop in a folder of new tracks, review, confirm. Sort by *date added* to find them.
- **Folder structure from a rule** you choose, e.g. `{group}/{artist} - {title}`. Change it later and **Reorganise** moves the files (a rename on the same drive — seconds, not hours), with undo.

**Duplicates — decided by ear**
- Compares files by **sound** (Chromaprint fingerprints), not just by name.
- Same recording → keeps the best copy. Cut-off copy → keeps the longest. Really a different version (extended, edit, remix) → keeps both as separate songs.
- Only asks you when it's unsure — with **waveforms**, the differing parts highlighted, and play buttons that jump to where the versions differ.
- **Compare & accept all** for the lot; every decision stays changeable.
- **Identify** a file by its sound via AcoustID/MusicBrainz to get its real title and mix name.

**Groups — your own genres**
- One group per song, like crates (*House, New Wave & Synth, Hip-hop & R&B…*). Start from a set (Open format, Electronic, Urban) or from scratch.
- Suggestions from the same artist, the file's genre tag and MusicBrainz artist tags — translated into *your* groups. Accept all, or drag songs onto a group.
- Your group is written as the genre tag of the library copies and can drive the folder structure.

**Playlists**
- Import Serato crates. Make playlists by dragging songs onto them.
- Export any playlist as **Best** or **MP3** version: Serato crate, rekordbox XML (one playlist or all), `.m3u8`, or copy the files to a USB stick.

**Issues you can fix**
- Unreadable tags, failed conversions, unmatched playlist tracks, leftover temporary files… each with an explanation and a **Fix** button. **Copy diagnostics** (⌥⌘D) for bug reports.

OYK never writes to rekordbox's or Serato's own databases — only to files they import (XML, crates).

## Requirements

- macOS 14 (Sonoma) or later
- Xcode (from the App Store) or the Command Line Tools: `xcode-select --install`
- [Homebrew](https://brew.sh), then:
  ```sh
  brew install ffmpeg        # required: reading tags, converting, waveforms
  brew install chromaprint   # recommended: comparing duplicates by sound
  ```

OYK doesn't bundle ffmpeg or Chromaprint (licensing); it finds them in `/opt/homebrew/bin` or `/usr/local/bin`.

## Install (build from source)

Download the code (green **Code** button › **Download ZIP**) and unzip it, or `git clone https://github.com/KyoSch/Organise-Your-Kollection.git`. Then in Terminal:

```sh
cd path/to/Organise-Your-Kollection
bash make-app.sh            # builds OYK.app and puts it in /Applications
```

Open OYK from Applications or Spotlight. The first time, macOS asks for access to your music folders and external drives — allow it.

To develop: open the folder in Xcode (`File › Open…`, select the folder with `Package.swift`), pick the **OYK** scheme and press ⌘R. Run the engine tests with ⌘U or `swift test`.

### Make a .dmg to share

```sh
bash make-dmg.sh            # → build/OYK-<version>.dmg
```

The disk image holds OYK.app, an Applications shortcut and a short "Read me first". It runs on Apple-silicon Macs with macOS 14 or newer.

> OYK isn't signed with an Apple Developer ID, so a downloaded copy opens only after right-click › **Open** (or System Settings › Privacy & Security › **Open Anyway**). Building it yourself avoids that.

## First run

1. **Setup** → add your music folders (sources) and choose an empty folder for the **Best** library, e.g. on your music drive. Want an MP3 copy too? Tick "Also make an MP3 library" and pick a second folder.
2. **Scan now**.
3. **Duplicates** → *Compare & accept all*.
4. *(Optional)* **Groups** → pick a starting set, accept suggestions; in Setup choose the rule *Group / Artist - Title*.
5. **All songs** → **Build libraries**, review, *Copy & convert*.
6. Export your playlists to rekordbox or Serato.

Tip: try it on a small test folder first.

## Using the libraries in rekordbox and Serato

- **rekordbox**: in OYK choose *File › Export All Playlists for rekordbox…*. In rekordbox: *Preferences › Advanced › Database › rekordbox xml* → choose the file; *Preferences › View › Layout* → tick *rekordbox xml*; then right-click a playlist under *rekordbox xml › Playlists* → *Import Playlist*.
- **Serato**: click **Serato** on a playlist — the crate is written to the `_Serato_` folder of the drive that holds the files.
- Keep the drive's name the same: both programs store full file paths.

## Where OYK keeps its data

`~/Library/Application Support/OYK/` — `library.json` (with a `.bak` of the previous save), `fingerprints.json`, `issues.json`. Plain JSON. Delete the folder to start over.

## Command line

`oyk-cli` runs the engine without the app (also useful on Linux, where the app itself isn't available):

```sh
swift run oyk-cli scan ~/Music
swift run oyk-cli dupes ~/Music
swift run oyk-cli plan --best ~/Best --mp3 ~/MP3 --limit 20 --out plan.json ~/Music
swift run oyk-cli run plan.json
```

## Known limitations

- **Mac only** for the app. The engine and `oyk-cli` are plain Swift and should build on Linux; there's no Linux interface (yet).
- **rekordbox** is updated through XML import only; after a Reorganise, remove missing tracks in rekordbox and import your playlists again.
- **Genres**: online suggestions use MusicBrainz artist tags; Discogs and audio-based genre detection aren't in yet.
- **AcoustID** needs a free application key (Setup → Identify tracks).
- Tested on one large real-world library so far — please report what breaks (*Copy diagnostics* helps).

## Project layout

- `Sources/OYKCore` — the engine: scanning, song identity, sound comparison, naming rules, planning, conversion, reorganising, crates, playlists, groups. No UI code.
- `Sources/OYKApp` — the SwiftUI app.
- `Sources/oyk-cli` — command-line tool.
- `Tests/OYKCoreTests` — engine tests (run in CI on every push).

## License

MIT — see [LICENSE](LICENSE). ffmpeg and Chromaprint are separate projects with their own licenses.
