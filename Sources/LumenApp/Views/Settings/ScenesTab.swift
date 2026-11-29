import AppKit
import LumenCore
import SwiftUI

struct ScenesTab: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: String?
    @State private var target: LampTarget = .all

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(model.config.scenes, selection: $selection) { s in
                    Label(s.name, systemImage: s.symbol).tag(s.id)
                }
                HStack {
                    Button { newScene() } label: { Image(systemName: "plus") }
                    Button { duplicate() } label: { Image(systemName: "plus.square.on.square") }.disabled(selection == nil)
                    Button { delete() } label: { Image(systemName: "minus") }.disabled(selection == nil || isUsed)
                        .help(isUsed ? "Used by an automation or at start-up" : "Delete scene")
                    Spacer()
                }
                .buttonStyle(.borderless).padding(8)
            }
            .frame(width: 200)
            Divider()
            if let id = selection, model.config.scene(id) != nil {
                SceneEditor(sceneID: id, target: $target).id(id)
            } else {
                Text("Select a scene").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if selection == nil { selection = model.config.scenes.first?.id } }
    }

    private var isUsed: Bool {
        model.config.rules.contains { $0.sceneID == selection } || (selection != nil && model.config.startup?.sceneID == selection)
    }

    private func newScene() {
        let name = "New scene"
        let id = model.config.uniqueID(name)
        model.updateConfig { $0.scenes.append(LumenScene(id: id, name: name, entries: [SceneEntry(.all, .white(4000, 70))])) }
        selection = id
    }

    private func duplicate() {
        guard let id = selection, var s = model.config.scene(id) else { return }
        s.name += " copy"
        s.id = model.config.uniqueID(s.name)
        model.updateConfig { $0.scenes.append(s) }
        selection = s.id
    }

    private func delete() {
        guard let id = selection, !isUsed else { return }
        model.updateConfig { $0.scenes.removeAll { $0.id == id } }
        selection = model.config.scenes.first?.id
    }
}

