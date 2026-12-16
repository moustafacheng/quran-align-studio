import AppKit
import SwiftUI

@main
struct QuranAlignStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = StudioModel()

    var body: some Scene {
        Window("Quran Align Studio", id: "main") {
            ContentView()
                .environment(model)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 860, height: 600)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as a normal app with a Dock icon and menu bar, also when started with
        // `swift run` (a bare executable is not a bundle).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
