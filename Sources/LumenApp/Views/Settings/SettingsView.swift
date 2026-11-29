import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            LampsTab().tabItem { Label("Lamps", systemImage: "lightbulb.2") }
            ScenesTab().tabItem { Label("Scenes", systemImage: "sparkles") }
            AutomationsTab().tabItem { Label("Automations", systemImage: "bolt.horizontal") }
            DaylightTab().tabItem { Label("Daylight", systemImage: "sun.max") }
            GeneralTab().tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 760, height: 560)
        .padding(.top, 4)
    }
}
