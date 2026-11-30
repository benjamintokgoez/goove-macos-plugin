import AppKit
import LumenCore
import SwiftUI

struct MenuPopoverView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var linked = false

    private var lamps: [LampSnapshot] {
        if let s = model.snapshot?.lamps, !s.isEmpty { return s }
        return model.config.lamps.map { LampSnapshot(id: $0.id, name: $0.name, shown: nil, target: nil, online: false, fading: false) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if lamps.isEmpty {
                emptyState
            } else {
                powerButton
                HStack(alignment: .top, spacing: 8) {
                    ForEach(lamps) { l in LampCard(lamp: l, linked: linked) }
                }
                .overlay(alignment: .center) {
                    if lamps.count == 2 {
                        Button { linked.toggle() } label: {
                            Image(systemName: linked ? "link" : "link.badge.plus")
                                .padding(5).background(Circle().fill(.regularMaterial))
                        }
                        .buttonStyle(.plain).help(linked ? "Sliders move both lamps" : "Link both lamps")
                        .foregroundStyle(linked ? Color.accentColor : .secondary)
                    }
                }
            }
            studioButton
            scenes
            timers
            remember
            signals
            Divider()
            HStack {
                Button("Settings…") {
                    openWindow(id: "settings")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.link).font(.callout)
            if let m = model.message {
                Text(m).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 350)
    }

    // MARK: pieces

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(model.snapshot?.paused == true ? Color.orange : Color.green).frame(width: 8, height: 8)
                    Text(headline).font(.headline).lineLimit(1)
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Toggle("Auto", isOn: Binding(get: { !(model.snapshot?.paused ?? false) },
                                         set: { $0 ? model.resume() : model.pause(minutes: nil) }))
                .toggleStyle(.switch).controlSize(.small)
        }
    }

    private var headline: String {
        guard let s = model.snapshot else { return "Starting…" }
        if s.paused { return "Automation paused" }
        switch s.source {
        case .rule(let id): return model.config.rules.first { $0.id == id }?.name ?? "Rule"
        case .override: return s.overrideNames.first ?? "Manual"
        case .kept: return "Your look"
        case .startup: return "Start-up light"
        case .base: return "Daylight"
        case .paused: return "Automation paused"
        }
    }

    private var subtitle: String {
        guard let s = model.snapshot else { return "" }
        if case .base = s.source {
            return "\(Int(s.daylight.kelvin.rounded())) K · \(Int(s.daylight.brightness.rounded()))% by the daylight curve"
        }
        return s.reason
    }

    /// Offers "off" while any lamp is set to be lit, "on" once all are dark.
    private var powerButton: some View {
        let anyOn = lamps.contains { ($0.base ?? $0.shown ?? $0.target)?.on == true }
        return Button { model.setAllPower(!anyOn) } label: {
            Label(anyOn ? "Turn lamps off" : "Turn lamps on", systemImage: "power").frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .disabled(model.snapshot == nil)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "lamp.floor").font(.largeTitle).foregroundStyle(.secondary)
            Text("No lamps yet").font(.headline)
            Text("Add them over Bluetooth (no Wi-Fi needed) or turn on LAN Control in the Govee Home app and scan.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button("Scan Wi-Fi") { Task { await model.scan() } }
                Button("Bluetooth…") { openWindow(id: "settings"); NSApp.activate(ignoringOtherApps: true) }
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
    }

    private var studioButton: some View {
        Button {
            openWindow(id: "studio")
            NSApp.activate(ignoringOtherApps: true)
        } label: {
            Label("Open Studio: play with colours and scenes", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
    }

    private var remember: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Remember my look")
            Picker("", selection: Binding(get: { model.config.keepMode }, set: { model.setKeepMode($0) })) {
                ForEach(KeepMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented)
            Text(model.config.keepMode.explanation).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var somethingToUndo: Bool {
        guard let s = model.snapshot else { return false }
        return s.paused || !s.overrideNames.isEmpty || model.memory.kept != nil
    }

    private var scenes: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Scenes")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.config.scenes) { s in
                        Button { model.play(s) } label: {
                            Label(s.name, systemImage: s.symbol).font(.caption).lineLimit(1)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var timers: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Timers")
            HStack(spacing: 6) {
                chip("Focus 25 min", "timer") { model.startTimer(scene: "work", minutes: 25, name: "Focus timer") }
                chip("Off 30 min", "moon.zzz") { model.startTimer(scene: "off", minutes: 30, name: "Off timer") }
                chip("Pause 1 h", "pause.circle") { model.pause(minutes: 60) }
            }
            if somethingToUndo {
                Button("Back to automatic") { model.backToAutomatic() }.font(.caption).buttonStyle(.link)
                    .help("Forget manual and remembered looks; automations and the daylight curve decide again")
            }
        }
    }

    private func chip(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.caption).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private var signals: some View {
        let f = model.snapshot?.facts
        return VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Right now")
            HStack(spacing: 10) {
                signal("video.fill", f?.cameraActive == true ? "Camera on" : "Camera off", f?.cameraActive == true)
                signal("mic.fill", f?.microphoneActive == true ? "Mic on" : "Mic off", f?.microphoneActive == true)
                signal("moon.circle.fill", model.focusInfo.state.isActive ? (model.focusInfo.state.name ?? "Focus") : "No Focus", model.focusInfo.state.isActive)
                signal(f?.screenLocked == true ? "lock.fill" : "lock.open.fill", f?.screenLocked == true ? "Locked" : "Unlocked", f?.screenLocked == true)
            }
        }
    }

    private func signal(_ symbol: String, _ text: String, _ on: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).foregroundStyle(on ? Color.accentColor : .secondary)
            Text(text).foregroundStyle(on ? .primary : .secondary)
        }
        .font(.caption2).lineLimit(1)
    }
}

