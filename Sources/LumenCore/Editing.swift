import Foundation

// UI-facing editing helpers. They live in the portable core (not in SwiftUI code) so they are unit-tested on Linux.

/// Flat, form-friendly view of a `Condition`: each signal is an optional row in the rule editor.
/// Rows are combined with AND (`matchAny == false`) or OR (`matchAny == true`).
public struct ConditionDraft: Equatable, Sendable {
    public enum FocusDraft: Equatable, Sendable { case any, none, named([String]) }
    public struct Window: Equatable, Sendable {
        public var from: TimeAnchor
        public var to: TimeAnchor
        public var weekdays: [Int]?
        public init(from: TimeAnchor = .at(9), to: TimeAnchor = .at(17), weekdays: [Int]? = nil) {
            self.from = from; self.to = to; self.weekdays = weekdays
        }
    }

    public var matchAny = false
    public var camera: Bool?
    public var microphone: Bool?
    public var focus: FocusDraft?
    public var window: Window?
    public var screenLocked: Bool?
    public var systemAsleep: Bool?
    public var userPresent: Bool?
    public var idleMinutes: Double?
    public var frontmostApps: [String]?
    public var sinceFirstActivityMinutes: Double?

    public init() {}

    /// nil when `c` has a shape the form can't represent (nested any/not, mixed AND/OR, duplicate signals).
    public init?(_ c: Condition) {
        switch c {
        case .always: return
        case .all(let cs): guard Self.absorb(cs, into: &self) else { return nil }
        case .any(let cs): matchAny = true; guard Self.absorb(cs, into: &self) else { return nil }
        default: guard Self.absorb([c], into: &self) else { return nil }
        }
    }

    private static func absorb(_ cs: [Condition], into d: inout ConditionDraft) -> Bool {
        for c in cs {
            switch c {
            case .camera(let a): if d.camera != nil { return false }; d.camera = a
            case .microphone(let a): if d.microphone != nil { return false }; d.microphone = a
            case .focus(let m):
                if d.focus != nil { return false }
                switch m { case .any: d.focus = .any; case .none: d.focus = FocusDraft.none; case .named(let n): d.focus = .named(n) }
            case .timeWindow(let f, let t, let w): if d.window != nil { return false }; d.window = Window(from: f, to: t, weekdays: w)
            case .screenLocked(let l): if d.screenLocked != nil { return false }; d.screenLocked = l
            case .systemAsleep(let s): if d.systemAsleep != nil { return false }; d.systemAsleep = s
            case .userPresent(let p): if d.userPresent != nil { return false }; d.userPresent = p
            case .idle(let s): if d.idleMinutes != nil { return false }; d.idleMinutes = s / 60
            case .frontmostApp(let ids): if d.frontmostApps != nil { return false }; d.frontmostApps = ids
            case .sinceFirstActivityToday(let m): if d.sinceFirstActivityMinutes != nil { return false }; d.sinceFirstActivityMinutes = m
            case .always, .all, .any, .not: return false
            }
        }
        return true
    }

    /// Number of signal rows switched on (the form shows the AND/OR choice only from two rows up).
    public var rowCount: Int {
        [camera != nil, microphone != nil, focus != nil, window != nil, screenLocked != nil, systemAsleep != nil,
         userPresent != nil, idleMinutes != nil, frontmostApps != nil, sinceFirstActivityMinutes != nil]
            .filter { $0 }.count
    }

    public func build() -> Condition {
        var parts: [Condition] = []
        if let c = camera { parts.append(.camera(active: c)) }
        if let m = microphone { parts.append(.microphone(active: m)) }
        if let f = focus {
            switch f {
            case .any: parts.append(.focus(match: .any))
            case .none: parts.append(.focus(match: FocusMatch.none))
            case .named(let n): parts.append(.focus(match: .named(names: n)))
            }
        }
        if let w = window { parts.append(.timeWindow(from: w.from, to: w.to, weekdays: w.weekdays)) }
        if let l = screenLocked { parts.append(.screenLocked(l)) }
        if let s = systemAsleep { parts.append(.systemAsleep(s)) }
        if let p = userPresent { parts.append(.userPresent(p)) }
        if let i = idleMinutes { parts.append(.idle(atLeastSeconds: i * 60)) }
        if let a = frontmostApps { parts.append(.frontmostApp(bundleIDs: a)) }
        if let s = sinceFirstActivityMinutes { parts.append(.sinceFirstActivityToday(lessThanMinutes: s)) }
        switch parts.count {
        case 0: return .always
        case 1: return parts[0]
        default: return matchAny ? .any(of: parts) : .all(of: parts)
        }
    }
}

public extension LumenScene {
    /// The entry for exactly this target (not resolved through `.all`).
    func setting(exactly target: LampTarget) -> LampSetting? {
        entries.last { $0.target == target }?.setting
    }

    /// Add/replace (or remove with nil) the entry for `target`, keeping `.all` first so per-lamp entries refine it.
    mutating func set(_ setting: LampSetting?, for target: LampTarget) {
        entries.removeAll { $0.target == target }
        if let setting { entries.append(SceneEntry(target, setting)) }
        entries.sort { ($0.target == .all ? 0 : 1) < ($1.target == .all ? 0 : 1) }
    }
}

public extension Array where Element == Rule {
    /// After a drag-reorder, priority follows list order (top = highest). Gaps of 10 leave room for manual tweaks.
    func reprioritized() -> [Rule] {
        var copy = self
        for i in copy.indices { copy[i].priority = (copy.count - i) * 10 }
        return copy
    }
}

public extension Config {
    /// Names of Focus modes referenced by rules (to show in the Focus tab).
    var referencedFocusNames: [String] {
        var out: [String] = []
        func walk(_ c: Condition) {
            switch c {
            case .focus(.named(let n)): out += n
            case .all(let cs), .any(let cs): cs.forEach(walk)
            case .not(let x): walk(x)
            default: break
            }
        }
        rules.forEach { walk($0.when) }
        return Array(Set(out)).sorted()
    }

    /// Put the starter scenes, automations and curve back. Scenes you added yourself stay.
    mutating func restoreStarter() {
        let starter = Defaults.starter()
        let starterIDs = Set(starter.scenes.map(\.id))
        scenes = starter.scenes + scenes.filter { !starterIDs.contains($0.id) }
        rules = starter.rules
        curve = starter.curve
    }

    /// Next free id for a user-created scene/rule.
    func uniqueID(_ base: String) -> String {
        // starter scene ids stay reserved even if deleted, so restoring the starter set can't replace one of yours
        let used = Set(scenes.map(\.id) + rules.map(\.id) + Defaults.starter().scenes.map(\.id))
        let slug = base.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        var id = slug.isEmpty ? "item" : slug, n = 2
        while used.contains(id) { id = "\(slug)-\(n)"; n += 1 }
        return id
    }
}
