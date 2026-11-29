import Foundation

// MARK: - Facts (what the Mac is doing right now)

public struct FocusStatus: Codable, Equatable, Sendable {
    public var isActive: Bool
    public var name: String?
    public var identifier: String?
    public init(isActive: Bool = false, name: String? = nil, identifier: String? = nil) {
        self.isActive = isActive; self.name = name; self.identifier = identifier
    }
    public static let off = FocusStatus()
}

/// A snapshot of every signal the rules can look at. Provider code fills it; the engine only reads.
public struct Facts: Equatable, Sendable {
    public var now: Date
    public var cameraActive = false
    public var microphoneActive = false
    public var focus: FocusStatus = .off
    public var screenLocked = false
    public var displayAsleep = false
    public var systemAsleep = false
    public var idleSeconds: Double = 0
    public var frontmostBundleID: String?

    public init(now: Date) { self.now = now }
}

// MARK: - Decision

public enum DecisionSource: Equatable, Sendable {
    case paused
    case override(id: String)
    case rule(id: String)
    /// No rule or override applies and Lumen has only just started: see `StartupSettings`.
    case startup
    case base
}

public struct Decision: Sendable {
    public var source: DecisionSource
    /// nil while paused (lamps are left alone).
    public var scene: LumenScene?
    /// Fade to use *if the winner changed*; continuous drift uses a short fixed fade in the Conductor.
    public var transition: Fade
    public var winnerChanged: Bool
    public var daylight: CircadianSample
    /// Human explanation, e.g. “Call — camera is in use (since 14:02)”.
    public var reason: String
    public var activeRuleIDs: [String]
    public var expiredOverrides: [Override]
}

// MARK: - Engine

/// Pure(ish) decision logic: Facts in → Decision out. Holds the small amount of state rules need
/// (activation times, once-per-day bookkeeping, overrides, pause). Fully deterministic given `facts.now`.
public struct Engine {
    public struct RuleRuntime: Codable, Equatable, Sendable {
        public var activeSince: Date?
        public var lingerUntil: Date?
        public var spent = false
        public var lastFiredDayKey: String?
    }

    /// Persisted so an app restart doesn't replay "first activity of the day".
    public struct DayState: Codable, Equatable, Sendable {
        public var dayKey: String = ""
        public var firstActiveAt: Date?
        public init(dayKey: String = "", firstActiveAt: Date? = nil) { self.dayKey = dayKey; self.firstActiveAt = firstActiveAt }
    }

    public private(set) var config: Config
    public private(set) var runtime: [String: RuleRuntime] = [:]
    public private(set) var dayState: DayState
    public private(set) var overrides: [Override] = []
    public private(set) var pausedUntil: Date?
    private var previousActive: Set<String>?
    private var lastSource: DecisionSource?
    private var lastRuleTransition: Fade?
    /// Set while the start-up look may still stand in for the base layer.
    private var startedAt: Date?
    public var env: TimeEnv

    public init(config: Config, env: TimeEnv? = nil, dayState: DayState = DayState()) {
        self.config = config
        self.dayState = dayState
        self.env = env ?? TimeEnv(location: config.location)
    }

    public mutating func update(config: Config) {
        self.config = config
        self.env.location = config.location
    }

    // MARK: Start-up

    /// The app has just started. The first manual choice ends the start-up look, so it can't later switch back on
    /// lamps you have turned off yourself. So does the Mac going to sleep: waking up is not starting up.
    public mutating func beginStartup(at date: Date) { startedAt = date }
    public mutating func endStartup() { startedAt = nil }

    /// Settings and end (nil = no end) of the start-up look, if it applies at `now`. Once run out, it stays closed.
    private mutating func startupWindow(at now: Date) -> (settings: StartupSettings, end: Date?)? {
        guard let startedAt else { return nil }
        let s = config.startupSettings
        let end = s.minutes > 0 ? startedAt.addingTimeInterval(s.minutes * 60) : nil
        if let end, now >= end { self.startedAt = nil; return nil }
        return s.turnOn ? (s, end) : nil
    }

    // MARK: Manual control

