import SwiftUI
import AppKit
import UniformTypeIdentifiers
import OYKCore

/// Drop a new batch folder in; review before anything is written.
struct BatchView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Add a batch").font(.title2.weight(.semibold))
            Text("Pick a folder of new tracks. OYK reads them, shows where each file will go in your Best and MP3 libraries, and only copies after you confirm. New songs are not added to any playlist — you do that yourself from the library.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            Button("Choose folder…") {
                if let url = pickFolder(prompt: "Use this batch") { model.previewBatch(url) }
            }
            .controlSize(.large)
            .disabled(model.busy || model.roots == nil)
            if model.roots == nil {
                Text("Set your Best and MP3 library folders in Setup first.").font(.callout).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, model.roots != nil else { return false }
            model.previewBatch(url); return true
        }
        .navigationTitle("Add batch")
    }
}

/// Shown before any build/batch: every file, where it goes, and how.
struct PlanReviewView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let plan: Plan

    var body: some View {
        let convert = plan.actions.filter { $0.kind != .copy }.count
        VStack(alignment: .leading, spacing: 12) {
            Text(model.pendingIsBatch ? "Review new batch" : "Review library build").font(.title2.weight(.semibold))
            Text("\(plan.bestPathBySong.count) songs → \(plan.actions.count) files (\(plan.actions.count - convert) copied, \(convert) converted). Your original files are only read, never moved or deleted. Files that already exist are skipped, so you can stop and resume.")
                .foregroundStyle(.secondary)
            if !plan.flaggedSongIDs.isEmpty {
                Label("\(plan.flaggedSongIDs.count) songs have same-format duplicates. OYK uses the ★ copy — check Duplicates if you want to choose.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Table(plan.actions) {
                TableColumn("Library") { a in FormatChip(label: a.library == .best ? "BEST" : "MP3") }.width(50)
                TableColumn("How") { a in Text(a.kind == .copy ? "copy" : (a.kind == .toAIFF ? "→ AIFF" : "→ MP3 320")) }.width(70)
                TableColumn("From") { a in Text(URL(fileURLWithPath: a.source).lastPathComponent).lineLimit(1) }
                TableColumn("To") { a in Text(a.destination).lineLimit(1).truncationMode(.head) }
            }
            HStack {
                Spacer()
                Button(model.pendingIsBatch ? "Cancel batch" : "Cancel") { model.cancelPendingPlan(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Copy & convert") { model.applyPendingPlan(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 900, minHeight: 560)
    }
}

@MainActor
func pickFolder(prompt: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = prompt
    return panel.runModal() == .OK ? panel.url : nil
}

@MainActor
func pickFile(types: [String], prompt: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
    panel.prompt = prompt
    return panel.runModal() == .OK ? panel.url : nil
}
