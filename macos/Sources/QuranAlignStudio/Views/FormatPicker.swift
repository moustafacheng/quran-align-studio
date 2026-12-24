import StudioCore
import SwiftUI

/// The toolbar's output format menu: QUL by default, the other built-in formats, the
/// user's saved custom formats, and "Custom Format…" to make a new one.
struct FormatPicker: View {
    @Environment(StudioModel.self) private var model
    var onCustom: () -> Void

    var body: some View {
        Menu {
            Section("QUL") {
                choice(.qul, detail: "data.json per ayah, surah-data.json per surah")
                choice(.builtIn(.qulAyah), detail: BuiltInFormat.qulAyah.detail)
                choice(.builtIn(.qulSurah), detail: BuiltInFormat.qulSurah.detail)
            }
            Section("Other") {
                ForEach([BuiltInFormat.srt, .vtt, .json], id: \.self) { f in
                    choice(.builtIn(f), detail: f.detail)
                }
            }
            if !model.customFormats.isEmpty {
                Section("Custom") {
                    ForEach(model.customFormats, id: \.self) { url in
                        choice(.custom(url), detail: nil)
                    }
                }
            }
            Divider()
            Button("Custom Format…", action: onCustom)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "curlybraces")
                Text(model.format.title)
            }
        }
        .menuStyle(.button)
        .fixedSize()
        .help("Output format")
        .disabled(model.isRunning)
    }

    private func choice(_ c: OutputFormatChoice, detail: String?) -> some View {
        Button {
            model.format = c
        } label: {
            if model.format == c {
                Label(c.title, systemImage: "checkmark")
            } else {
                Text(c.title)
            }
            if let detail { Text(detail) }
        }
    }
}
