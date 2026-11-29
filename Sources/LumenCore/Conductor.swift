import Foundation

// MARK: - Driver abstraction

/// A partial update to push to a lamp. `nil` fields are untouched.
public struct LampChange: Equatable, Sendable {
    public var power: Bool?
    public var brightness: Int?
    public var color: ColorSpec?
    public init(power: Bool? = nil, brightness: Int? = nil, color: ColorSpec? = nil) {
        self.power = power; self.brightness = brightness; self.color = color
    }
    public var isEmpty: Bool { power == nil && brightness == nil && color == nil }
}

public struct DriverCapabilities: Sendable {
    /// Smallest sensible spacing between two commands to one lamp.
    public var minimumCommandInterval: TimeInterval
    /// false → no smooth fades; the Conductor jumps straight to targets.
    public var supportsFades: Bool
    public init(minimumCommandInterval: TimeInterval = 0.25, supportsFades: Bool = true) {
        self.minimumCommandInterval = minimumCommandInterval
        self.supportsFades = supportsFades
    }
}

public enum DriverError: Error, Equatable {
    case unreachable(String)
    case timeout
    case unknownLamp(String)
    /// Lamp is reachable but the transport can't read its state back (e.g. Bluetooth before the first command).
    case stateUnknown
}

public protocol LampDriver: Sendable {
    var capabilities: DriverCapabilities { get }
    /// Send the change. For power-on, implementations send power first; for power-off, power last.
    func apply(_ change: LampChange, to lamp: LampID) async throws
    func fetchState(of lamp: LampID) async throws -> LampState
}

public protocol TimeSource: Sendable { func now() -> Date }
public struct SystemTimeSource: TimeSource {
    public init() {}
    public func now() -> Date { Date() }
}

// MARK: - Interpolation

enum Interp {
    /// `t` is already eased.
    static func state(from a: LampState, to b: LampState, _ t: Double) -> LampState {
        if t <= 0 { return a }
        if t >= 1 { return b }
        switch (a.on, b.on) {
        case (true, true):
            return LampState(on: true,
                             brightness: a.brightness + (b.brightness - a.brightness) * t,
                             color: ColorSpec.mix(a.color, b.color, t))
        case (false, true):
            // Power up dark, ramp brightness; colour is the destination from the start (the old colour is stale).
            return LampState(on: true, brightness: 1 + (b.brightness - 1) * t, color: b.color)
        case (true, false):
            // Ramp to 1 % first; power-off happens at t == 1.
            return LampState(on: true, brightness: a.brightness + (1 - a.brightness) * t, color: a.color)
        case (false, false):
            return b
        }
    }
}

struct Track {
    struct Segment { var to: LampState; var duration: Double; var easing: Easing }
    var from: LampState
    var segments: [Segment]
    var start: Date

    var finalTarget: LampState { segments.last?.to ?? from }

    func state(at now: Date) -> (state: LampState, done: Bool) {
        var elapsed = now.timeIntervalSince(start)
        var cursor = from
        for seg in segments {
            if seg.duration <= 0 { cursor = seg.to; continue }
            if elapsed < seg.duration {
                return (Interp.state(from: cursor, to: seg.to, seg.easing.apply(elapsed / seg.duration)), false)
            }
            elapsed -= seg.duration
            cursor = seg.to
        }
        return (cursor, true)
    }
}

// MARK: - Snapshot for UIs

public struct LampSnapshot: Sendable, Identifiable {
    public var id: LampID
    public var name: String
    public var shown: LampState?
    public var target: LampState?
    public var online: Bool
    public var fading: Bool

    // explicit public init: the synthesized memberwise init of a public struct is internal
    public init(id: LampID, name: String, shown: LampState?, target: LampState?, online: Bool, fading: Bool) {
        self.id = id; self.name = name; self.shown = shown; self.target = target; self.online = online; self.fading = fading
    }
}

public struct Snapshot: Sendable {
    public var reason: String
    public var source: DecisionSource
    public var activeRuleIDs: [String]
    public var daylight: CircadianSample
    public var paused: Bool
    public var facts: Facts
    public var lamps: [LampSnapshot]
    public var overrideNames: [String]

    public init(reason: String, source: DecisionSource, activeRuleIDs: [String], daylight: CircadianSample,
                paused: Bool, facts: Facts, lamps: [LampSnapshot], overrideNames: [String]) {
        self.reason = reason; self.source = source; self.activeRuleIDs = activeRuleIDs; self.daylight = daylight
        self.paused = paused; self.facts = facts; self.lamps = lamps; self.overrideNames = overrideNames
    }
}

