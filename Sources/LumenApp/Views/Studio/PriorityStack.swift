import LumenCore
import SwiftUI

/// "What decides your light", top wins. The row in charge right now is highlighted, and you can choose here which
/// scene each automation uses, so what overrides your look is never a mystery.
struct PriorityStack: View {
    @EnvironmentObject var model: AppModel

    private var rules: [Rule] {
        model.config.rules.enumerated()
            .sorted { $0.element.priority != $1.element.priority ? $0.element.priority > $1.element.priority : $0.offset < $1.offset }
            .map(\.element)
    }

    private var source: DecisionSource? { model.snapshot?.source }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionLabel("What decides your light")
                Spacer()
                Text("the highest active row wins").font(.caption2).foregroundStyle(.secondary)
            }
            row(symbol: "hand.point.up.left.fill", title: "Something you just changed",
                detail: handDetail, active: isHand)
            ForEach(rules) { rule in automation(rule) }
            row(symbol: "pin.fill", title: "Your remembered look", detail: keptDetail, active: source == .kept)
            if source == .startup {
                row(symbol: "power", title: "Start-up light", detail: "just after Lumen starts", active: true)
            }
            row(symbol: "sun.max.fill", title: "Daylight curve", detail: "when nothing else applies", active: source == .base)
        }
    }

    private var isHand: Bool {
        if case .override = source { return true }
        return false
    }

    private var handDetail: String {
        guard isHand else { return "until something else happens" }
        let name = model.snapshot?.overrideNames.first ?? ""
        return name == "Manual" ? "your adjustment" : name
    }

    private var keptDetail: String {
        if model.config.keepMode == .off { return "off" }
        guard let kept = model.memory.kept else { return "nothing yet" }
        return kept.name == "Manual" ? "your adjustment" : kept.name
    }

    private func row(symbol: String, title: String, detail: String, active: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(active ? Color.accentColor : .secondary)
            Text(title).fontWeight(active ? .semibold : .regular)
            Spacer()
            Text(detail).foregroundStyle(.secondary).lineLimit(1)
            if active { nowBadge }
        }
        .font(.callout)
        .padding(.horizontal, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.035)))
    }

    private func automation(_ rule: Rule) -> some View {
        let active = source == .rule(id: rule.id)
        let waiting = !active && (model.snapshot?.activeRuleIDs.contains(rule.id) ?? false)
        return HStack(spacing: 8) {
            Image(systemName: rule.when.symbol).frame(width: 18).foregroundStyle(active ? Color.accentColor : .secondary)
            Text(rule.name).fontWeight(active ? .semibold : .regular).lineLimit(1)
                .help("When \(rule.when.summary)")
            if active { nowBadge }
            if waiting { Text("applies, but outranked").font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 4)
            Picker("Scene for \(rule.name)", selection: Binding(
                get: { rule.sceneID },
                set: { id in change(rule.id) { $0.sceneID = id } })) {
                ForEach(model.config.scenes) { Text($0.name).tag($0.id) }
            }
            .labelsHidden().controlSize(.small).frame(width: 140)
            .disabled(!rule.enabled)
            Toggle("Use \(rule.name)", isOn: Binding(get: { rule.enabled }, set: { on in change(rule.id) { $0.enabled = on } }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
        .font(.callout)
        .opacity(rule.enabled ? 1 : 0.5)
        .padding(.horizontal, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.035)))
    }

    private var nowBadge: some View {
        Text("NOW").font(.system(size: 9, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor)).foregroundStyle(.white)
    }

    private func change(_ id: String, _ edit: @escaping (inout Rule) -> Void) {
        model.updateConfig { c in if let i = c.rules.firstIndex(where: { $0.id == id }) { edit(&c.rules[i]) } }
    }
}