    public mutating func addOverride(_ o: Override) {
        startedAt = nil
        overrides.removeAll { $0.id == o.id }
        overrides.append(o)
    }
    public mutating func clearOverrides() { startedAt = nil; overrides.removeAll() }
    public mutating func clearOverride(id: String) { overrides.removeAll { $0.id == id } }

    public mutating func pause(until date: Date?) { startedAt = nil; pausedUntil = date }
    public mutating func resume() { pausedUntil = nil }
    public func isPaused(at now: Date) -> Bool { pausedUntil.map { now < $0 } ?? false }

    // MARK: Evaluation

    public mutating func evaluate(_ facts: Facts) -> Decision {
        let now = facts.now
        updateDayState(facts)

        // 1. Rule activation
        var active: [Rule] = []
        for rule in config.rules where rule.enabled {
            if isActive(rule, facts: facts) { active.append(rule) }
        }
        // stable sort: higher priority first, ties keep list order
        let ordered = active.enumerated().sorted {
            $0.element.priority != $1.element.priority ? $0.element.priority > $1.element.priority : $0.offset < $1.offset
        }.map(\.element)
        let activeIDs = ordered.map(\.id)

        // 2. Context change clears sticky overrides
        let activeSet = Set(activeIDs)
        if let prev = previousActive, prev != activeSet {
            overrides.removeAll { $0.clearOnContextChange }
        }
        previousActive = activeSet

        // 3. Expire timed overrides
        var expired: [Override] = []
        overrides.removeAll { o in
            if let e = o.expiresAt, now >= e { expired.append(o); return true }
            return false
        }

        var daylight = config.curve.sample(at: now, env: env)
        let startup = startupWindow(at: now)

        // 4. Pause
        if isPaused(at: now) {
            return finish(Decision(source: .paused, scene: nil, transition: .instant, winnerChanged: false,
                                   daylight: daylight, reason: "Automation paused", activeRuleIDs: activeIDs,
                                   expiredOverrides: expired))
        } else if pausedUntil != nil { pausedUntil = nil }

        // 5. Winner: best override vs best rule by priority (override wins ties)
        let topOverride = overrides.max { $0.priority < $1.priority }
        let topRule = ordered.first

        var source: DecisionSource = .base
        var scene: LumenScene = config.base
        var transition = config.defaultReleaseTransition
        var reason = "Daylight curve"

        if let o = topOverride, topRule == nil || o.priority >= topRule!.priority {
            source = .override(id: o.id)
            scene = o.scene
            transition = o.transition
            reason = "\(o.name) (manual" + (o.expiresAt.map { ", until \(formatMinutes(env.minuteOfDay($0)))" } ?? "") + ")"
        } else if let r = topRule, let s = config.scene(r.sceneID) {
            source = .rule(id: r.id)
            scene = s
            transition = r.transition
            let since = runtime[r.id]?.activeSince
            reason = "\(r.name) — \(r.when.summary)" + (since.map { " (since \(formatMinutes(env.minuteOfDay($0))))" } ?? "")
        } else if let (settings, end) = startup {
            source = .startup
            scene = settings.sceneID.flatMap { config.scene($0) } ?? config.base
            daylight.brightness = max(daylight.brightness, settings.minimumBrightness)
            reason = "Start-up: \(scene.name)" + (end.map { " until \(formatMinutes(env.minuteOfDay($0)))" } ?? "")
        }

        let changed = lastSource != nil && lastSource != source
        // When leaving a rule, use that rule's release transition.
        if changed, source == .base || source == .startup, case .rule(let prevID)? = lastSource,
           let prevRule = config.rules.first(where: { $0.id == prevID }) {
            transition = prevRule.releaseTransition ?? config.defaultReleaseTransition
        }
        let first = lastSource == nil
        lastSource = source

        return finish(Decision(source: source, scene: scene, transition: transition,
                               winnerChanged: changed || first, daylight: daylight, reason: reason,
                               activeRuleIDs: activeIDs, expiredOverrides: expired))
    }

    private func finish(_ d: Decision) -> Decision { d }

    // MARK: Rule logic

