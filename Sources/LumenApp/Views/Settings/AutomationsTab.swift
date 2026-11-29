import LumenCore
import SwiftUI

private struct RuleRef: Identifiable { let id: String }

struct AutomationsTab: View {
    @EnvironmentObject var model: AppModel
    @State private var editing: RuleRef?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The rule with the highest priority that currently applies wins. Drag to reorder — top = highest. With no rule active, lamps follow the Daylight curve.")
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal)
            List {
                ForEach(model.config.rules) { rule in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(get: { rule.enabled },
                                                 set: { on in model.updateConfig { c in if let i = c.rules.firstIndex(where: { $0.id == rule.id }) { c.rules[i].enabled = on } } }))
                            .labelsHidden()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.name).font(.headline)
                            Text("When \(rule.when.summary) → \(model.config.scene(rule.sceneID)?.name ?? "⚠︎ missing scene")")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        if model.snapshot?.activeRuleIDs.contains(rule.id) == true {
                            Label("active", systemImage: "circle.fill").font(.caption).foregroundStyle(.green)
                        }
                        Button("Edit") { editing = RuleRef(id: rule.id) }
                    }
                    .opacity(rule.enabled ? 1 : 0.5)
                }
                .onMove { from, to in
                    model.updateConfig { c in c.rules.move(fromOffsets: from, toOffset: to); c.rules = c.rules.reprioritized() }
                }
            }
            HStack {
                Button { addRule() } label: { Label("New automation", systemImage: "plus") }
                Menu("Templates") {
                    Button("When Focus “…” is on → scene") { addFocusRule() }
                    Button("When a specific app is in front → scene") { addAppRule() }
                }
                Spacer()
                Text("Priority \(model.config.rules.map(\.priority).max() ?? 0) … \(model.config.rules.map(\.priority).min() ?? 0)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal).padding(.bottom, 8)
        }
        .padding(.top, 8)
        .sheet(item: $editing) { ref in
            RuleEditor(ruleID: ref.id, onClose: { editing = nil }).environmentObject(model)
        }
    }

    private func addRule() {
        let id = model.config.uniqueID("automation")
        let top = (model.config.rules.map(\.priority).max() ?? 0) + 10
        model.updateConfig { $0.rules.insert(Rule(id: id, name: "New automation", priority: top, when: .camera(active: true), sceneID: $0.scenes.first?.id ?? "off"), at: 0) }
        editing = RuleRef(id: id)
    }

    private func addFocusRule() {
        let id = model.config.uniqueID("focus")
        let name = model.focusInfo.knownModes.first ?? "Work"
        let top = (model.config.rules.map(\.priority).max() ?? 0) + 10
        model.updateConfig { $0.rules.insert(Rule(id: id, name: "Focus: \(name)", priority: top, when: .focus(match: .named(names: [name])), sceneID: "work"), at: 0) }
        editing = RuleRef(id: id)
    }

    private func addAppRule() {
        let id = model.config.uniqueID("app")
        let top = (model.config.rules.map(\.priority).max() ?? 0) + 10
        model.updateConfig { $0.rules.insert(Rule(id: id, name: "App in front", priority: top, when: .frontmostApp(bundleIDs: ["us.zoom.xos"]), sceneID: "call"), at: 0) }
        editing = RuleRef(id: id)
    }
}

// MARK: - Rule editor

struct RuleEditor: View {
    @EnvironmentObject var model: AppModel
    let ruleID: String
    var onClose: () -> Void

