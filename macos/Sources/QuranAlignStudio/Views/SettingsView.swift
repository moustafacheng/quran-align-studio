import AppKit
import StudioCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            ConversionSettings().tabItem { Label("Conversion", systemImage: "waveform") }
            EngineSettings().tabItem { Label("Engine", systemImage: "cpu") }
        }
        .frame(width: 540)
        .padding(20)
    }
}

private struct ConversionSettings: View {
    @Environment(StudioModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            if model.isRunning {
                Text("These can be changed when the files being converted are done.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Save to") {
                    HStack {
                        Text(model.outputFolder?.path ?? "Not chosen").lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(model.outputFolder == nil ? .secondary : .primary)
                        Button("Choose…") { model.chooseOutputFolder() }
                    }
                }
            }
            Section {
                Toggle(isOn: $model.selfCheck) {
                    Text("Self-check after converting")
                    Text("A second pass checks each file and lists the few seconds worth listening to. Takes about twice as long.")
                }
                Toggle(isOn: $model.cutAudio) {
                    Text("Cut surah recordings into per-ayah mp3s")
                    Text("Off: JSON only. On: also writes audio/SSSAAA.mp3 and a per-ayah data.json.")
                }
                Toggle(isOn: $model.resume) {
                    Text("Skip files already converted with the same settings")
                }
            }
            Section {
                Stepper(value: $model.jobs, in: 1...StudioModel.mostJobs) {
                    LabeledContent("Files at once", value: "\(model.jobs)")
                }
                Picker("Repeated words", selection: $model.repeatsInline) {
                    Text("Separate repeats field").tag(false)
                    Text("Inline, as QUL's own files").tag(true)
                }
                TextField("Audio URL", text: $model.audioURLTemplate,
                          prompt: Text("https://cdn.example.com/reciter/{file}"))
                Text("For audio_url in data.json. {file}, {stem}, {path}, {surah}, {ayah}. Empty: the path relative to the output folder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .disabled(model.isRunning)
    }
}

private struct EngineSettings: View {
    @Environment(StudioModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Status") {
                status("Engine", ok: model.health.location != nil,
                       value: model.health.location.map { "\($0.executable.path) (\($0.source.rawValue))" } ?? "not found")
                status("Version", ok: model.health.version != nil, value: model.health.version ?? "–")
                status("ffmpeg", ok: model.health.ffmpegPath != nil, value: model.health.ffmpegPath ?? "not found")
                status("Model", ok: model.health.modelPresent,
                       value: model.health.modelPresent ? (model.health.modelPath ?? "present") : "not downloaded")
                HStack {
                    Button("Check Again") { model.checkEngine() }
                    if model.health.location != nil && !model.health.modelPresent {
                        Button("Download Model (19 MB)") { model.downloadModel() }
                            .disabled(model.downloadingModel)
                    }
                    if model.checkingEngine || model.downloadingModel { ProgressView().controlSize(.small) }
                }
            }
            Section("Location") {
                HStack {
                    TextField("quran-align path", text: $model.customEnginePath, prompt: Text("Found automatically"))
                        .onSubmit { model.checkEngine() }
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = true
                        panel.canChooseDirectories = false
                        panel.showsHiddenFiles = true
                        if panel.runModal() == .OK, let url = panel.url {
                            model.customEnginePath = url.path
                            model.checkEngine()
                        }
                    }
                }
                Text("Used instead of the app's own engine. Leave empty to use the one bundled with the app, or one installed with pipx or pip.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Install") {
                Text("The app runs the open-source quran-align engine on this Mac. To install it:")
                    .font(.callout)
                Text("brew install ffmpeg pipx\npipx install git+https://github.com/moustafacheng/quran-align\nquran-align model --download")
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                Text("The model download is the only time anything goes online. Audio never leaves this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func status(_ label: String, ok: Bool, value: String) -> some View {
        LabeledContent {
            Text(value).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        } label: {
            Label(label, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? Palette.verified : Palette.failed)
        }
    }
}
