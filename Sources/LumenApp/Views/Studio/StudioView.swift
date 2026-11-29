import LumenCore
import SwiftUI

/// Owns the Studio's state for as long as the window is open.
struct StudioRoot: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var studio = StudioModel()

    var body: some View {
        StudioView(studio: studio)
    }
}

/// Three columns: pick a starting point, see it in the room, tune it.
struct StudioView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var studio: StudioModel
    @State private var saving = false

    var body: some View {
        HStack(spacing: 0) {
            LibraryColumn(studio: studio).frame(width: 226)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    header
                    banner
                    StageView(studio: studio).frame(height: 270)
                        .layoutPriority(1)
                    brightness
                    rememberBar
                    PriorityStack()
                }
                .padding(14)
            }
            .frame(minWidth: 450, maxWidth: .infinity)
            Divider()
            InspectorColumn(studio: studio).frame(width: 292)
        }
        .frame(minWidth: 1000, minHeight: 640)
        .onAppear { studio.attach(model) }
        .onReceive(model.$snapshot) { snapshot in if let snapshot { studio.follow(snapshot) } }
        .sheet(isPresented: $saving) {
            SaveLookSheet(studio: studio, isPresented: $saving).environmentObject(model)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(studio.title).font(.title2.weight(.semibold)).lineLimit(1)
                    if model.isDemo {
                        Text("DEMO").font(.system(size: 9, weight: .bold)).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.3)))
                            .help("Pretend lamps and a temporary config: nothing real changes")
                    }
                }
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { saving = true } label: { Label("Save as scene…", systemImage: "plus.circle") }
                .disabled(model.config.lamps.isEmpty)
                .help("Keep this look in your scenes, and optionally use it for an automation")
            Toggle("Live on lamps", isOn: Binding(get: { studio.live }, set: { studio.setLive($0) }))
                .toggleStyle(.switch)
                .help("Off: your changes stay on screen. Automations still drive the lamps.")
        }
    }

    private var status: String {
        if !studio.live { return "Preview: only on this screen" }
        guard let s = model.snapshot else { return "Starting…" }
        switch s.source {
        case .base: return "Following the daylight curve"
        case .override:
            // a timer keeps its own wording ("… until 15:00"); a plain choice gets a sentence
            if s.reason.contains(", until ") { return s.reason }
            if isAlreadyKept { return "Your choice, remembered" }
            return model.config.keepMode == .off ? "Your choice, until an automation takes over" : "Your choice, for now"
        default: return s.reason
        }
    }

    // MARK: Banner: say so whenever an edit would not do the obvious thing

    @ViewBuilder private var banner: some View {
        if model.config.lamps.isEmpty {
            note("lightbulb.slash", "No lamps set up yet, so this is a preview. Add lamps in Settings → Lamps.", .orange)
        } else if !studio.live {
            note("eye", "Preview: what you change here isn't sent to your lamps.", .blue) {
                Button("Discard") { studio.discardPreview() }
                Button("Send to lamps") { studio.setLive(true) }
            }
        } else if model.snapshot?.paused == true {
            note("pause.circle", "Automations are paused. What you choose here still applies.", .orange) {
                Button("Resume") { model.unpause() }
            }
        } else if let rule = takeover {
            note(rule.when.symbol, takeoverText(rule), .orange) {
                if hasManualChange, model.config.keepMode != .off, !isAlreadyKept {
                    Button("Keep this as my look") { model.keepCurrentLook() }
                }
            }
        }
    }

    private var takeover: Rule? {
        guard let id = model.snapshot?.takeoverRuleID else { return nil }
        return model.config.rules.first { $0.id == id }
    }
    private var hasManualChange: Bool {
        if case .override = model.snapshot?.source { return true }
        return false
    }
    private var isAlreadyKept: Bool { model.memory.kept != nil && model.memory.kept?.scene == model.snapshot?.scene }

    private func takeoverText(_ rule: Rule) -> String {
        if hasManualChange {
            if isAlreadyKept { return "“\(rule.name)” is active. This is now your remembered look too." }
            let untouched = model.memory.kept == nil ? "" : " Your remembered look is untouched."
            return "“\(rule.name)” is active, so this change is only for now.\(untouched)"
        }
        // another automation may outrank it; only claim "in charge" when it is
        guard model.snapshot?.source == .rule(id: rule.id) else {
            return "“\(rule.name)” is active. Anything you change now is only for now."
        }
        if let kept = model.memory.kept {
            return "“\(rule.name)” is in charge. “\(kept.name == "Manual" ? "Your adjustment" : kept.name)” comes back when it ends."
        }
        return "“\(rule.name)” is in charge. Anything you change now lasts only until it ends."
    }

    private func note(_ symbol: String, _ text: String, _ tint: Color) -> some View {
        note(symbol, text, tint) { EmptyView() }
    }

    private func note<Actions: View>(_ symbol: String, _ text: String, _ tint: Color,
                                     @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            actions().controlSize(.small)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9).fill(tint.opacity(0.13)))
    }

    // MARK: Brightness (always at hand)

    private var brightness: some View {
        let selected = studio.selected
        let on = studio.target == .all ? studio.look.isOn : selected.on
        return HStack(spacing: 10) {
            Button { studio.setPower(!on) } label: {
                Image(systemName: "power").font(.system(size: 14, weight: .bold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(on ? Color.accentColor : Color.primary.opacity(0.1)))
                    .foregroundStyle(on ? Color.white : .secondary)
            }
            .buttonStyle(.plain)
            .help(on ? "Switch off" : "Switch on")
            Image(systemName: "sun.min").foregroundStyle(.secondary)
            GradientSlider(value: Binding(get: { selected.brightness }, set: { studio.setBrightness($0) }),
                           range: 1...100, colors: [.black, Color(selected.color.approxRGB)])
            Image(systemName: "sun.max").foregroundStyle(.secondary)
            Text(on ? "\(Int(selected.brightness.rounded()))%" : "Off")
                .monospacedDigit().frame(width: 42, alignment: .trailing)
            Text(targetName).font(.caption).foregroundStyle(.secondary).frame(width: 40, alignment: .leading).lineLimit(1)
        }
    }

    private var targetName: String {
        if case .lamp(let id) = studio.target { return studio.lamps.first { $0.id == id }?.name ?? "" }
        return studio.lamps.count == 2 ? "Both" : "All"
    }

    // MARK: Remember

    private var rememberBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Label("Remember my look", systemImage: "pin").font(.callout.weight(.semibold)).fixedSize()
                Picker("", selection: Binding(get: { model.config.keepMode }, set: { model.setKeepMode($0) })) {
                    ForEach(KeepMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 180)
                Spacer(minLength: 4)
                Button("Back to automatic") {
                    model.backToAutomatic()
                    if !studio.live { studio.discardPreview() }
                }
                .fixedSize()
                .help("Forget manual and remembered looks. Automations and the daylight curve decide again.")
            }
            Text(model.config.keepMode.explanation).font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }
}

