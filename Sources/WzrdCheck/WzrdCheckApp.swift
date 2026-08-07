import AppKit
import SwiftUI

@main
struct WzrdCheckApp: App {
    @State private var model = AppModel()

    init() {
        // A bare `swift run` binary has no Info.plist, so Launch Services
        // gives it the .prohibited activation policy: its windows appear but
        // the app can never become active, and keystrokes keep routing to
        // the terminal. Register it like the bundled app (LSUIElement) so
        // Settings is typeable in dev runs.
        if Bundle.main.bundleURL.pathExtension != "app" {
            NSApplication.shared.setActivationPolicy(.accessory)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environment(model)
        } label: {
            // Worst state across all hosts: wand = all up,
            // triangle = degraded (missed replies), octagon = any host down.
            Image(systemName: model.statusSymbol)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
