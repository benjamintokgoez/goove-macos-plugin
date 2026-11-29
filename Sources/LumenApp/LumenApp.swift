import SwiftUI

@main
struct LumenApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuPopoverView()
                .environmentObject(model)
        } label: {
            Image(nsImage: model.menuBarIcon)
        }
        .menuBarExtraStyle(.window)

        Window("Lumen Studio", id: "studio") {
            StudioRoot()
                .environmentObject(model)
        }
        .defaultSize(width: 1080, height: 800)
        .windowResizability(.contentMinSize)

        // A regular Window scene (opened with openWindow) is more reliable than the Settings scene for an
        // accessory (no Dock icon) app: the Settings window tends to open behind other apps or not at all.
        Window("Lumen Settings", id: "settings") {
            SettingsView()
                .environmentObject(model)
        }
        .windowResizability(.contentSize)
    }
}