    private mutating func isActive(_ rule: Rule, facts: Facts) -> Bool {
        let now = facts.now
        var rt = runtime[rule.id] ?? RuleRuntime()
        defer { runtime[rule.id] = rt }

        let raw = evaluate(rule.when, facts)

        if raw {
            rt.lingerUntil = nil
            if rt.spent { return false }
            if rt.activeSince == nil {
                if rule.oncePerDay && rt.lastFiredDayKey == dayState.dayKey { return false }
                rt.activeSince = now
                rt.lastFiredDayKey = dayState.dayKey
            }
            if let max = rule.maxDurationSeconds, let since = rt.activeSince, now.timeIntervalSince(since) >= max {
                rt.spent = true
                rt.activeSince = nil
                return false
            }
            return true
        }

        // condition false
        rt.spent = false
        guard rt.activeSince != nil else { return false }
        if rule.lingerSeconds > 0 {
            if rt.lingerUntil == nil { rt.lingerUntil = now.addingTimeInterval(rule.lingerSeconds) }
            if let until = rt.lingerUntil, now < until { return true }
        }
        rt.activeSince = nil
        rt.lingerUntil = nil
        return false
    }

    // MARK: Conditions

    public func isPresent(_ f: Facts) -> Bool {
        !f.screenLocked && !f.displayAsleep && !f.systemAsleep && f.idleSeconds < config.presenceIdleSeconds
    }

    func evaluate(_ c: Condition, _ f: Facts) -> Bool {
        switch c {
        case .always: return true
        case .all(let cs): return cs.allSatisfy { evaluate($0, f) }
        case .any(let cs): return cs.contains { evaluate($0, f) }
        case .not(let x): return !evaluate(x, f)
        case .timeWindow(let from, let to, let days): return inWindow(from, to, days, f.now)
        case .camera(let a): return f.cameraActive == a
        case .microphone(let a): return f.microphoneActive == a
        case .focus(let m):
            switch m {
            case .any: return f.focus.isActive
            case .none: return !f.focus.isActive
            case .named(let names):
                guard f.focus.isActive else { return false }
                let have = [f.focus.name, f.focus.identifier].compactMap { $0?.lowercased() }
                return names.contains { n in have.contains(n.lowercased()) }
            }
        case .userPresent(let p): return isPresent(f) == p
        case .screenLocked(let l): return f.screenLocked == l
        case .systemAsleep(let s): return f.systemAsleep == s
        case .idle(let s): return f.idleSeconds >= s
        case .frontmostApp(let ids): return f.frontmostBundleID.map { ids.contains($0) } ?? false
        case .sinceFirstActivityToday(let mins):
            guard let first = dayState.firstActiveAt else { return false }
            return f.now.timeIntervalSince(first) < mins * 60
        }
    }

    private func inWindow(_ from: TimeAnchor, _ to: TimeAnchor, _ days: [Int]?, _ now: Date) -> Bool {
        let m = env.minuteOfDay(now)
        func norm(_ x: Double) -> Double { var v = x.truncatingRemainder(dividingBy: 1440); if v < 0 { v += 1440 }; return v }
        let a = norm(from.minutes(on: now, env: env))
        let b = norm(to.minutes(on: now, env: env))
        let wd = env.isoWeekday(now)
        if a == b { return days.map { $0.contains(wd) } ?? true } // full day
        if a < b {
            guard m >= a && m < b else { return false }
            return days.map { $0.contains(wd) } ?? true
        }
        // wraps midnight: [a, 24h) belongs to today's weekday, [0, b) belongs to the weekday that *started* the window
        if m >= a { return days.map { $0.contains(wd) } ?? true }
        if m < b {
            let prevWd = wd == 1 ? 7 : wd - 1
            return days.map { $0.contains(prevWd) } ?? true
        }
        return false
    }

    // MARK: Day tracking

    private mutating func updateDayState(_ f: Facts) {
        let key = dayKey(for: f.now)
        if key != dayState.dayKey {
            dayState = DayState(dayKey: key, firstActiveAt: nil)
            // a new day re-arms rules that ran out their max duration
            for id in runtime.keys { runtime[id]?.spent = false }
        }
        if dayState.firstActiveAt == nil, isPresent(f) {
            dayState.firstActiveAt = f.now
        }
    }

    func dayKey(for date: Date) -> String {
        let shifted = date.addingTimeInterval(-Double(config.dayStartHour) * 3600)
        let c = env.calendar.dateComponents([.year, .month, .day], from: shifted)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