// MARK: - Lamp card

struct LampCard: View {
    @EnvironmentObject var model: AppModel
    var lamp: LampSnapshot
    var linked: Bool

    @State private var draftBrightness: Double?
    @State private var draftKelvin: Double?
    @State private var lastSend = Date.distantPast

    private var shown: LampState? { lamp.shown ?? lamp.target }
    /// What the controls edit. While a look moves this stays put, so the sliders don't wander.
    private var setting: LampState? { lamp.base ?? shown }
    private var kelvin: Double {
        if case .kelvin(let k)? = setting?.color { return Double(k) }
        return 4000
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(lamp.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                Button { model.identify(lamp.id) } label: { Image(systemName: "scope") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Blink this lamp")
                Toggle("", isOn: Binding(get: { setting?.on ?? false }, set: { model.adjust(lamp: linked ? nil : lamp.id, power: $0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            LampGlow(state: shown, online: lamp.online, size: 36).frame(height: 62)
            Text(lamp.online ? (shown?.summary ?? "—") : "Offline").font(.caption).foregroundStyle(.secondary)

            GradientSlider(value: Binding(get: { draftBrightness ?? setting?.brightness ?? 50 },
                                          set: { v in draftBrightness = v; send { model.adjust(lamp: linked ? nil : lamp.id, brightness: v) } }),
                           range: 1...100, colors: [.black, setting?.swatch ?? .white],
                           onEditingChanged: { editing in
                               if !editing {   // the throttle may have skipped the last value: send it once on release
                                   if let v = draftBrightness { model.adjust(lamp: linked ? nil : lamp.id, brightness: v) }
                                   draftBrightness = nil
                               }
                           })
            GradientSlider(value: Binding(get: { draftKelvin ?? kelvin },
                                          set: { v in draftKelvin = v; send { model.adjust(lamp: linked ? nil : lamp.id, color: .kelvin(Int(v.rounded()))) } }),
                           range: 2000...9000, colors: Gradients.kelvin,
                           onEditingChanged: { editing in
                               if !editing {
                                   if let v = draftKelvin { model.adjust(lamp: linked ? nil : lamp.id, color: .kelvin(Int(v.rounded()))) }
                                   draftKelvin = nil
                               }
                           })
            // (RGB colour picking lives in Settings → Scenes: a ColorPicker inside a MenuBarExtra popover
            //  closes the popover when its colour panel opens.)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
        .opacity(lamp.online ? 1 : 0.65)
    }

    /// Sliders fire continuously; the Conductor smooths, but we still cap to ~12 updates/s.
    private func send(_ f: () -> Void) {
        guard Date().timeIntervalSince(lastSend) > 0.08 else { return }
        lastSend = Date(); f()
    }
}
