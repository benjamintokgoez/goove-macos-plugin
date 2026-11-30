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
    let id = UUID()
    var from: LampState
    var segments: [Segment]
    var start: Date
    /// Set for a moving look: fade from `from` into the motion (using the first segment), then stay on it.
    var follow: MotionRun? = nil

    var finalTarget: LampState { segments.last?.to ?? from }

    func state(at now: Date) -> (state: LampState, done: Bool) {
        var elapsed = now.timeIntervalSince(start)
        if let follow {
            let target = follow.frame(at: now)
            if let fade = segments.first, fade.duration > 0, elapsed < fade.duration {
                return (Interp.state(from: from, to: target, fade.easing.apply(elapsed / fade.duration)), false)
            }
            return (target, follow.isFinished(at: now))
        }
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
    /// The look's own setting for this lamp. Differs from `target` while a moving look runs: this is what sliders edit.
    public var base: LampState?

    // explicit public init: the synthesized memberwise init of a public struct is internal
    public init(id: LampID, name: String, shown: LampState?, target: LampState?, online: Bool, fading: Bool,
                base: LampState? = nil) {
        self.id = id; self.name = name; self.shown = shown; self.target = target; self.online = online; self.fading = fading
        self.base = base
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
    /// The scene in charge (nil while paused).
    public var scene: LumenScene? = nil
    /// The motion that is playing, and its clock start.
    public var motion: Motion? = nil
    public var motionEpoch: Date? = nil
    public var keepMode: KeepMode = .today
    public var memory = LookMemory()
    /// A call, Focus or app automation applies: choices made now don't replace the remembered look.
    public var takeoverRuleID: String? = nil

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
    /// What the scene in charge asks of each lamp. Kept apart from `wanted`, which moves while a motion plays.
    private struct Request {
        var base: LampState
        var run: MotionRun?
    }
    private var requested: [LampID: Request] = [:]
    /// The fade of a change made by hand, used by the next retarget so sliders feel immediate.
    private var manualFade: Fade?
    private var needsFullFrame: Set<LampID> = []
    private var flashGuard = FlashGuard()
    private var stepping = false
    private var rerun = false
    /// Set by `shutDown()` and never cleared: from then on nothing but "off" is sent to the lamps.
    private var isShutDown = false
    private var observer: (@Sendable (Snapshot) -> Void)?

    public init(config: Config, driver: LampDriver, time: TimeSource = SystemTimeSource(),
                env: TimeEnv? = nil,
                dayState: Engine.DayState = Engine.DayState(), tuning: Tuning = Tuning(),
                memory: LookMemory = LookMemory()) {
        self.config = config
        self.driver = driver
        self.time = time
        self.tuning = tuning
        self.engine = Engine(config: config, env: env, dayState: dayState, memory: memory)
        self.facts = Facts(now: time.now())
    }

    // MARK: Observation & persistence hooks

    public func setObserver(_ f: @escaping @Sendable (Snapshot) -> Void) { observer = f }
    public func dayState() -> Engine.DayState { engine.dayState }
    public func currentDecision() -> Decision? { lastDecision }
    public func lookMemory() -> LookMemory { engine.memory }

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
        // a removed lamp must leave nothing behind: a leftover track would stop drift correction for the others
        let ids = Set(config.lamps.map(\.id))
        requested = requested.filter { ids.contains($0.key) }
        tracks = tracks.filter { ids.contains($0.key) }
        needsFullFrame.formIntersection(ids)
        await step(now: time.now())
    }

    // MARK: Start-up

    /// Call when the app starts, before the first step: see `StartupSettings`.
    public func beginStartup() { engine.beginStartup(at: time.now()) }

    // MARK: Manual control

    /// Show a scene because the user asked for it.
    /// - Parameters:
    ///   - remember: false for previews and timers, which must not replace the remembered look.
    ///   - restartMotion: false while editing a running motion, so it carries on from the same point.
    public func activate(scene: LumenScene, name: String? = nil, forSeconds: Double? = nil,
                         clearOnContextChange: Bool = true, endCue: EndCue = .none,
                         transition: Fade = Fade(seconds: 1.5),
                         remember: Bool = true, restartMotion: Bool = true) async {
        let now = time.now()
        let label = name ?? scene.name
        let epoch = motionEpoch(for: scene.motion, restart: restartMotion, now: now)
        engine.clearOverrides()
        let rememberable = remember && forSeconds == nil
        engine.addOverride(Override(id: "manual", name: label, scene: scene, transition: transition,
                                    createdAt: now, expiresAt: forSeconds.map { now.addingTimeInterval($0) },
                                    clearOnContextChange: clearOnContextChange, endCue: endCue, motionEpoch: epoch,
                                    rememberable: rememberable))
        if rememberable {
            var current = facts   // a call may have started since the last evaluation
            current.now = now
            engine.remember(selfContained(scene, now: now), name: label,
                            motionEpoch: scene.motion == nil ? nil : epoch, at: now, facts: current)
        }
        manualFade = transition
        await step(now: now)
    }

    /// Slider/colour changes from the UI. `lamp == nil` edits all lamps ("linked").
    /// Brightness and power keep a moving look moving; choosing a colour makes it still.
    public func adjustManual(lamp: LampID?, power: PowerSetting? = nil, brightness: Double? = nil,
                             color: ColorSpec? = nil, clearOnContextChange: Bool = true) async {
        var look = currentLook()
        look.apply(power: power.flatMap { $0 == .keep ? nil : $0 == .on }, brightness: brightness, color: color,
                   to: lamp.map { .lamp(id: $0) } ?? .all)
        await activate(edited: look, name: "Manual", clearOnContextChange: clearOnContextChange,
                       transition: Fade(seconds: 0.25))
    }

    /// The least `setAllPower` switches a lamp on with, if it was parked at 1 %: where the daylight curve leaves
    /// lamps it has switched off at night. 1 % would look as if nothing had happened.
    static let switchOnBrightness: Double = 30

    /// All lamps off, or on again. Brightness, colour and a moving look are kept for when they come back.
    public func setAllPower(_ on: Bool) async {
        var look = currentLook()
        look.apply(power: on, to: .all)
        if on {
            for (id, state) in look.lamps where state.brightness <= 1 {
                look.lamps[id]?.brightness = Conductor.switchOnBrightness
            }
        }
        await activate(edited: look, name: on ? "Lamps on" : "Lamps off", transition: Fade(seconds: 0.6))
    }

    private func activate(edited look: StudioLook, name: String, clearOnContextChange: Bool = true,
                          transition: Fade) async {
        let scene = look.scene(id: "manual-adjust", name: name, symbol: "slider.horizontal.3", lamps: config.lamps)
        await activate(scene: scene, name: name, clearOnContextChange: clearOnContextChange,
                       transition: transition, restartMotion: false)
    }

    /// "Keep this look": remember what is chosen right now, even while an automation is in charge.
    public func keepCurrentLook() async {
        let now = time.now()
        if let o = engine.overrides.last(where: { $0.id == "manual" && $0.expiresAt == nil }) {
            engine.keep(selfContained(o.scene, now: now), name: o.name,
                        motionEpoch: o.scene.motion == nil ? nil : o.motionEpoch, at: now)
        } else {
            let look = currentLook()
            let name = lastDecision?.scene?.name ?? "My look"
            engine.keep(look.scene(id: "studio-custom", name: name, symbol: "sparkles", lamps: config.lamps),
                        name: name, motionEpoch: look.motion == nil ? nil : lastDecision?.motionEpoch, at: now)
        }
        await step(now: now)
    }

    /// Show the most recent hand-made look again.
    public func restoreLastLook() async {
        guard let last = engine.memory.last else { return }
        await activate(scene: last.scene, name: last.name)
    }

    /// Drop manual choices *and* the remembered look: from here on automations and the daylight curve decide.
    public func backToAutomatic() async {
        engine.forgetKeptLook()
        engine.resume()
        engine.clearOverrides()
        await step(now: time.now())
    }

    /// A lamp's setting as the controls should see it. Once a one-shot ramp is over, that is where it ended:
    /// otherwise a finished wind down would swallow every later change.
    private func setting(of request: Request, at now: Date) -> LampState {
        guard let run = request.run, run.isFinished(at: now) else { return request.base }
        return run.motion.resting(base: request.base, lampIndex: run.lampIndex,
                                  elapsed: now.timeIntervalSince(run.epoch))
    }

    private func shownBase(_ lamp: LampID) -> LampState {
        requested[lamp].map { setting(of: $0, at: time.now()) } ?? wanted[lamp] ?? sent[lamp] ?? .off
    }

    /// What the lamps are set to, as an editable look. A choice that may not have reached the lamps yet wins over
    /// what they have, so quick successive edits don't undo each other.
    private func currentLook() -> StudioLook {
        let now = time.now()
        var look = StudioLook()
        for lamp in config.lamps { look.lamps[lamp.id] = shownBase(lamp.id) }
        var epoch: Date?
        if let o = engine.overrides.last(where: { $0.id == "manual" }) {
            look = StudioLook(scene: o.scene, lamps: config.lamps, current: look.lamps,
                              daylight: config.curve.sample(at: now, env: engine.env))
            epoch = o.motionEpoch ?? o.createdAt
        } else if let run = config.lamps.lazy.compactMap({ self.requested[$0.id]?.run }).first {
            look.motion = run.motion
            epoch = run.epoch
        }
        if let motion = look.motion, let epoch, motion.isFinished(elapsed: now.timeIntervalSince(epoch)) {
            look.settle(lamps: config.lamps, elapsed: now.timeIntervalSince(epoch))
        }
        return look
    }

    /// A remembered look must not depend on whatever happened to show before it, so "keep" values and unmentioned
    /// lamps are written out. Daylight-following values stay as they are.
    private func selfContained(_ scene: LumenScene, now: Date) -> LumenScene {
        let complete = config.lamps.allSatisfy { lamp in
            guard let s = scene.setting(for: lamp.id) else { return false }
            return s.power == .off || (s.power == .on && s.brightness != .keep && s.color != .keep)
        }
        if complete { return scene }
        let daylight = config.curve.sample(at: now, env: engine.env)
        var look = StudioLook(motion: scene.motion)
        for lamp in config.lamps {
            let current = shownBase(lamp.id)
            look.lamps[lamp.id] = scene.resolve(for: lamp.id, current: current, daylight: daylight) ?? current
        }
        return look.scene(id: scene.id, name: scene.name, symbol: scene.symbol, lamps: config.lamps)
    }

    private func motionEpoch(for motion: Motion?, restart: Bool, now: Date) -> Date {
        guard let motion, !restart,
              let running = config.lamps.lazy.compactMap({ self.requested[$0.id]?.run }).first,
              let continued = motion.epoch(continuing: running.motion, since: running.epoch, now: now)
        else { return now }
        return continued
    }

    public func clearOverrides() async {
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
        var now = now
        var again = false
        repeat {
            // A re-run happens later than the tick that queued it; the flash guard needs the real time.
            if again { now = max(now, time.now()) }
            again = true
            rerun = false
            facts.now = now
            let decision = engine.evaluate(facts)
            lastDecision = decision
            retarget(decision, now: now)
            for o in decision.expiredOverrides where o.endCue == .pulse { pulseAll(now: now) }
            if decision.scene != nil { resumeMotion(now: now) }
            await emitFrames(now: now)
            await reconcileIfDue(now: now)
            publish()
        } while rerun && !isShutDown
    }

    // MARK: Targeting

    private func retarget(_ d: Decision, now: Date) {
        defer { manualFade = nil }
        guard let scene = d.scene else { // paused: lamps are left as they are, so a moving look stops
            for lamp in config.lamps { stopMotion(lamp.id) }
            return
        }
        let caps = driver.capabilities
        for (index, lamp) in config.lamps.enumerated() {
            // "keep" means keep the setting, not whatever frame a motion happens to be on
            let current = requested[lamp.id].map { setting(of: $0, at: now) } ?? wanted[lamp.id] ?? sent[lamp.id] ?? .off
            var resolved = scene.resolve(for: lamp.id, current: current, daylight: d.daylight)
            // a remembered look knows nothing about a lamp added later: that one follows the daylight look
            if resolved == nil, d.source == .kept {
                resolved = config.base.resolve(for: lamp.id, current: current, daylight: d.daylight)
            }
            guard let desired = resolved else {
                stopMotion(lamp.id)
                continue
            }
            // a transport without fades can't play a motion: it gets the still look
            let motion = caps.supportsFades && desired.on ? scene.motion : nil
            let run = motion.map { MotionRun(motion: $0, base: desired, lampIndex: index, epoch: d.motionEpoch) }
            let known = sent[lamp.id] != nil
            let changed: Bool
            if let old = requested[lamp.id] {
                // by hand every step counts; automatic drift waits until it is worth sending
                let moved = manualFade != nil ? desired != old.base : Conductor.differs(desired, old.base)
                let epochMoved = zip2(run, old.run).map { abs($0.epoch.timeIntervalSince($1.epoch)) > 0.5 } ?? false
                changed = moved || run?.motion != old.run?.motion || epochMoved
            } else {
                changed = true
            }
            guard d.winnerChanged || changed else { continue }
            requested[lamp.id] = Request(base: desired, run: run)
            wanted[lamp.id] = run?.frame(at: now) ?? desired
            let from = tracks[lamp.id]?.state(at: now).state ?? sent[lamp.id] ?? desired
            var seconds = d.winnerChanged ? d.transition.seconds : tuning.driftSeconds
            var easing = d.winnerChanged ? d.transition.easing : .linear
            if let manualFade { seconds = manualFade.seconds; easing = manualFade.easing }
            if !caps.supportsFades || !known { seconds = 0 }
            tracks[lamp.id] = Track(from: from, segments: [.init(to: desired, duration: seconds, easing: easing)],
                                    start: now, follow: run)
        }
    }

    private func zip2<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
        guard let a, let b else { return nil }
        return (a, b)
    }

    private func stopMotion(_ lamp: LampID) {
        if tracks[lamp]?.follow != nil { tracks[lamp] = nil }
        requested[lamp]?.run = nil
    }

    /// A blink or a re-sent frame replaces a lamp's track; put the motion back once that is over.
    private func resumeMotion(now: Date) {
        for lamp in config.lamps.map(\.id) {
            guard tracks[lamp] == nil, let request = requested[lamp], let run = request.run,
                  !run.isFinished(at: now) else { continue }
            tracks[lamp] = Track(from: sent[lamp] ?? run.frame(at: now),
                                 segments: [.init(to: request.base, duration: 0.6, easing: .easeInOut)],
                                 start: now, follow: run)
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
        for _ in 0..<cycles { // half a second each way: no faster than `FlashGuard` allows
            segs.append(.init(to: dim, duration: 0.5, easing: .easeInOut))
            segs.append(.init(to: peak, duration: 0.5, easing: .easeInOut))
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
            // The clock moves on while earlier lamps are being sent to: judge each frame by when it really goes out.
            let sending = max(now, time.now())
            if let r = retryAfter[lamp], sending < r, r.timeIntervalSince(sending) <= tuning.retryBackoff { continue }
            let (state, done) = track.state(at: sending)
            if let run = track.follow { wanted[lamp] = run.frame(at: sending) }
            if !done, let last = lastSendAt[lamp] {
                let age = sending.timeIntervalSince(last)   // negative: the clock was set back, don't wait for it
                if age >= 0, age < max(caps.minimumCommandInterval, 0.05) { continue }
            }
            // Safety: the room must never flash. A held frame stays on its track and goes out a moment later.
            if !flashGuard.permits(state, lamp: lamp, at: sending, pass: now) { continue }

            let change = Conductor.diff(from: needsFullFrame.contains(lamp) ? nil : sent[lamp], to: state, final: done)
            if !change.isEmpty {
                do {
                    try await driver.apply(change, to: lamp)
                    let arrived = max(sending, time.now())
                    let result = Conductor.merge(sent[lamp], change, state)
                    sent[lamp] = result
                    flashGuard.record(result, lamp: lamp, at: arrived, pass: now)
                    needsFullFrame.remove(lamp)
                    lastSendAt[lamp] = sending
                    online[lamp] = true
                    retryAfter[lamp] = nil
                } catch {
                    online[lamp] = false
                    retryAfter[lamp] = max(sending, time.now()).addingTimeInterval(tuning.retryBackoff)
                    continue // keep the track; retry later
                }
            }
            // only the track that was sent: a blink or a new target may have replaced it while we were sending
            if done, tracks[lamp]?.id == track.id { tracks[lamp] = nil }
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
        guard now.timeIntervalSince(lastReconcile) >= tuning.reconcileInterval else { return }
        if !tracks.isEmpty {
            // While something moves there is nothing stable to compare with. Send complete frames now and then
            // instead, so a lost "power on" can't leave a lamp dark for as long as the motion runs.
            let moving = tracks.filter { $0.value.follow != nil }.map(\.key)
            if !moving.isEmpty {
                needsFullFrame.formUnion(moving)
                lastReconcile = now
            }
            return
        }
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
                         target: wanted[l.id], online: online[l.id] ?? false, fading: tracks[l.id] != nil,
                         base: requested[l.id].map { setting(of: $0, at: facts.now) })
        }
        var snapshot = Snapshot(reason: d?.reason ?? "Starting…", source: d?.source ?? .base,
                                activeRuleIDs: d?.activeRuleIDs ?? [], daylight: d?.daylight ?? .neutral,
                                paused: engine.isPaused(at: facts.now), facts: facts, lamps: lamps,
                                overrideNames: engine.overrides.map(\.name))
        snapshot.scene = d?.scene
        // The scene's motion, also while its lamps are switched off. A finished one-shot is a still light.
        if let d, let motion = d.scene?.motion, !motion.isFinished(elapsed: facts.now.timeIntervalSince(d.motionEpoch)) {
            snapshot.motion = motion
            snapshot.motionEpoch = d.motionEpoch
        }
        snapshot.keepMode = config.keepMode
        snapshot.memory = engine.memory
        snapshot.takeoverRuleID = engine.takeoverRuleID
        observer(snapshot)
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
