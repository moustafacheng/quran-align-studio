import AppKit
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(StudioModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @State private var dropTargeted = false
    @State private var reviewing: FileItem?
    @State private var editingFormat = false

    var body: some View {
        VStack(spacing: 0) {
            if let problem = model.health.problem, !model.checkingEngine {
                EngineBanner(problem: problem)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if model.outputFolder == nil && !model.items.isEmpty {
                ChooseFolderBar()
            }
            // A few at a time, so that they never push the queue out of the window.
            ForEach(model.notices.prefix(3)) { notice in
                MessageBar(notice: notice) { model.dismiss(notice) }
            }
            if model.notices.count > 3 {
                HStack {
                    Text("\(model.notices.count - 3) more").foregroundStyle(.secondary)
                    Spacer()
                    Button("Dismiss All") { model.dismissAllNotices() }.buttonStyle(.borderless)
                }
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
            }

            ZStack {
                if model.items.isEmpty {
                    EmptyDropView(targeted: dropTargeted)
                        .transition(.opacity)
                } else {
                    queue
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footer
        }
        .frame(minWidth: 640, minHeight: 420)
        .dropDestination(for: URL.self) { urls, _ in
            model.accept(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted && !model.items.isEmpty {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Palette.convert, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .background(Palette.convert.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(8)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : Motion.hover, value: dropTargeted)
        .animation(reduceMotion ? nil : Motion.row, value: model.items.isEmpty)
        .toolbar { toolbar }
        .sheet(item: $reviewing) { item in ReviewView(item: item) }
        .sheet(isPresented: $editingFormat) {
            FormatEditorView { saved in
                model.reloadCustomFormats()
                if let saved { model.format = .custom(saved) }
            }
        }
        .task { model.checkEngine() }
    }

    // MARK: Queue

    private var queue: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(model.items) { item in
                    FileRowView(item: item,
                                onReview: { reviewing = item },
                                onPreview: { if let r = item.previewRequest { openWindow(id: "preview", value: r) } },
                                onRetry: { model.retry(item) },
                                onRemove: { model.remove(item) },
                                canRemove: model.canRemove(item))
                        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                removal: .opacity.combined(with: .scale(scale: 0.96))))
                }
            }
            .padding(12)
            // Rows glide in, unless there are so many that it would only hold things up.
            .animation(reduceMotion || model.items.count > 200 ? nil : Motion.row, value: model.items.count)
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                model.chooseOutputFolder()
            } label: {
                Label(model.outputFolder?.lastPathComponent ?? "Choose Output Folder…", systemImage: "folder")
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)
            .help(model.outputFolder?.path ?? "Where the timestamp files are saved")

            if model.selfCheck {
                Label("Self-check", systemImage: "checkmark.shield").foregroundStyle(Palette.verify)
            }
            if model.cutAudio {
                Label("Cutting audio", systemImage: "scissors").foregroundStyle(.secondary)
            }

            Spacer()

            if !model.items.isEmpty {
                Text("\(model.totals.finished) of \(model.totals.files) done")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(model.totals.finished)))
                ProgressTrack(fraction: model.totals.fraction, tint: Palette.convert, active: false, height: 4)
                    .frame(width: 120)
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .animation(reduceMotion ? nil : Motion.progress, value: model.totals.finished)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = true
                panel.canChooseDirectories = true
                panel.allowedContentTypes = [.audio, .movie]
                if panel.runModal() == .OK { model.accept(panel.urls) }
            } label: {
                Label("Add Files", systemImage: "plus")
            }
            .help("Add audio or video files, or folders")
        }
        ToolbarItem(placement: .principal) {
            FormatPicker(onCustom: { editingFormat = true })
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isStopping {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Stopping…").foregroundStyle(.secondary)
                }
                .help("Saving what is done")
            } else if model.isBusy {
                Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                    .help("Stop, and keep what is done")
            } else if model.totals.stopped > 0 {
                Button { model.resumeStopped() } label: {
                    Label("Resume", systemImage: "play.fill").labelStyle(.titleAndIcon)
                }
                .disabled(!model.canStart)
                .help(startHelp("Convert the files that were stopped or are waiting"))
            } else if model.totals.waiting > 0 {
                Button { model.startIfReady() } label: { Label("Start", systemImage: "play.fill") }
                    .disabled(!model.canStart)
                    .help(startHelp("Convert the waiting files"))
            }
            Button { model.clearFinished() } label: { Label("Clear Finished", systemImage: "checklist.checked") }
                .disabled(model.totals.finished == 0)
                .help("Remove finished files from the list")
            SettingsLink { Label("Settings", systemImage: "gearshape") }
        }
    }

    private func startHelp(_ action: String) -> String {
        if model.outputFolder == nil { return "Choose an output folder first" }
        return model.health.isReady ? action : "The engine is not ready (see the banner)"
    }
}

// MARK: - Empty state

private struct EmptyDropView: View {
    var targeted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(targeted ? Palette.convert : Color.secondary.opacity(0.35),
                                  style: StrokeStyle(lineWidth: 2, dash: [9, 6]))
                    .frame(width: 128, height: 128)
                Image(systemName: targeted ? "arrow.down.circle.fill" : "waveform")
                    .font(.system(size: 42, weight: .light))
                    .foregroundStyle(targeted ? Palette.convert : .secondary)
                    .symbolEffect(.bounce, value: targeted)
                    .contentTransition(.symbolEffect(.replace))
            }
            .scaleEffect(targeted && !reduceMotion ? 1.06 : 1)
            Text("Drop recitation audio or video here")
                .font(.title3.weight(.semibold))
            Text("One file or a whole folder. Per-ayah files (002255.mp3) and whole surahs (067.mp3) both work; from a video (mp4, mov) the audio is saved as an mp3 next to the timings.\nEverything stays on this Mac.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
        }
        .padding(40)
        .animation(reduceMotion ? nil : Motion.appear, value: targeted)
    }
}

// MARK: - Banners

private struct EngineBanner: View {
    var problem: String
    @Environment(StudioModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "cpu").foregroundStyle(Palette.review)
            Text(problem).lineLimit(2)
            Spacer()
            if model.health.location != nil && model.health.ffmpegPath != nil && !model.health.modelPresent {
                Button {
                    model.downloadModel()
                } label: {
                    if model.downloadingModel { ProgressView().controlSize(.small) } else { Text("Download Model") }
                }
                .disabled(model.downloadingModel)
            }
            SettingsLink { Text("Set Up…") }
            Button("Check Again") { model.checkEngine() }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Palette.review.opacity(0.10))
    }
}

private struct ChooseFolderBar: View {
    @Environment(StudioModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.badge.questionmark").foregroundStyle(Palette.review)
            Text("Choose where the timestamp files are saved to start converting.")
            Spacer()
            Button("Choose Folder…") { model.chooseOutputFolder() }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Palette.review.opacity(0.08))
    }
}

private struct MessageBar: View {
    var notice: Notice
    var dismiss: () -> Void
    private var tint: Color { notice.kind == .error ? Palette.failed : Palette.review }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.kind == .error ? "exclamationmark.triangle.fill" : "info.circle.fill").foregroundStyle(tint)
            Text(notice.text).lineLimit(3).textSelection(.enabled)
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(tint.opacity(0.08))
    }
}
