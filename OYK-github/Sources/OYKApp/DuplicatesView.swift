import SwiftUI
import AppKit
import AVFoundation
import OYKCore

/// Plays one file at a time. The file stays loaded, so clicking around in the
/// waveform only seeks (instant). Files load in the background; OGG/WMA are
/// converted to a temporary WAV first.
@MainActor
final class AudioPreview: ObservableObject {
    @Published private(set) var playingPath: String?     // loaded file (playing or paused)
    @Published private(set) var isPlaying = false
    @Published private(set) var loadingPath: String?
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var tempFiles: [String: URL] = [:]

    var fileName: String { playingPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "" }

    /// Play/pause button: pauses this file if it's playing, otherwise plays it.
    func toggle(_ path: String, tools: Tools?) {
        if playingPath == path {
            isPlaying ? pause() : resume()
        } else {
            play(path, at: 0, tools: tools)
        }
    }

    /// Play from a point (waveform click). Instant when the file is already loaded.
    func play(_ path: String, at seconds: Double, tools: Tools?) {
        if playingPath == path, let p = player {
            p.currentTime = max(0, min(seconds, p.duration - 0.5))
            p.play()
            isPlaying = true
            currentTime = p.currentTime
            startTimer()
            return
        }
        stop()
        loadingPath = path
        let cached = tempFiles[path]
        Task.detached(priority: .userInitiated) {
            // OGG/WMA: AVFoundation can't play them, so convert to a temporary WAV first.
            let source = URL(fileURLWithPath: path)
            let needsConversion = ["ogg", "oga", "wma"].contains(source.pathExtension.lowercased())
            let temp: URL? = {
                guard needsConversion, cached == nil, let tools else { return nil }
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
                let r = try? Shell.run(tools.ffmpeg, ["-v", "error", "-nostdin", "-y", "-i", path, tmp.path])
                return r?.status == 0 ? tmp : nil
            }()
            if needsConversion && cached == nil && temp == nil {
                await MainActor.run { self.loadingPath = nil }
                return
            }
            let url = needsConversion ? (cached ?? temp ?? source) : source
            let p = try? AVAudioPlayer(contentsOf: url)
            p?.prepareToPlay()
            await MainActor.run {
                if let temp { self.tempFiles[path] = temp }
                // Ignore if the user clicked something else meanwhile.
                guard self.loadingPath == path else { return }
                self.loadingPath = nil
                guard let p else { return }
                self.player = p
                self.playingPath = path
                self.duration = p.duration
                p.currentTime = max(0, min(seconds, p.duration - 0.5))
                p.play()
                self.isPlaying = true
                self.currentTime = p.currentTime
                self.startTimer()
            }
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        timer?.invalidate()
    }

    func resume() {
        guard let p = player else { return }
        p.play()
        isPlaying = true
        startTimer()
    }

    func stop() {
        timer?.invalidate(); timer = nil
        player?.stop(); player = nil
        playingPath = nil; isPlaying = false; loadingPath = nil
        currentTime = 0; duration = 0
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = self.player else { return }
                self.currentTime = p.currentTime
                if !p.isPlaying && self.isPlaying { self.isPlaying = false; self.timer?.invalidate() }
            }
        }
    }
}

