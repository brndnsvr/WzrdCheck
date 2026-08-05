import SwiftUI

@main
struct WzrdCheckApp: App {
    @State private var model = AppModel()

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