struct SceneEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    let sceneID: String
    @Binding var target: LampTarget

    var body: some View {
        let scene = model.sceneBinding(sceneID)
        Form {
            Section {
                TextField("Name", text: scene.name)
                TextField("Symbol (SF Symbols name)", text: scene.symbol)
                if let motion = scene.wrappedValue.motion {
                    HStack {
                        Label("Moving scene: \(motion.style.title), \(motion.speedLabel)", systemImage: "waveform.path")
                        Spacer()
                        Button("Edit in Studio") {
                            openWindow(id: "studio")
                            NSApp.activate(ignoringOtherApps: true)
                        }
                    }
                    Text("The settings below choose power and brightness; the colours come from the motion.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Look") {
                Picker("Applies to", selection: $target) {
                    Text("Both lamps").tag(LampTarget.all)
                    ForEach(model.config.lamps) { l in Text(l.name).tag(LampTarget.lamp(id: l.id)) }
                }
                .pickerStyle(.segmented)

                if target != .all {
                    Toggle("Different look for this lamp", isOn: Binding(
                        get: { scene.wrappedValue.setting(exactly: target) != nil },
                        set: { on in
                            var s = scene.wrappedValue
                            s.set(on ? (s.setting(exactly: .all) ?? .white(4000, 70)) : nil, for: target)
                            scene.wrappedValue = s
                        }))
                }
                if scene.wrappedValue.setting(exactly: target) != nil {
                    LampSettingEditor(setting: Binding(
                        get: { scene.wrappedValue.setting(exactly: target) ?? .white(4000, 70) },
                        set: { v in var s = scene.wrappedValue; s.set(v, for: target); scene.wrappedValue = s }))
                } else if target != .all {
                    Text("Uses the “Both lamps” look.").foregroundStyle(.secondary)
                }
            }
            Section {
                HStack {
                    Button("Try on lamps") { model.play(scene.wrappedValue, remember: false) }
                    Button("Stop trying") { model.clearOverrides() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Editor for one `LampSetting` (power, brightness, colour).
struct LampSettingEditor: View {
    @Binding var setting: LampSetting

    private enum BMode: String, CaseIterable, Identifiable { case fixed = "Fixed", daylight = "Follow daylight", keep = "Keep"; var id: String { rawValue } }
    private enum CMode: String, CaseIterable, Identifiable { case white = "White", rgb = "Colour", daylight = "Follow daylight", keep = "Keep"; var id: String { rawValue } }

    var body: some View {
        Picker("Power", selection: $setting.power) {
            Text("On").tag(PowerSetting.on); Text("Off").tag(PowerSetting.off); Text("Keep").tag(PowerSetting.keep)
        }.pickerStyle(.segmented)

        if setting.power != .off {
            Picker("Brightness", selection: bMode) { ForEach(BMode.allCases) { Text($0.rawValue).tag($0) } }
            switch bMode.wrappedValue {
            case .fixed:
                HStack { GradientSlider(value: fixedBrightness, range: 1...100, colors: [.black, .white]); Text("\(Int(fixedBrightness.wrappedValue))%").monospacedDigit().frame(width: 44) }
            case .daylight:
                HStack { GradientSlider(value: daylightScale, range: 0.2...1.5, colors: [.black, .white]); Text("×\(String(format: "%.2f", daylightScale.wrappedValue))").monospacedDigit().frame(width: 52) }
            case .keep: EmptyView()
            }

            Picker("Colour", selection: cMode) { ForEach(CMode.allCases) { Text($0.rawValue).tag($0) } }
            switch cMode.wrappedValue {
            case .white:
                HStack { GradientSlider(value: kelvin, range: 2000...9000, colors: Gradients.kelvin); Text("\(Int(kelvin.wrappedValue)) K").monospacedDigit().frame(width: 60) }
            case .rgb:
                ColorPicker("Colour", selection: rgb, supportsOpacity: false)
            case .daylight:
                HStack { GradientSlider(value: shift, range: -1500...1500, colors: Gradients.kelvin); Text("\(Int(shift.wrappedValue)) K").monospacedDigit().frame(width: 60) }
            case .keep: EmptyView()
            }
        }
    }

    // MARK: bindings between the enums and the controls

    private var bMode: Binding<BMode> {
        Binding(get: {
            switch setting.brightness { case .fixed: return .fixed; case .daylight: return .daylight; case .keep: return .keep }
        }, set: { m in
            switch m { case .fixed: setting.brightness = .fixed(value: 80); case .daylight: setting.brightness = .daylight(scale: 1); case .keep: setting.brightness = .keep }
        })
    }
    private var fixedBrightness: Binding<Double> {
        Binding(get: { if case .fixed(let v) = setting.brightness { return v }; return 80 }, set: { setting.brightness = .fixed(value: $0.rounded()) })
    }
    private var daylightScale: Binding<Double> {
        Binding(get: { if case .daylight(let s) = setting.brightness { return s }; return 1 }, set: { setting.brightness = .daylight(scale: ($0 * 20).rounded() / 20) })
    }
    private var cMode: Binding<CMode> {
        Binding(get: {
            switch setting.color {
            case .fixed(let c): if case .rgb = c { return .rgb }; return .white
            case .daylight: return .daylight
            case .keep: return .keep
            }
        }, set: { m in
            switch m {
            case .white: setting.color = .fixed(color: .kelvin(5000))
            case .rgb: setting.color = .fixed(color: .rgb(RGB(r8: 255, g8: 140, b8: 40)))
            case .daylight: setting.color = .daylight(shift: 0)
            case .keep: setting.color = .keep
            }
        })
    }
    private var kelvin: Binding<Double> {
        Binding(get: { if case .fixed(let c) = setting.color, case .kelvin(let k) = c { return Double(k) }; return 5000 },
                set: { setting.color = .fixed(color: .kelvin(Int(($0 / 50).rounded()) * 50)) })
    }
    private var rgb: Binding<Color> {
        Binding(get: { if case .fixed(let c) = setting.color, case .rgb(let v) = c { return Color(v) }; return .orange },
                set: { setting.color = .fixed(color: .rgb(RGB($0))) })
    }
    private var shift: Binding<Double> {
        Binding(get: { if case .daylight(let s) = setting.color { return Double(s) }; return 0 },
                set: { setting.color = .daylight(shift: Int(($0 / 50).rounded()) * 50) })
    }
}