/// Bar at the bottom while something is loaded: what's playing, pause, stop.
struct MiniPlayer: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var audio: AudioPreview

    var body: some View {
        if audio.playingPath != nil || audio.loadingPath != nil {
            HStack(spacing: 12) {
                if audio.loadingPath != nil {
                    ProgressView().controlSize(.small)
                    Text("Loading…").font(.callout).foregroundStyle(.secondary)
                } else {
                    Button {
                        audio.isPlaying ? audio.pause() : audio.resume()
                    } label: {
                        Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill").frame(width: 16)
                    }
                    .help("Play/pause")
                    Button { audio.stop() } label: { Image(systemName: "stop.fill") }
                        .help("Stop")
                    Text(audio.fileName).font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\(VersionChecker.clock(audio.currentTime)) / \(VersionChecker.clock(audio.duration))")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Color.oykOrange.opacity(0.12))
            .overlay(alignment: .top) { Divider() }
        }
    }
}

struct DuplicatesView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var audio = AudioPreview()
    @AppStorage("compareAllFormats") private var includeMultiFormat = false
    @AppStorage("compareSameArtist") private var includeSameArtist = true
    @State private var showAuto = false
    @State private var confirmAll = false

    var body: some View {
        let checks = model.state.checks
        let needsYou = model.flaggedSongs
        let unchecked = needsYou.filter { checks[$0.id] == nil }
        let toCheck = needsYou.filter { checks[$0.id] != nil }
        let auto = model.checkedSongs.filter { s in
            guard let c = checks[s.id] else { return false }
            return c.verdict != .uncertain || c.resolvedByUser
        }

        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Duplicates").font(.system(size: 22, weight: .bold, design: .rounded))
                    Text(unchecked.isEmpty
                         ? "OYK decided what it could. Only the songs marked ⚠ need your ears."
                         : "\(unchecked.count) songs not compared yet. OYK listens to each file and only asks you when it isn't sure.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if !needsYou.isEmpty || includeSameArtist {
                    Button(needsYou.isEmpty ? "Find & accept duplicates"
                           : unchecked.isEmpty ? "Accept all suggestions (\(toCheck.count))" : "Compare & accept all (\(needsYou.count))") {
                        confirmAll = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy)
                    .confirmationDialog(needsYou.isEmpty ? "Look for more duplicates and accept every suggestion?"
                                        : unchecked.isEmpty ? "Apply OYK's suggestion to \(toCheck.count) songs?"
                                        : "Compare \(needsYou.count) songs and accept every suggestion?",
                                        isPresented: $confirmAll) {
                        Button(unchecked.isEmpty && !needsYou.isEmpty ? "Accept all" : "Compare & accept all") {
                            if unchecked.isEmpty && !needsYou.isEmpty && !includeSameArtist { model.acceptAllSuggestions() }
                            else { model.compareAll(includeMultiFormat: includeMultiFormat, sameArtist: includeSameArtist, acceptAfter: true) }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("OYK listens to each file: true duplicates keep the best copy, cut-off copies keep the longest, real other versions become separate songs. Nothing is deleted, and you can change each decision later under Decided automatically.")
                    }
                }
                Button { model.copyToClipboard(model.diagnosticsText(), what: "Diagnostics") } label: {
                    Image(systemName: "stethoscope")
                }
                .help("Copy diagnostics — paste them in the chat to debug")
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Also compare FLAC vs MP3 copies", isOn: $includeMultiFormat)
                    Toggle("Find the same song under another title", isOn: $includeSameArtist)
                        .help("Compares each artist's songs with each other by sound — catches files with a wrong or different title. Slower the first time.")
                }
                .toggleStyle(.checkbox).font(.callout)
                Button {
                    model.compareAll(includeMultiFormat: includeMultiFormat, sameArtist: includeSameArtist, acceptAfter: false)
                } label: { Label("Compare only", systemImage: "waveform") }
                    .help("Compare by sound without accepting — you review the uncertain ones yourself")
                    .disabled(model.busy)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()

            if needsYou.isEmpty && auto.isEmpty {
                ContentUnavailableView("No duplicates", systemImage: "checkmark.circle",
                                       description: Text("Every song has one file per format."))
            } else {
                List {
                    if !toCheck.isEmpty {
                        SectionHeader(title: "Check these", count: toCheck.count, icon: "exclamationmark.triangle.fill", color: .orange)
                        ForEach(toCheck) { song in
                            DuplicateRow(song: song, check: checks[song.id], audio: audio, startOpen: true)
                        }
                    }
                    if !unchecked.isEmpty {
                        HStack {
                            SectionHeader(title: "Not compared yet — OYK keeps the ★ copy for now", count: unchecked.count,
                                          icon: "questionmark.circle", color: .secondary)
                            Spacer()
                            Button("Keep ★ for all, without comparing") { model.keepBestForAll(unchecked) }
                                .buttonStyle(.link)
                                .help("Fast, but a remix or extended version could be treated as a duplicate")
                                .disabled(model.busy)
                        }
                        ForEach(unchecked) { song in
                            DuplicateRow(song: song, check: nil, audio: audio, startOpen: false)
                        }
                    }
                    if !auto.isEmpty {
                        Button { withAnimation { showAuto.toggle() } } label: {
                            HStack {
                                Image(systemName: "chevron.right").rotationEffect(.degrees(showAuto ? 90 : 0))
                                SectionHeader(title: "Decided automatically", count: auto.count,
                                              icon: "checkmark.circle.fill", color: .green)
                                Spacer()
                                Text(showAuto ? "Hide" : "Show").font(.callout).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if showAuto {
                            ForEach(auto) { song in
                                DuplicateRow(song: song, check: checks[song.id], audio: audio, startOpen: false)
                            }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { MiniPlayer(audio: audio) }
        .onDisappear { audio.stop() }
        .navigationTitle("Duplicates")
    }
}

struct SectionHeader: View {
    let title: String
    let count: Int
    let icon: String
    let color: Color
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(title).font(.headline)
            Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }
}

/// One song: a one-line summary of what OYK decided; click to open the details.
struct DuplicateRow: View {
    @EnvironmentObject var model: AppModel
    let song: Song
    let check: SongCheck?
    @ObservedObject var audio: AudioPreview
    let startOpen: Bool
    @State private var open: Bool? = nil

    var body: some View {
        let isOpen = open ?? startOpen
        let tracks = allTracks
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open = !isOpen } } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    statusIcon
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(song.displayTitle).font(.body.weight(.semibold)).lineLimit(1)
                            Text(song.displayArtist).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(decision(tracks)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        ForEach(Array(Set(tracks.map(\.format))).sorted { $0.qualityRank > $1.qualityRank }, id: \.self) { f in
                            FormatChip(label: "\(f.label) ×\(tracks.filter { $0.format == f }.count)", color: f.chipColor)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                ReviewCard(song: song, tracks: tracks, check: check, audio: audio)
                    .padding(.leading, 22)
            }
        }
        .padding(.vertical, 4)
    }

    /// For a split song, show every version, not just the main one.
    var allTracks: [Track] {
        guard let check else { return song.tracks }
        let paths = Set(check.groups.flatMap { $0 })
        let found = model.state.effectiveTracks.filter { paths.contains($0.path) }
        return found.isEmpty ? song.tracks : found
    }

    @ViewBuilder var statusIcon: some View {
        switch (check?.verdict, check?.resolvedByUser ?? false) {
        case (.some(.identical), _):
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Same recording — keeping the best copy")
        case (.some(.differentVersions), _):
            Image(systemName: "arrow.triangle.branch").foregroundStyle(Color.oykTeal).help("Different versions — kept as separate songs")
        case (.some(.uncertain), false):
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("Needs a listen")
        default:
            Image(systemName: "questionmark.circle").foregroundStyle(.secondary).help("Not compared yet")
        }
    }

    func decision(_ tracks: [Track]) -> String {
        let keep = model.chosenBest[song.id] ?? song.best.path
        let keepTrack = tracks.first { $0.path == keep } ?? song.best
        let keepText = "keeping \(keepTrack.format.label)" + (keepTrack.duration.map { " · \(VersionChecker.clock($0))" } ?? "")
        guard let check else { return "\(tracks.count) files · \(keepText)" }
        switch check.verdict {
        case .identical: return "Same recording ×\(tracks.count) · \(keepText)"
        case .differentVersions:
            let names = check.groups.enumerated().map { i, g in
                i == 0 ? "Original" : (g.first.flatMap { model.state.variants[$0] } ?? "Version \(i + 1)")
            }
            return "\(check.groups.count) versions: " + names.joined(separator: ", ")
        case .uncertain: return check.summary
        }
    }
}

/// Details for one song: every file with waveform, play, ★ and the decision buttons.
struct ReviewCard: View {
    @EnvironmentObject var model: AppModel
    let song: Song
    let tracks: [Track]
    let check: SongCheck?
    @ObservedObject var audio: AudioPreview
    @State private var splitting = false
    @State private var labels: [String: String] = [:]

    var body: some View {
        let chosen = model.chosenBest[song.id] ?? song.best.path
        let maxDuration = tracks.compactMap(\.duration).max() ?? 1
        VStack(alignment: .leading, spacing: 10) {
            if let check, check.verdict == .uncertain {
                Label(check.summary, systemImage: "ear")
                    .font(.callout).foregroundStyle(Color.oykOrange)
                if !check.resolvedByUser {
                    Label(model.suggestion(for: song, tracks: tracks, check: check).text, systemImage: "lightbulb")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            ForEach(tracks.sorted { $0.qualityScore > $1.qualityScore }) { t in
                let cmp = check?.comparisons.first { $0.b == t.path }
                HStack(spacing: 10) {
                    PlayButton(path: t.path, audio: audio).font(.title2)

                    Button { model.chosenBest[song.id] = t.path } label: {
                        Image(systemName: t.path == chosen ? "star.fill" : "star")
                            .foregroundStyle(t.path == chosen ? Color.yellow : Color.secondary)
                    }.buttonStyle(.plain).help("Keep this copy")

                    FormatChip(label: t.format.label, color: t.format.chipColor)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if let v = model.state.variants[t.path] {
                                Text(v).font(.caption.weight(.semibold)).foregroundStyle(Color.oykTeal)
                            }
                            Text(t.fileName).lineLimit(1).truncationMode(.middle)
                            Text(detail(t)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            if let cmp {
                                Text("\(Int(cmp.similarity * 100))% match")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(cmp.sameRecording ? Color.green : Color.orange)
                            }
                        }
                        WaveformView(path: t.path, duration: t.duration ?? 0, maxDuration: maxDuration,
                                     differences: cmp?.differences ?? [], audio: audio)
                    }
                    if let first = cmp?.differences.first {
                        Button("▶ \(VersionChecker.clock(first.lowerBound))") {
                            audio.play(t.path, at: max(0, first.lowerBound - 3), tools: model.tools)
                        }
                        .help("Play from just before the part that differs")
                    }
                    IdentifyButton(track: t) { match, useAsVersion in
                        if useAsVersion {
                            labels[t.path] = match.mixName ?? match.title
                            splitting = true
                        } else {
                            model.applyTags(match, to: t.path)
                        }
                    }
                    Button { NSWorkspace.shared.activateFileViewerSelecting([t.url]) } label: {
                        Image(systemName: "folder")
                    }.buttonStyle(.borderless).help("Show in Finder")
                }
                if splitting, t.path != chosen {
                    HStack {
                        Text("Name this version:").font(.callout).foregroundStyle(.secondary)
                        TextField("e.g. Extended Mix", text: Binding(get: { labels[t.path] ?? suggestion(t) },
                                                                    set: { labels[t.path] = $0 }))
                            .textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    }
                    .padding(.leading, 64)
                }
            }

            HStack {
                Spacer()
                if splitting {
                    Button("Cancel") { splitting = false }
                    Button("Keep as separate songs") {
                        var newLabels: [String: String] = [:]
                        for t in tracks where t.path != chosen { newLabels[t.path] = labels[t.path] ?? suggestion(t) }
                        model.resolve(song.id, sameSong: false, labels: newLabels)
                    }.buttonStyle(.borderedProminent)
                } else if check?.verdict == .differentVersions {
                    Button("Merge back into one song") {
                        model.mergeVersions(tracks.map(\.path))
                        model.resolve(song.id, sameSong: true, keep: chosen)
                    }
                } else if let check, check.verdict == .uncertain, !check.resolvedByUser {
                    Button("Different versions…") { splitting = true }
                    Button("Same song — keep ★") { model.resolve(song.id, sameSong: true, keep: chosen) }
                    Button("Accept suggestion") {
                        model.accept(model.suggestion(for: song, tracks: tracks, check: check), for: song.id)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Different versions…") { splitting = true }
                    Button(check?.verdict == .identical ? "Keep ★" : "Same song — keep ★") {
                        model.resolve(song.id, sameSong: true, keep: chosen)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    func suggestion(_ t: Track) -> String {
        let main = tracks.first { $0.path == (model.chosenBest[song.id] ?? song.best.path) }
        return AppModel.versionLabel(t, main: main)
    }

    func detail(_ t: Track) -> String {
        var parts: [String] = []
        if let d = t.duration { parts.append(VersionChecker.clock(d)) }
        if t.format.isLossless { parts.append("\(t.bitDepth ?? 16)-bit") }
        else if let br = t.bitRate { parts.append("\(br / 1000)k") }
        return parts.joined(separator: " · ")
    }
}

/// Real waveform of a file, scaled to the longest copy so lengths line up.
/// Parts that differ from the kept copy are orange. Click anywhere to play from there.
struct WaveformView: View {
    @EnvironmentObject var model: AppModel
    let path: String
    let duration: Double
    let maxDuration: Double
    let differences: [ClosedRange<Double>]
    @ObservedObject var audio: AudioPreview
    @State private var peaks: [Float] = []
    @State private var decodedSeconds: Double = 0

    var body: some View {
        // Fall back to the decoded length when the file doesn't report one.
        let duration = self.duration > 0 ? self.duration : decodedSeconds
        GeometryReader { geo in
            let total = max(maxDuration, duration, 1)
            let width = geo.size.width * CGFloat(min(1, duration / total))
            let h = geo.size.height
            ZStack(alignment: .leading) {
                Canvas { ctx, size in
                    guard !peaks.isEmpty, duration > 0 else {
                        ctx.fill(Path(roundedRect: CGRect(x: 0, y: h / 2 - 1, width: width, height: 2), cornerRadius: 1),
                                 with: .color(.secondary.opacity(0.3)))
                        return
                    }
                    let barW: CGFloat = 2, gap: CGFloat = 1
                    let bars = Int(width / (barW + gap))
                    for i in 0..<max(bars, 1) {
                        let x = CGFloat(i) * (barW + gap)
                        let seconds = Double(x / width) * duration
                        let p = peaks[min(peaks.count - 1, Int(Double(i) / Double(max(bars, 1)) * Double(peaks.count)))]
                        let bh = max(2, CGFloat(p) * h)
                        let differs = differences.contains { $0.contains(seconds) }
                        let played = audio.playingPath == path && seconds <= audio.currentTime
                        let color: Color
                        if differs { color = Color.oykOrange }
                        else if played { color = Color.primary.opacity(0.85) }
                        else { color = Color.secondary.opacity(0.55) }
                        ctx.fill(Path(roundedRect: CGRect(x: x, y: (h - bh) / 2, width: barW, height: bh), cornerRadius: 1),
                                 with: .color(color))
                    }
                }
                if audio.playingPath == path, duration > 0 {
                    Rectangle().fill(Color.oykOrange).frame(width: 2)
                        .offset(x: width * CGFloat(audio.currentTime / duration))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard duration > 0, location.x <= width else { return }
                audio.play(path, at: Double(location.x / width) * duration, tools: model.tools)
            }
        }
        .frame(height: 34)
        .help("Click to play from that point")
        .task(id: path) {
            let w = await model.waveform(for: path)
            peaks = w.peaks
            decodedSeconds = w.seconds
        }
    }
}

/// Looks the file up on AcoustID and offers the results.
struct IdentifyButton: View {
    @EnvironmentObject var model: AppModel
    let track: Track
    /// (match, useAsVersionName)
    let onPick: (AcoustIDMatch, Bool) -> Void
    @State private var open = false
    @State private var loading = false
    @State private var matches: [AcoustIDMatch] = []
    @State private var error: String?

    var body: some View {
        Button {
            open = true
            guard matches.isEmpty, !loading else { return }
            loading = true; error = nil
            Task {
                do { matches = try await model.identify(track) }
                catch { self.error = error.localizedDescription }
                loading = false
            }
        } label: { Image(systemName: "magnifyingglass") }
        .buttonStyle(.borderless)
        .help("Identify by sound (AcoustID)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("What is this file?").font(.headline)
                Text(track.fileName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if loading { ProgressView("Listening…").padding(.vertical, 8) }
                if let error {
                    Text(error).font(.callout).foregroundStyle(.orange)
                    if model.acoustIDKey.isEmpty {
                        Button("Open Setup") { open = false; model.destination = .setup }
                    }
                }
                if !loading, error == nil, matches.isEmpty {
                    Text("No match found — this recording isn't in AcoustID yet.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(matches) { m in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(m.title).font(.callout.weight(.semibold))
                            Spacer()
                            Text("\(Int(m.score * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        let parts: [String?] = [m.artist, m.album, m.duration.map(VersionChecker.clock)]
                        Text(parts.compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Use as tags") { onPick(m, false); open = false }
                            if let mix = m.mixName {
                                Button("Name version “\(mix)”") { onPick(m, true); open = false }
                            }
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(14)
            .frame(width: 380)
        }
    }
}

/// Play/pause for one file; shows a spinner while it loads.
struct PlayButton: View {
    @EnvironmentObject var model: AppModel
    let path: String
    @ObservedObject var audio: AudioPreview

    var body: some View {
        Button { audio.toggle(path, tools: model.tools) } label: {
            if audio.loadingPath == path {
                ProgressView().controlSize(.small).frame(width: 22, height: 22)
            } else {
                Image(systemName: audio.playingPath == path && audio.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .foregroundStyle(Color.oykOrange)
            }
        }
        .buttonStyle(.plain)
        .help(audio.playingPath == path && audio.isPlaying ? "Pause" : "Play")
    }
}
