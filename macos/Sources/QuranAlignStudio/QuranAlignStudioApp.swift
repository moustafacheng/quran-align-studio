import AppKit
import StudioCore
import SwiftUI

@main
struct QuranAlignStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = StudioModel()

    init() {
        QuranFont.register()
        PlayableAudio.clear()
    }

    var body: some Scene {
        Window("Quran Align Studio", id: "main") {
            ContentView()
                .environment(model)
                .onAppear { appDelegate.model = model }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 860, height: 600)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        // One window per previewed file; opening the same file again brings its window forward.
        WindowGroup("Preview", id: "preview", for: PreviewRequest.self) { $request in
            if let request {
                PreviewView(request: request)
                    .environment(model)
            }
        }
        .handlesExternalEvents(matching: [])     // files opened with the app go to its queue
        .defaultSize(width: 920, height: 680)
        .windowToolbarStyle(.unifiedCompact)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: StudioModel? {
        didSet {
            guard let model, !opened.isEmpty else { return }
            model.accept(opened)
            opened = []
        }
    }
    /// Files opened with the app before its window was there.
    private var opened: [URL] = []

    /// "Open With" in Finder, and files dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if let model { model.accept(files) } else { opened += files }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as a normal app with a Dock icon and menu bar, also when started with
        // `swift run` (a bare executable is not a bundle).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting during a run asks first, then lets the engine save the files already done
    /// instead of leaving it running on its own.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.isBusy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Stop converting and quit?"
        alert.informativeText = "Files already converted are saved. Drop the others again next time to go on from there."
        alert.addButton(withTitle: "Stop and Quit")
        alert.addButton(withTitle: "Keep Converting")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task { @MainActor in
            await model.stopAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
