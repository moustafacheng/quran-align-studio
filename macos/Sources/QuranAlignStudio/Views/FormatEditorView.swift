import StudioCore
import SwiftUI

/// Makes or edits a custom output format: the spec on the left, a live preview of Surah
/// Al-Ikhlas (sample timings) in that format on the right.
struct FormatEditorView: View {
    /// Called when the sheet closes, with the saved spec's file if one was saved.
    var onClose: (URL?) -> Void

    @Environment(StudioModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = CustomFormatStore.starter
    @State private var editing: URL?
    @State private var preview: FormatSpec.Preview?
    @State private var error: String?
    @State private var saveError: String?
    @State private var question: CustomFormatStore.SaveQuestion?
    @State private var confirmingDelete = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                editor.frame(minWidth: 320)
                previewPane.frame(minWidth: 300)
            }
            Divider()
            footer
        }
        .frame(minWidth: 820, minHeight: 540)
        .onAppear {
            // Editing starts from the custom format in use, if one is.
            if case let .custom(url) = model.format, let t = try? String(contentsOf: url, encoding: .utf8) {
                load(t, from: url)
            }
        }
        .task(id: text) {
            // A short pause so the preview follows typing without flickering on every key.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            render()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(editing.map { "Edit \(name($0))" } ?? "New Custom Format")
                .font(.headline)
            Spacer()
            Menu("Open") {
                Section("New from") {
                    Button("Compact (example)") { load(CustomFormatStore.starter, from: nil) }
                    ForEach(model.customFormats, id: \.self) { url in
                        Button("Copy of \(name(url))") { open(url, copy: true) }
                    }
                }
                if !model.customFormats.isEmpty {
                    Section("Edit") {
                        ForEach(model.customFormats, id: \.self) { url in
                            Button(name(url)) { open(url, copy: false) }
                        }
                    }
                }
            }
            .fixedSize()
        }
        .padding(14)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.background.secondary)
            fieldHelp
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
        }
    }

    private var fieldHelp: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("`\"$field\"` puts a value in, `\"{field:03}\"` formats one into text.")
            Text("Ayah: " + CustomFormatStore.ayahFields.joined(separator: ", "))
            Text("Surah (scope \"surah\"): " + CustomFormatStore.surahFields.joined(separator: ", "))
            Text("Word: " + CustomFormatStore.wordFields.joined(separator: ", "))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }

    private var previewPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: error == nil ? "eye" : "exclamationmark.triangle.fill")
                    .foregroundStyle(error == nil ? Color.secondary : Palette.failed)
                Text(error == nil ? (preview?.fileName ?? "Preview") : "Spec problem")
                    .font(.callout.weight(.medium))
                Spacer()
                Text("Sample timings, Surah 112").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(10)
            ScrollView([.vertical, .horizontal]) {
                Text(error ?? preview?.text ?? "")
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(error == nil ? Color.primary : Palette.failed)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(10)
            }
            .animation(.easeOut(duration: 0.15), value: error)
        }
        .background(.background)
    }

    private var footer: some View {
        HStack {
            if let saveError {
                Text(saveError).foregroundStyle(Palette.failed).font(.callout)
            }
            if let editing {
                Button("Delete Format…", role: .destructive) { confirmingDelete = true }
                    .confirmationDialog("Delete “\(name(editing))”?", isPresented: $confirmingDelete) {
                        Button("Delete", role: .destructive) { delete(editing) }
                    } message: {
                        Text("Files already converted with it are kept.")
                    }
            }
            Spacer()
            Button("Cancel") { dismiss(); onClose(nil) }
                .keyboardShortcut(.cancelAction)
            Button("Save and Use") { save() }
                .keyboardShortcut(.defaultAction)
                .disabled(error != nil)
        }
        .padding(14)
        .confirmationDialog(questionTitle, isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }),
                            presenting: question) { question in
            switch question {
            case .replace:
                Button("Replace", role: .destructive) { store(replacing: nil) }
            case let .rename(from: old, to: _):
                Button("Rename") { store(replacing: old) }
                Button("Keep Both") { store(replacing: nil) }
            }
        } message: { question in
            switch question {
            case .replace: Text("The format saved under this name will be lost. To keep it, change \"name\" in the text.")
            case .rename: Text("The name in the text has changed. Keep the format under its old name too?")
            }
        }
    }

    private var questionTitle: String {
        switch question {
        case let .replace(url): return "Replace “\(name(url))”?"
        case let .rename(from: old, to: new): return "Rename “\(name(old))” to “\(new)”?"
        case nil: return ""
        }
    }

    private func name(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    private func open(_ url: URL, copy: Bool) {
        do {
            if copy {
                load(try model.formatStore.copy(of: url), from: nil)
            } else {
                load(try String(contentsOf: url, encoding: .utf8), from: url)
            }
        } catch {
            saveError = "Could not open \(name(url)): \(error.localizedDescription)"
        }
    }

    private func delete(_ url: URL) {
        do {
            try model.formatStore.delete(url)
            if model.format == .custom(url) { model.format = .qul }
            dismiss()
            onClose(nil)
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func load(_ t: String, from url: URL?) {
        text = t
        editing = url
        saveError = nil
    }

    private func render() {
        do {
            let spec = try FormatSpec(text: text)
            preview = try spec.preview(repeatsInline: model.repeatsInline)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        do {
            if let asked = try model.formatStore.question(saving: text, editing: editing) {
                question = asked
            } else {
                store(replacing: editing)
            }
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func store(replacing old: URL?) {
        do {
            let url = try model.formatStore.save(text, replacing: old)
            dismiss()
            onClose(url)
        } catch {
            saveError = error.localizedDescription
        }
    }
}
