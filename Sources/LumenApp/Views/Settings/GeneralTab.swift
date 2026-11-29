import LumenCore
import SwiftUI

struct GeneralTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            startupSection

            Section("Behaviour") {
                Stepper("Day starts at \(model.config.dayStartHour):00 (for “once per day” rules)",
                        value: model.binding(\.dayStartHour), in: 0...12)
                Stepper("You count as away after \(Int(model.config.presenceIdleSeconds / 60)) min idle",
                        value: Binding(get: { model.config.presenceIdleSeconds / 60 }, set: { v in model.updateConfig { $0.presenceIdleSeconds = v * 60 } }), in: 1...120)
                HStack {
                    Text("Default fade when a rule ends")
                    Slider(value: Binding(get: { model.config.defaultReleaseTransition.seconds },
                                          set: { v in model.updateConfig { $0.defaultReleaseTransition = Fade(seconds: v) } }), in: 0...30)
                    Text(String(format: "%.0f s", model.config.defaultReleaseTransition.seconds)).monospacedDigit().frame(width: 40)
                }
            }

            Section("Focus modes") {
                HStack {
                    Image(systemName: focusIcon).foregroundStyle(focusColor)
                    VStack(alignment: .leading) {
                        Text(model.focusInfo.detail.isEmpty ? "Not read yet" : model.focusInfo.detail).font(.callout)
                        Text("source: \(model.focusInfo.source.rawValue)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.focusInfo.accessDenied {
                        Button("Grant Full Disk Access…") { model.openFullDiskAccessSettings() }
                    }
                }
                if !model.focusInfo.knownModes.isEmpty {
                    Text("Detected Focus modes: " + model.focusInfo.knownModes.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
                Text("macOS does not expose the *name* of the active Focus through a public API. Lumen reads it from the system’s Focus database, which requires Full Disk Access (System Settings → Privacy & Security). Apple’s fallback only says whether *a* Focus is on, and it doesn’t work in locally signed builds.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Diagnostics") {
                if let s = model.snapshot {
                    LabeledContent("Decision", value: s.reason)
                    LabeledContent("Active rules", value: s.activeRuleIDs.isEmpty ? "none" : s.activeRuleIDs.joined(separator: ", "))
                    LabeledContent("Camera / Mic", value: "\(s.facts.cameraActive ? "in use" : "idle") / \(s.facts.microphoneActive ? "in use" : "idle")")
                    LabeledContent("Screen / Idle", value: "\(s.facts.screenLocked ? "locked" : "unlocked") / \(Int(s.facts.idleSeconds)) s")
                    LabeledContent("Front app", value: s.facts.frontmostBundleID ?? "–")
                    ForEach(s.lamps) { l in
                        let status = l.online ? "online" : "OFFLINE"
                        let look = l.shown?.summary ?? "unknown"
                        let fade = l.fading ? " · fading" : ""
                        LabeledContent(l.name, value: "\(status) · \(look)\(fade)")
                    }
                }
                let issues = model.config.validate()
                ForEach(issues, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                HStack {
                    Button("Reveal config.json") { model.revealConfig() }
                    Button("Restore starter automations") { model.updateConfig { $0.restoreStarter() } }
                        .help("Starter scenes, automations and daylight curve. Scenes you added are kept.")
                }
                Text("config.json is plain JSON; edit it in any editor and Lumen reloads it automatically.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var startupSection: some View {
        let startup = model.config.startupSettings
        return Section("When your Mac starts") {
            Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            Toggle("Turn the lamps on when Lumen starts", isOn: model.binding(\.startupSettings.turnOn))
            if startup.turnOn {
                if !model.launchAtLogin {
                    Label("Launch at login is off, so the lamps only come on once you open Lumen yourself.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Picker("Look", selection: model.binding(\.startupSettings.sceneID)) {
                    Text("Daylight (fits the time of day)").tag(String?.none)
                    ForEach(model.config.scenes) { Text($0.name).tag(String?.some($0.id)) }
                }
                Picker("Keep it for", selection: model.binding(\.startupSettings.minutes)) {
                    ForEach(durationChoices(including: startup.minutes), id: \.self) { Text(durationLabel($0)).tag($0) }
                }
                if startup.sceneID == nil {
                    HStack {
                        Text("At least this bright, even at night")
                        Slider(value: model.binding(\.startupSettings.minimumBrightness), in: 1...100)
                        Text("\(Int(startup.minimumBrightness.rounded())) %").monospacedDigit().frame(width: 48)
                    }
                }
                Text("Active automations, such as a call or the wake-up boost, still take priority. The start-up look ends early if your Mac sleeps or you choose anything yourself (a scene, a slider, pause). Waking from sleep doesn’t bring it back. If Lumen is remembering a look of yours (“Remember my look”), that comes back instead.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The offered durations, plus whatever a hand-edited config.json says (0 = no time limit).
    private func durationChoices(including current: Double) -> [Double] {
        let offered: [Double] = [15, 30, 60, 120, 240]
        return Set(offered + [current]).subtracting([0]).sorted() + [0]
    }
    private func durationLabel(_ minutes: Double) -> String {
        if minutes == 0 { return "Until sleep or quit" }
        if minutes >= 60, minutes.truncatingRemainder(dividingBy: 60) == 0 {
            return minutes == 60 ? "1 hour" : "\(Int(minutes / 60)) hours"
        }
        return "\(Int(minutes)) minutes"
    }

    private var focusIcon: String {
        model.focusInfo.accessDenied ? "lock.trianglebadge.exclamationmark" : (model.focusInfo.state.isActive ? "moon.circle.fill" : "moon.circle")
    }
    private var focusColor: Color { model.focusInfo.accessDenied ? .orange : (model.focusInfo.state.isActive ? .accentColor : .secondary) }
}