    var body: some View {
        let rule = model.ruleBinding(ruleID)
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: rule.name)
                    Picker("Then apply scene", selection: rule.sceneID) {
                        ForEach(model.config.scenes) { Text($0.name).tag($0.id) }
                    }
                    Toggle("Enabled", isOn: rule.enabled)
                }
                Section("When") {
                    if let draft = ConditionDraft(rule.wrappedValue.when) {
                        ConditionForm(draft: Binding(get: { draft }, set: { rule.wrappedValue.when = $0.build() }),
                                      focusModes: model.focusInfo.knownModes)
                    } else {
                        Text("This condition uses nested rules the form can’t show:\n\(rule.wrappedValue.when.summary)\nEdit config.json (Settings → General → Reveal) to change it.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Section("Fade") {
                    HStack {
                        Text("Fade in"); Slider(value: rule.transition.seconds, in: 0...300) ; Text(secs(rule.wrappedValue.transition.seconds)).monospacedDigit().frame(width: 60)
                    }
                    Toggle("Custom fade out", isOn: Binding(get: { rule.wrappedValue.releaseTransition != nil },
                                                           set: { rule.wrappedValue.releaseTransition = $0 ? Fade(seconds: 4) : nil }))
                    if let rel = rule.wrappedValue.releaseTransition {
                        HStack {
                            Text("Fade out")
                            Slider(value: Binding(get: { rel.seconds }, set: { rule.wrappedValue.releaseTransition = Fade(seconds: $0, easing: rel.easing) }), in: 0...300)
                            Text(secs(rel.seconds)).monospacedDigit().frame(width: 60)
                        }
                    }
                }
                Section("Options") {
                    Toggle("Only once per day", isOn: rule.oncePerDay)
                    HStack {
                        Text("Stay active after it ends"); Slider(value: rule.lingerSeconds, in: 0...120); Text(secs(rule.wrappedValue.lingerSeconds)).monospacedDigit().frame(width: 60)
                    }
                    Toggle("Stop after a maximum time", isOn: Binding(get: { rule.wrappedValue.maxDurationSeconds != nil },
                                                                     set: { rule.wrappedValue.maxDurationSeconds = $0 ? 45 * 60 : nil }))
                    if let m = rule.wrappedValue.maxDurationSeconds {
                        HStack {
                            Text("Maximum"); Slider(value: Binding(get: { m / 60 }, set: { rule.wrappedValue.maxDurationSeconds = $0 * 60 }), in: 1...240)
                            Text("\(Int(m / 60)) min").monospacedDigit().frame(width: 60)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Button(role: .destructive) {
                    model.updateConfig { $0.rules.removeAll { $0.id == ruleID } }; onClose()
                } label: { Text("Delete") }
                Spacer()
                Button("Done") { onClose() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 620, height: 680)
    }

    private func secs(_ s: Double) -> String { s >= 60 ? String(format: "%.1f min", s / 60) : String(format: "%.0f s", s) }
}

struct ConditionForm: View {
    @Binding var draft: ConditionDraft
    var focusModes: [String]

    var body: some View {
        if draft.rowCount >= 2 {   // with 0–1 rows "all" and "any" are the same, and the choice could not be stored
            Picker("Match", selection: $draft.matchAny) {
                Text("all of these").tag(false); Text("any of these").tag(true)
            }.pickerStyle(.segmented)
        }

        row("Camera", draft.camera != nil, { draft.camera = $0 ? true : nil }) {
            Picker("", selection: Binding(get: { draft.camera ?? true }, set: { draft.camera = $0 })) {
                Text("is in use").tag(true); Text("is not in use").tag(false)
            }.labelsHidden()
        }
        row("Microphone", draft.microphone != nil, { draft.microphone = $0 ? true : nil }) {
            Picker("", selection: Binding(get: { draft.microphone ?? true }, set: { draft.microphone = $0 })) {
                Text("is in use").tag(true); Text("is not in use").tag(false)
            }.labelsHidden()
        }
        row("Focus", draft.focus != nil, { draft.focus = $0 ? ConditionDraft.FocusDraft.any : nil }, stacked: true) { focusControl }
        row("Time of day", draft.window != nil, { draft.window = $0 ? ConditionDraft.Window() : nil }, stacked: true) { windowControl }
        row("Screen", draft.screenLocked != nil, { draft.screenLocked = $0 ? true : nil }) {
            Picker("", selection: Binding(get: { draft.screenLocked ?? true }, set: { draft.screenLocked = $0 })) {
                Text("is locked").tag(true); Text("is unlocked").tag(false)
            }.labelsHidden()
        }
        row("Mac", draft.systemAsleep != nil, { draft.systemAsleep = $0 ? true : nil }) {
            Picker("", selection: Binding(get: { draft.systemAsleep ?? true }, set: { draft.systemAsleep = $0 })) {
                Text("is asleep").tag(true); Text("is awake").tag(false)
            }.labelsHidden()
        }
        row("Idle", draft.idleMinutes != nil, { draft.idleMinutes = $0 ? 10 : nil }) {
            Stepper("for at least \(Int(draft.idleMinutes ?? 10)) min", value: Binding(get: { draft.idleMinutes ?? 10 }, set: { draft.idleMinutes = $0 }), in: 1...240)
        }
        row("First activity of the day", draft.sinceFirstActivityMinutes != nil, { draft.sinceFirstActivityMinutes = $0 ? 45 : nil }) {
            Stepper("within \(Int(draft.sinceFirstActivityMinutes ?? 45)) min", value: Binding(get: { draft.sinceFirstActivityMinutes ?? 45 }, set: { draft.sinceFirstActivityMinutes = $0 }), in: 5...240, step: 5)
        }
        row("App in front", draft.frontmostApps != nil, { draft.frontmostApps = $0 ? ["us.zoom.xos"] : nil }) {
            TextField("bundle ids, comma separated", text: Binding(get: { (draft.frontmostApps ?? []).joined(separator: ", ") },
                                                                   set: { draft.frontmostApps = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }))
        }
    }

    /// `stacked` rows put wide controls (time window, Focus names) under the toggle instead of beside it.
    @ViewBuilder
    private func row<C: View>(_ title: String, _ on: Bool, _ set: @escaping (Bool) -> Void, stacked: Bool = false,
                              @ViewBuilder _ content: () -> C) -> some View {
        if stacked {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(title, isOn: Binding(get: { on }, set: set))
                if on { content().padding(.leading, 22) }
            }
        } else {
            HStack(alignment: .firstTextBaseline) {
                Toggle(title, isOn: Binding(get: { on }, set: set)).frame(width: 190, alignment: .leading)
                if on { content() }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Focus

    private var focusControl: some View {
        HStack {
            Picker("", selection: Binding(get: { focusKind }, set: setFocusKind)) {
                Text("any is on").tag(0); Text("none is on").tag(1); Text("is named…").tag(2)
            }.labelsHidden().frame(width: 120)
            if case .named(let names)? = draft.focus {
                TextField("e.g. Work, Sleep", text: Binding(get: { names.joined(separator: ", ") },
                                                            set: { draft.focus = .named($0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }) }))
                if !focusModes.isEmpty {
                    Menu("Detected") { ForEach(focusModes, id: \.self) { m in Button(m) { draft.focus = .named([m]) } } }.fixedSize()
                }
            }
        }
    }
    private var focusKind: Int {
        switch draft.focus { case .any?: return 0; case ConditionDraft.FocusDraft.none?: return 1; default: return 2 }
    }
    private func setFocusKind(_ k: Int) {
        switch k { case 0: draft.focus = .any; case 1: draft.focus = ConditionDraft.FocusDraft.none; default: draft.focus = .named(["Work"]) }
    }

    // MARK: Time window

    private var windowControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text("from"); AnchorEditor(anchor: Binding(get: { draft.window?.from ?? .at(9) }, set: { draft.window?.from = $0 }))
                     Text("to"); AnchorEditor(anchor: Binding(get: { draft.window?.to ?? .at(17) }, set: { draft.window?.to = $0 })) }
            HStack(spacing: 4) {
                ForEach(1...7, id: \.self) { d in
                    let on = draft.window?.weekdays?.contains(d) ?? true
                    Button(["", "M", "T", "W", "T", "F", "S", "S"][d]) {
                        var days = Set(draft.window?.weekdays ?? Array(1...7))
                        if on { days.remove(d) } else { days.insert(d) }
                        draft.window?.weekdays = days.count == 7 || days.isEmpty ? nil : days.sorted()
                    }
                    .buttonStyle(.bordered).tint(on ? .accentColor : .gray).controlSize(.small)
                }
            }
        }
    }
}

/// Clock time or sunrise/sunset ± minutes.
struct AnchorEditor: View {
    @Binding var anchor: TimeAnchor

    private var kind: Int { switch anchor { case .clock: return 0; case .sunrise: return 1; case .sunset: return 2 } }

    var body: some View {
        HStack(spacing: 4) {
            Picker("", selection: Binding(get: { kind }, set: setKind)) {
                Text("clock").tag(0); Text("sunrise").tag(1); Text("sunset").tag(2)
            }.labelsHidden().frame(width: 84)
            switch anchor {
            case .clock(let m):
                Picker("", selection: Binding(get: { m / 60 }, set: { anchor = .clock(minutes: $0 * 60 + m % 60) })) {
                    ForEach(0..<48, id: \.self) { Text(String(format: "%02d", $0 % 24) + ($0 >= 24 ? " +1d" : "")).tag($0) }
                }.labelsHidden().frame(width: 84)
                Text(":")
                Picker("", selection: Binding(get: { (m % 60) / 5 * 5 }, set: { anchor = .clock(minutes: (m / 60) * 60 + $0) })) {
                    ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                }.labelsHidden().frame(width: 58)
            case .sunrise(let o):
                Stepper("\(o >= 0 ? "+" : "−")\(abs(o)) min", value: Binding(get: { o }, set: { anchor = .sunrise(offset: $0) }), in: -240...240, step: 5)
            case .sunset(let o):
                Stepper("\(o >= 0 ? "+" : "−")\(abs(o)) min", value: Binding(get: { o }, set: { anchor = .sunset(offset: $0) }), in: -240...240, step: 5)
            }
        }
    }

    private func setKind(_ k: Int) {
        switch k { case 0: anchor = .at(12); case 1: anchor = .sunrise(offset: 0); default: anchor = .sunset(offset: 0) }
    }
}
