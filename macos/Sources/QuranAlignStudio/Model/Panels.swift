import AppKit
import StudioCore

/// The model's file panels. Everything else about it is in StudioCore, where it is tested.
extension StudioModel {
    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Choose where the timestamp files are saved."
        if let outputFolder { panel.directoryURL = outputFolder }
        if panel.runModal() == .OK, let url = panel.url {
            outputFolder = url
            startIfReady()
        }
    }

    /// Adds files however they arrive: dropped, chosen, or opened from Finder or the Dock.
    func accept(_ urls: [URL]) {
        Task {
            await add(urls)
            if outputFolder == nil && !items.isEmpty { chooseOutputFolder() }
        }
    }
}