// MARK: - Conductor

/// Runs the engine, turns decisions into per-lamp fade tracks, streams frames to the driver and keeps
/// the lamps converged with what we want (UDP drops, power cycles, edits in the vendor app).
public actor Conductor {
    public struct Tuning: Sendable {
        public var frameInterval: TimeInterval = 0.25
        public var idleInterval: TimeInterval = 1.0
        public var driftSeconds: Double = 2.0
        public var reconcileInterval: TimeInterval = 20
        public var retryBackoff: TimeInterval = 3
        public init() {}
    }

    private var engine: Engine
    private var config: Config
    private let driver: LampDriver
    private let time: TimeSource
    public var tuning: Tuning

    private(set) var facts: Facts
    private var tracks: [LampID: Track] = [:]
    /// What we believe the lamp currently shows (last successfully sent / fetched).
    private var sent: [LampID: LampState] = [:]
    /// What we last decided the lamp should end up at.
    private var wanted: [LampID: LampState] = [:]
    private var online: [LampID: Bool] = [:]
    private var lastSendAt: [LampID: Date] = [:]
    private var retryAfter: [LampID: Date] = [:]
    private var lastReconcile: Date = .distantPast
    private var lastDecision: Decision?
    private var manualEntries: [LampTarget: LampSetting] = [:]
    private var stepping = false
    private var rerun = false
    /// Set by `shutDown()` and never cleared: from then on nothing but "off" is sent to the lamps.
    private var isShutDown = false
    private var observer: (@Sendable (Snapshot) -> Void)?

    public init(config: Config, driver: LampDriver, time: TimeSource = SystemTimeSource(),
                env: TimeEnv? = nil,
                dayState: Engine.DayState = Engine.DayState(), tuning: Tuning = Tuning()) {
        self.config = config
        self.driver = driver
        self.time = time
        self.tuning = tuning
        self.engine = Engine(config: config, env: env, dayState: dayState)
        self.facts = Facts(now: time.now())
    }

    // MARK: Observation & persistence hooks

    public func setObserver(_ f: @escaping @Sendable (Snapshot) -> Void) { observer = f }
    public func dayState() -> Engine.DayState { engine.dayState }
    public func currentDecision() -> Decision? { lastDecision }

    // MARK: Inputs

    /// Providers call this when a signal changes; triggers an immediate evaluation.
    public func update(_ change: @Sendable (inout Facts) -> Void) async {
        change(&facts)
        // Right here rather than in `step`: while a step is busy with a lamp, the wake-up could overwrite this fact
        // before it was ever evaluated.
        if facts.systemAsleep { engine.endStartup() }
        await step(now: time.now())
    }

    public func reload(config: Config) async {
        self.config = config
        engine.update(config: config)
        await step(now: time.now())
    }

    // MARK: Start-up

    /// Call when the app starts, before the first step: see `StartupSettings`.
    public func beginStartup() { engine.beginStartup(at: time.now()) }

    // MARK: Manual control

    public func activate(scene: LumenScene, name: String? = nil, forSeconds: Double? = nil,
                         clearOnContextChange: Bool = true, endCue: EndCue = .none,
                         transition: Fade = Fade(seconds: 1.5)) async {
        let now = time.now()
        manualEntries.removeAll()
        engine.clearOverrides()
        engine.addOverride(Override(id: "manual", name: name ?? scene.name, scene: scene, transition: transition,
                                    createdAt: now, expiresAt: forSeconds.map { now.addingTimeInterval($0) },
                                    clearOnContextChange: clearOnContextChange, endCue: endCue))
        await step(now: now)
    }

    /// Slider/colour changes from the UI. `lamp == nil` edits all lamps ("linked").
    public func adjustManual(lamp: LampID?, power: PowerSetting? = nil, brightness: Double? = nil,
                             color: ColorSpec? = nil, clearOnContextChange: Bool = true) async {
        let now = time.now()
        if !engine.overrides.contains(where: { $0.id == "manual" && $0.scene.id == "manual-adjust" }) {
            manualEntries.removeAll()
        }
        let target: LampTarget = lamp.map { .lamp(id: $0) } ?? .all
        // seed from whatever is showing so unspecified fields stay put
        var s = manualEntries[target] ?? LampSetting(power: .keep, brightness: .keep, color: .keep)
        if let p = power { s.power = p } else if s.power == .keep, brightness != nil || color != nil { s.power = .on }
        if let b = brightness { s.brightness = .fixed(value: b) }
        if let c = color { s.color = .fixed(color: c) }
        manualEntries[target] = s
        if target == .all { manualEntries = manualEntries.filter { $0.key == .all } } // linked edit supersedes per-lamp
        let entries = manualEntries.sorted { ($0.key == .all ? 0 : 1) < ($1.key == .all ? 0 : 1) }
            .map { SceneEntry($0.key, $0.value) }
        let scene = LumenScene(id: "manual-adjust", name: "Manual", symbol: "slider.horizontal.3", entries: entries)
        engine.addOverride(Override(id: "manual", name: "Manual", scene: scene, transition: Fade(seconds: 0.25),
                                    createdAt: now, expiresAt: nil, clearOnContextChange: clearOnContextChange))
        await step(now: now)
    }

    public func clearOverrides() async {
        manualEntries.removeAll()
        engine.clearOverrides()
        await step(now: time.now())
    }

    public func pause(forSeconds: Double?) async {
        engine.pause(until: forSeconds.map { time.now().addingTimeInterval($0) } ?? .distantFuture)
        await step(now: time.now())
    }

    public func resume() async {
        engine.resume()
        await step(now: time.now())
    }

    /// Blink the given lamps (default all) so the user can tell which is which.
    public func identify(_ ids: [LampID]? = nil) {
        let now = time.now()
        for lamp in (ids ?? config.lamps.map(\.id)) {
            let base = tracks[lamp]?.finalTarget ?? wanted[lamp] ?? sent[lamp] ?? .off
            tracks[lamp] = pulseTrack(base: base, from: sent[lamp] ?? base, cycles: 3, now: now)
        }
    }

    /// Read real lamp state at startup so fades start from reality.
    public func syncFromLamps() async {
        for lamp in config.lamps {
            do {
                sent[lamp.id] = try await driver.fetchState(of: lamp.id)
                online[lamp.id] = true
            } catch DriverError.stateUnknown { online[lamp.id] = true }
            catch { online[lamp.id] = false }
        }
        publish()
    }

    // MARK: Shutdown

    /// The app is about to quit: switch every lamp off, also while paused or overridden, and stop driving them.
    /// Callers must bound the wait: an unreachable lamp takes a few seconds to give up on.
    public func shutDown() async {
        isShutDown = true
        tracks.removeAll()
        let ids = config.lamps.map(\.id)
        // Right away, in case waiting for the in-flight step below uses up the caller's time.
        await Conductor.switchOff(ids, driver, attempts: 1)
        // A step that was already sending may still deliver an "on" frame. Let it finish, then have the last word.
        while stepping { try? await Task.sleep(nanoseconds: 20_000_000) }
        await Conductor.switchOff(ids, driver, attempts: 3)
    }

    /// Switch lamps off in parallel. A datagram can get lost, so ask each lamp afterwards and resend if it is still on.
    private static func switchOff(_ ids: [LampID], _ driver: LampDriver, attempts: Int) async {
        await withTaskGroup(of: Void.self) { group in
            for lamp in ids {
                group.addTask {
                    for attempt in 1...attempts {
                        do {
                            // park at 1 %, like every other way of going dark (see `diff`)
                            try await driver.apply(LampChange(power: false, brightness: 1), to: lamp)
                            if attempt == attempts { return }
                            if try await !driver.fetchState(of: lamp).on { return }
                        } catch DriverError.stateUnknown {
                            return // sent, and this transport can't read back
                        } catch {}
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
            }
        }
    }

    // MARK: Loop

    public func run() async {
        await syncFromLamps()
        while !Task.isCancelled && !isShutDown {
            await step(now: time.now())
            let delay = tracks.isEmpty ? tuning.idleInterval : tuning.frameInterval
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }

    /// One deterministic tick: evaluate rules, (re)target lamps, emit one frame per lamp. Exposed for tests.
    public func step(now: Date) async {
        if isShutDown { return }
        if stepping { rerun = true; return }
        stepping = true
        defer { stepping = false }
        repeat {
            rerun = false
            facts.now = now
            let decision = engine.evaluate(facts)
            lastDecision = decision
            retarget(decision, now: now)
            for o in decision.expiredOverrides where o.endCue == .pulse { pulseAll(now: now) }
            await emitFrames(now: now)
            await reconcileIfDue(now: now)
            publish()
        } while rerun && !isShutDown
    }

    // MARK: Targeting

    private func retarget(_ d: Decision, now: Date) {
        guard let scene = d.scene else { return } // paused
        let caps = driver.capabilities
        for lamp in config.lamps {
            let current = wanted[lamp.id] ?? sent[lamp.id] ?? .off
            guard let desired = scene.resolve(for: lamp.id, current: current, daylight: d.daylight) else { continue }
            let known = sent[lamp.id] != nil
            let changedEnough = wanted[lamp.id].map { Conductor.differs(desired, $0) } ?? true
            guard d.winnerChanged || changedEnough else { continue }
            wanted[lamp.id] = desired
            let from = tracks[lamp.id]?.state(at: now).state ?? sent[lamp.id] ?? desired
            var seconds = d.winnerChanged ? d.transition.seconds : tuning.driftSeconds
            if !caps.supportsFades || !known { seconds = 0 }
            let easing = d.winnerChanged ? d.transition.easing : .linear
            tracks[lamp.id] = Track(from: from, segments: [.init(to: desired, duration: seconds, easing: easing)], start: now)
        }
    }

    static func differs(_ a: LampState, _ b: LampState) -> Bool {
        if a.on != b.on { return true }
        if !a.on { return false }
        if abs(a.brightness - b.brightness) >= 1 { return true }
        return colorDistance(a.color, b.color) >= 25
    }

    /// Roughly "Kelvin or RGB-channel steps"; mixed kinds always differ.
    static func colorDistance(_ a: ColorSpec, _ b: ColorSpec) -> Double {
        switch (a, b) {
        case let (.kelvin(x), .kelvin(y)): return Double(abs(x - y))
        case let (.rgb(x), .rgb(y)): return Double(max(abs(x.r8 - y.r8), abs(x.g8 - y.g8), abs(x.b8 - y.b8))) * 8
        default: return 1000
        }
    }

    private func pulseTrack(base: LampState, from: LampState, cycles: Int, now: Date) -> Track {
        let peak = base.on ? base : LampState(on: true, brightness: 100, color: .kelvin(5000))
        var dim = peak; dim.brightness = max(1, peak.brightness * 0.15)
        var segs: [Track.Segment] = []
        if !from.on { segs.append(.init(to: LampState(on: true, brightness: 1, color: peak.color), duration: 0, easing: .linear)) }
        for _ in 0..<cycles {
            segs.append(.init(to: dim, duration: 0.3, easing: .easeInOut))
            segs.append(.init(to: peak, duration: 0.3, easing: .easeInOut))
        }
        segs.append(.init(to: base, duration: 0.6, easing: .easeInOut))
        return Track(from: from, segments: segs, start: now)
    }

    private func pulseAll(now: Date) {
        for lamp in config.lamps {
            let base = tracks[lamp.id]?.finalTarget ?? wanted[lamp.id] ?? sent[lamp.id] ?? .off
            tracks[lamp.id] = pulseTrack(base: base, from: sent[lamp.id] ?? base, cycles: 2, now: now)
        }
    }

    // MARK: Frames

    private func emitFrames(now: Date) async {
        let caps = driver.capabilities
        for lamp in config.lamps.map(\.id) {
            if isShutDown { return }
            guard let track = tracks[lamp] else { continue }
            if let r = retryAfter[lamp], now < r { continue }
            let (state, done) = track.state(at: now)
            if !done, let last = lastSendAt[lamp], now.timeIntervalSince(last) < max(caps.minimumCommandInterval, 0.05) { continue }

            let change = Conductor.diff(from: sent[lamp], to: state, final: done)
            if !change.isEmpty {
                do {
                    try await driver.apply(change, to: lamp)
                    sent[lamp] = Conductor.merge(sent[lamp], change, state)
                    lastSendAt[lamp] = now
                    online[lamp] = true
                    retryAfter[lamp] = nil
                } catch {
                    online[lamp] = false
                    retryAfter[lamp] = now.addingTimeInterval(tuning.retryBackoff)
                    continue // keep the track; retry later
                }
            }
            if done { tracks[lamp] = nil }
        }
    }

    /// What must be sent so a lamp showing `old` shows `new`. Mid-fade frames skip sub-perceptual steps.
    static func diff(from old: LampState?, to new: LampState, final: Bool) -> LampChange {
        var c = LampChange()
        // A lamp that is going dark always parks at 1 % so the next power-on starts dim (no flash).
        let nb = new.on ? Int(new.brightness.rounded()) : 1
        guard let old else { // unknown lamp: send everything needed
            c.power = new.on
            c.brightness = nb
            if new.on { c.color = new.color }
            return c
        }
        if !old.on && !new.on { return LampChange() }
        if old.on != new.on { c.power = new.on }
        let ob = old.on ? Int(old.brightness.rounded()) : 1
        if nb != ob || c.power == true { c.brightness = nb }
        if new.on {
            let cd = colorDistance(old.color, new.color)
            if c.power == true || (final ? cd > 0 : cd >= 25) { c.color = new.color }
        }
        return c
    }

    static func merge(_ old: LampState?, _ change: LampChange, _ target: LampState) -> LampState {
        var s = old ?? target
        if let p = change.power { s.on = p }
        if let b = change.brightness { s.brightness = Double(b) }
        if let c = change.color { s.color = c }
        return s
    }
    // Note: `merge` records exactly what was transmitted, so the next diff only sends what is still missing.

    // MARK: Convergence

    private func reconcileIfDue(now: Date) async {
        guard now.timeIntervalSince(lastReconcile) >= tuning.reconcileInterval, tracks.isEmpty else { return }
        lastReconcile = now
        for lamp in config.lamps.map(\.id) {
            if isShutDown { return }
            do {
                let actual = try await driver.fetchState(of: lamp)
                online[lamp] = true
                if engine.isPaused(at: now) { sent[lamp] = actual; continue }
                if let want = wanted[lamp], Conductor.drifted(actual, want) {
                    sent[lamp] = actual
                    tracks[lamp] = Track(from: actual, segments: [.init(to: want, duration: 0, easing: .linear)], start: now)
                } else {
                    sent[lamp] = actual
                }
            } catch DriverError.stateUnknown {
                online[lamp] = true
            } catch {
                online[lamp] = false
            }
        }
        await emitFrames(now: now)
    }

    /// Tolerant comparison (lamps round values and report Kelvin/RGB differently).
    static func drifted(_ actual: LampState, _ want: LampState) -> Bool {
        if actual.on != want.on { return true }
        if !want.on { return false }
        if abs(actual.brightness - want.brightness) > 3 { return true }
        switch (actual.color, want.color) {
        case let (.kelvin(a), .kelvin(b)): return abs(a - b) > 150
        case let (.rgb(a), .rgb(b)): return max(abs(a.r8 - b.r8), abs(a.g8 - b.g8), abs(a.b8 - b.b8)) > 12
        default: return true
        }
    }

    // MARK: Snapshot

    private func publish() {
        guard let observer else { return }
        let d = lastDecision
        let lamps = config.lamps.map { l in
            LampSnapshot(id: l.id, name: l.name, shown: tracks[l.id]?.state(at: facts.now).state ?? sent[l.id],
                         target: wanted[l.id], online: online[l.id] ?? false, fading: tracks[l.id] != nil)
        }
        observer(Snapshot(reason: d?.reason ?? "Starting…", source: d?.source ?? .base,
                          activeRuleIDs: d?.activeRuleIDs ?? [], daylight: d?.daylight ?? .neutral,
                          paused: engine.isPaused(at: facts.now), facts: facts, lamps: lamps,
                          overrideNames: engine.overrides.map(\.name)))
    }
}

/// Used when no real transport could be opened (e.g. UDP port busy): the UI keeps working and shows lamps offline.
public struct NullDriver: LampDriver {
    public let capabilities = DriverCapabilities()
    public init() {}
    public func apply(_ change: LampChange, to lamp: LampID) async throws { throw DriverError.unreachable("no transport") }
    public func fetchState(of lamp: LampID) async throws -> LampState { throw DriverError.unreachable("no transport") }
}

/// Sends each lamp's commands to the driver responsible for it (some lamps on Wi-Fi/LAN, some on Bluetooth).
public actor RoutingDriver: LampDriver {
    public nonisolated let capabilities: DriverCapabilities
    private var routes: [LampID: LampDriver] = [:]
    private let fallback: LampDriver

    /// - Parameter all: every driver that may be routed to (used to derive conservative combined capabilities).
    public init(fallback: LampDriver, all: [LampDriver]) {
        self.fallback = fallback
        let caps = ([fallback] + all).map(\.capabilities)
        capabilities = DriverCapabilities(minimumCommandInterval: caps.map(\.minimumCommandInterval).max() ?? 0.25,
                                          supportsFades: caps.allSatisfy(\.supportsFades))
    }

    public func setRoutes(_ r: [LampID: LampDriver]) { routes = r }

    public func apply(_ change: LampChange, to lamp: LampID) async throws {
        try await (routes[lamp] ?? fallback).apply(change, to: lamp)
    }
    public func fetchState(of lamp: LampID) async throws -> LampState {
        try await (routes[lamp] ?? fallback).fetchState(of: lamp)
    }
}