// MARK: - Save

struct SaveLookSheet: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var studio: StudioModel
    @Binding var isPresented: Bool
    @State private var name = ""
    @State private var symbol = "sparkles"
    @State private var ruleID: String?

    private static let symbols = ["sparkles", "lightbulb.fill", "sofa.fill", "book.fill", "brain.head.profile",
                                  "video.fill", "gamecontroller.fill", "film", "music.note", "moon.fill",
                                  "sun.max.fill", "flame.fill"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save as scene").font(.title3.weight(.semibold))
            TextField("Name, e.g. Movie night", text: $name).textFieldStyle(.roundedBorder)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 6), spacing: 6) {
                ForEach(Self.symbols, id: \.self) { s in
                    Button { symbol = s } label: {
                        Image(systemName: s).frame(width: 32, height: 28)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(symbol == s ? 0.18 : 0.05)))
                    }
                    .buttonStyle(.plain)
                }
            }
            Picker("Also use it for", selection: $ruleID) {
                Text("Nothing yet").tag(String?.none)
                ForEach(model.config.rules) { Text($0.name).tag(String?.some($0.id)) }
            }
            if let rule = model.config.rules.first(where: { $0.id == ruleID }) {
                Text("From now on this scene shows when \(rule.when.summary).\(rule.enabled ? "" : " The automation will be switched on.")")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { isPresented = false }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 360)
        .onAppear {
            name = studio.item.map { "My \($0.name.lowercased())" } ?? ""
            symbol = studio.item?.symbol ?? "sparkles"
        }
    }

    private func save() {
        let scene = model.saveScene(studio.look, name: name.trimmingCharacters(in: .whitespaces), symbol: symbol,
                                    useFor: ruleID)
        studio.nowSavedAs(scene)
        isPresented = false
    }
}
