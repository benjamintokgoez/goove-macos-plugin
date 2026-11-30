import XCTest
@testable import LumenCore

final class ManualTime: TimeSource, @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ d: Date) { t = d }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return t }
    func set(_ d: Date) { lock.lock(); t = d; lock.unlock() }
}

actor FakeDriver: LampDriver {
    nonisolated let capabilities: DriverCapabilities
    private(set) var states: [LampID: LampState]
    private(set) var log: [(lamp: LampID, change: LampChange)] = []
    private var failing: Set<LampID> = []
    private var losing: [LampID: Int] = [:]
    private var onDelay: UInt64 = 0

    init(_ initial: [LampID: LampState], caps: DriverCapabilities = .init(minimumCommandInterval: 0, supportsFades: true)) {
        states = initial; capabilities = caps
    }
    func setFailing(_ ids: Set<LampID>) { failing = ids }
    /// The next `n` commands to this lamp vanish without an error, like dropped UDP datagrams.
    func loseNext(_ n: Int, for lamp: LampID) { losing[lamp] = n }
    /// Commands other than "off" arrive this late.
    func delayOnCommands(nanoseconds: UInt64) { onDelay = nanoseconds }
    func externalSet(_ lamp: LampID, _ s: LampState) { states[lamp] = s }

    func apply(_ change: LampChange, to lamp: LampID) async throws {
        if failing.contains(lamp) { throw DriverError.unreachable(lamp) }
        if onDelay > 0, change.power != false { try await Task.sleep(nanoseconds: onDelay) }
        log.append((lamp, change))
        if let n = losing[lamp], n > 0 { losing[lamp] = n - 1; return }
        var s = states[lamp] ?? .off
        if let p = change.power { s.on = p }
        if let b = change.brightness { s.brightness = Double(b) }
        if let c = change.color { s.color = c }
        states[lamp] = s
    }
    func fetchState(of lamp: LampID) async throws -> LampState {
        if failing.contains(lamp) { throw DriverError.unreachable(lamp) }
        return states[lamp] ?? .off
    }
    func changes(for lamp: LampID) -> [LampChange] { log.filter { $0.lamp == lamp }.map(\.change) }
    func state(_ lamp: LampID) -> LampState? { states[lamp] }
}

final class Box<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }

final class ConductorTests: XCTestCase {
    let lamps = [LampConfig(id: "A", name: "Left"), LampConfig(id: "B", name: "Right")]
    var cfg: Config { Defaults.starter(lamps: lamps) }

    func make(at start: Date, initial: [LampID: LampState],
              caps: DriverCapabilities = .init(minimumCommandInterval: 0, supportsFades: true))
        -> (Conductor, FakeDriver, ManualTime) {
        let drv = FakeDriver(initial, caps: caps)
        let time = ManualTime(start)
        return (Conductor(config: cfg, driver: drv, time: time, env: testEnv()), drv, time)
    }

    /// Advance the clock in `dt` steps and tick the conductor each time.
    func run(_ c: Conductor, _ time: ManualTime, from: Date, seconds: Double, dt: Double = 0.25) async {
        var t = 0.0
        while t <= seconds + 1e-9 {
            let now = from.addingTimeInterval(t)
            time.set(now)
            await c.step(now: now)
            t += dt
        }
    }

    func assertState(_ s: LampState?, on: Bool, brightness: Double, kelvin: Int? = nil,
                     file: StaticString = #filePath, line: UInt = #line) {
        guard let s else { return XCTFail("no state", file: file, line: line) }
        XCTAssertEqual(s.on, on, file: file, line: line)
        XCTAssertEqual(s.brightness, brightness, accuracy: 1.01, file: file, line: line)
        if let kelvin, case .kelvin(let k) = s.color { XCTAssertEqual(Double(k), Double(kelvin), accuracy: 30, file: file, line: line) }
        else if kelvin != nil { XCTFail("expected kelvin colour, got \(s.color)", file: file, line: line) }
    }

    // MARK: All lamps off / on

    func testSetAllPowerBringsEachLampBackAsItWas() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: ["A": .off, "B": .off])
        await c.adjustManual(lamp: "A", brightness: 80, color: .kelvin(4000))
        await c.adjustManual(lamp: "B", brightness: 20, color: .kelvin(2700))
        await run(c, time, from: t0, seconds: 3)

        await c.setAllPower(false)
        await run(c, time, from: t0.addingTimeInterval(4), seconds: 3)
        var a = await d.state("A"), b = await d.state("B")
        XCTAssertEqual(a?.on, false)
        XCTAssertEqual(b?.on, false)

        await c.setAllPower(true)
        await run(c, time, from: t0.addingTimeInterval(8), seconds: 3)
        a = await d.state("A"); b = await d.state("B")
        assertState(a, on: true, brightness: 80, kelvin: 4000)
        assertState(b, on: true, brightness: 20, kelvin: 2700)
    }

    func testSetAllPowerAtNightIsBrightEnoughToSee() async {
        let t0 = mon(2)
        let (c, d, time) = make(at: t0, initial: ["A": .off, "B": .off])
        await c.syncFromLamps()
        await run(c, time, from: t0, seconds: 1)

        await c.setAllPower(true)
        await run(c, time, from: t0.addingTimeInterval(2), seconds: 3)
        for lamp in ["A", "B"] {
            let state = await d.state(lamp)
            assertState(state, on: true, brightness: 30, kelvin: 2000)
        }
    }

    func testLampsTurnedOffStayOffAfterACall() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: ["A": lit, "B": lit])
        await c.syncFromLamps()
        await c.setAllPower(false)
        await run(c, time, from: t0, seconds: 3)

        await c.update { $0.cameraActive = true }
        await run(c, time, from: t0.addingTimeInterval(4), seconds: 3)
        var a = await d.state("A")
        XCTAssertEqual(a?.on, true, "the call automation still takes over")

        await c.update { $0.cameraActive = false }
        await run(c, time, from: t0.addingTimeInterval(8), seconds: 20)
        a = await d.state("A")
        XCTAssertEqual(a?.on, false)
    }

    // MARK: Shutting down (the app is quitting)

    let lit = LampState(on: true, brightness: 80, color: .kelvin(4000))

    func testShutDownSwitchesAllLampsOffEvenWhilePaused() async {
        let t0 = mon(14)
        let (c, d, _) = make(at: t0, initial: ["A": lit, "B": lit])
        await c.pause(forSeconds: nil)
        await c.shutDown()
        for id in ["A", "B"] {
            let on = await d.state(id)?.on
            XCTAssertEqual(on, false, id)
        }
    }

    func testNothingTurnsLampsBackOnAfterShutDown() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: ["A": lit, "B": lit])
        await c.step(now: t0)
        await c.shutDown()
        let sentByShutDown = await d.log.count

        await c.adjustManual(lamp: nil, power: .on, brightness: 100)
        await c.identify()
        // long enough for drift correction, which would normally restore the wanted state
        await run(c, time, from: t0.addingTimeInterval(1), seconds: 60, dt: 1)

        let count = await d.log.count
        XCTAssertEqual(count, sentByShutDown)
        let on = await d.state("A")?.on
        XCTAssertEqual(on, false)
    }

    func testShutDownResendsWhenTheOffCommandIsLost() async {
        let t0 = mon(14)
        let (c, d, _) = make(at: t0, initial: ["A": lit, "B": lit])
        await d.loseNext(2, for: "A")
        await c.shutDown()
        let on = await d.state("A")?.on
        XCTAssertEqual(on, false)
    }

    func testShutDownIsNotHeldUpByAnUnreachableLamp() async {
        let t0 = mon(14)
        let (c, d, _) = make(at: t0, initial: ["A": lit, "B": lit])
        await d.setFailing(["A"])
        await c.shutDown()   // must return
        let on = await d.state("B")?.on
        XCTAssertEqual(on, false)
    }

    func testShutDownHasTheLastWordOverAFrameStillOnItsWay() async throws {
        let t0 = mon(14)
        let (c, d, _) = make(at: t0, initial: [:])
        await d.delayOnCommands(nanoseconds: 150_000_000)
        let inFlight = Task { await c.step(now: t0) }   // switches both lamps on, slowly
        try await Task.sleep(nanoseconds: 40_000_000)
        await c.shutDown()
        await inFlight.value
        for id in ["A", "B"] {
            let on = await d.state(id)?.on
            XCTAssertEqual(on, false, id)
        }
    }

    func testFirstStepJumpsToDaylightWhenLampStateUnknown() async {
        let t0 = mon(14)
        let (c, d, _) = make(at: t0, initial: [:])
        await c.step(now: t0)
        let sample = CircadianCurve.standard.sample(at: t0, env: testEnv())
        for id in ["A", "B"] {
            assertState(await d.state(id), on: true, brightness: sample.brightness, kelvin: Int(sample.kelvin))
        }
        let first = await d.changes(for: "A").first
        XCTAssertEqual(first?.power, true)
    }

    func testFadeFromKnownStateTakesTime() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: ["A": LampState(on: true, brightness: 40, color: .kelvin(3000)),
                                                  "B": LampState(on: true, brightness: 40, color: .kelvin(3000))])
        await c.syncFromLamps()
        time.set(t0); await c.step(now: t0)
        // default release/base fade is 4 s: after 2 s we should be between
        await run(c, time, from: t0, seconds: 2)
        let day = CircadianCurve.standard.sample(at: t0, env: testEnv())
        let mid = await d.state("A")!
        XCTAssertGreaterThan(mid.brightness, 41); XCTAssertLessThan(mid.brightness, day.brightness - 1)
        await run(c, time, from: t0, seconds: 5)
        assertState(await d.state("A"), on: true, brightness: day.brightness)
    }

    func testCallSceneAppliesAndFadesBack() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: [:])
        await c.step(now: t0)

        let t1 = t0.addingTimeInterval(60)
        time.set(t1)
        await c.update { $0.cameraActive = true }
        await run(c, time, from: t1, seconds: 2.5)
        for id in ["A", "B"] { assertState(await d.state(id), on: true, brightness: 90, kelvin: 5000) }

        // camera off → 8 s linger → 4 s release fade back to daylight
        let t2 = t1.addingTimeInterval(10)
        time.set(t2)
        await c.update { $0.cameraActive = false }
        await run(c, time, from: t2, seconds: 20)
        let day = CircadianCurve.standard.sample(at: t2.addingTimeInterval(20), env: testEnv())
        assertState(await d.state("A"), on: true, brightness: day.brightness, kelvin: Int(day.kelvin))
    }

    func testTurningOnFromOffStartsDark() async {
        let t0 = mon(23, 50)                       // daylight curve is dark → lamps off
        let (c, d, time) = make(at: t0, initial: ["A": .off, "B": .off])
        await c.syncFromLamps()
        await c.step(now: t0)
        let idle = await d.changes(for: "A")
        XCTAssertTrue(idle.isEmpty, "already off and curve says off → no traffic")

        let t1 = t0.addingTimeInterval(30)
        time.set(t1)
        await c.update { $0.cameraActive = true }
        await run(c, time, from: t1, seconds: 2.5)
        let ch = await d.changes(for: "A")
        XCTAssertEqual(ch.first?.power, true)
        XCTAssertLessThan(ch.first?.brightness ?? 100, 50, "ramp starts dark, not at the old brightness")
        assertState(await d.state("A"), on: true, brightness: 90, kelvin: 5000)
    }

    func testTurningOffParksAtOnePercent() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: [:])
        await c.step(now: t0)
        let off = Defaults.starter().scene("off")!
        let t1 = t0.addingTimeInterval(5)
        time.set(t1)
        await c.activate(scene: off, transition: Fade(seconds: 1))
        await run(c, time, from: t1, seconds: 2)
        let s = await d.state("A")!
        XCTAssertFalse(s.on); XCTAssertEqual(s.brightness, 1)
        // brightness must have reached 1 *before/with* the power-off, never the other way round
        let ch = await d.changes(for: "A")
        let offIdx = ch.firstIndex { $0.power == false }!
        XCTAssertTrue(ch[offIdx].brightness == 1 || ch[..<offIdx].contains { $0.brightness == 1 })
    }

    func testDriftIsCorrectedByReconcile() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: [:])
        await c.step(now: t0)
        await run(c, time, from: t0, seconds: 1)
        let good = await d.state("A")!
        // someone changes the lamp in the Govee app
        await d.externalSet("A", LampState(on: true, brightness: 15, color: .kelvin(2200)))
        await run(c, time, from: t0.addingTimeInterval(30), seconds: 1)
        let fixed = await d.state("A")!
        XCTAssertEqual(fixed.brightness, good.brightness, accuracy: 1.01)
        XCTAssertEqual(fixed.color, good.color)
    }

    func testOfflineLampKeepsOthersWorkingAndRecovers() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: [:])
        let sample = CircadianCurve.standard.sample(at: t0, env: testEnv())
        let snap = Box<Snapshot?>(nil)
        await c.setObserver { snap.value = $0 }
        await c.step(now: t0)
        await d.setFailing(["B"])
        let t1 = t0.addingTimeInterval(60)
        time.set(t1)
        await c.update { $0.cameraActive = true }
        await run(c, time, from: t1, seconds: 3)
        assertState(await d.state("A"), on: true, brightness: 90, kelvin: 5000)
        assertState(await d.state("B"), on: true, brightness: sample.brightness)   // stuck at the old look
        XCTAssertEqual(snap.value?.lamps.first { $0.id == "B" }?.online, false)
        XCTAssertEqual(snap.value?.lamps.first { $0.id == "A" }?.online, true)

        await d.setFailing([])
        await run(c, time, from: t1.addingTimeInterval(5), seconds: 3)
        assertState(await d.state("B"), on: true, brightness: 90, kelvin: 5000)
        XCTAssertEqual(snap.value?.lamps.first { $0.id == "B" }?.online, true)
    }

    func testPausedSendsNothing() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: [:])
        await c.step(now: t0)
        let before = await d.log.count
        await c.pause(forSeconds: nil)
        time.set(t0.addingTimeInterval(5))
        await c.update { $0.cameraActive = true }
        await run(c, time, from: t0.addingTimeInterval(5), seconds: 3)
        let after = await d.log.count
        XCTAssertEqual(after, before)
        await c.resume()
        await run(c, time, from: t0.addingTimeInterval(10), seconds: 3)
        assertState(await d.state("A"), on: true, brightness: 90, kelvin: 5000)
    }

    func testManualAdjustTouchesOnlyThatLamp() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: [:])
        await c.step(now: t0)
        let b = await d.state("B")!
        time.set(t0.addingTimeInterval(5))
        await c.adjustManual(lamp: "A", brightness: 30, color: .kelvin(3300))
        await run(c, time, from: t0.addingTimeInterval(5), seconds: 3)
        assertState(await d.state("A"), on: true, brightness: 30, kelvin: 3300)
        let bAfter = await d.state("B")
        XCTAssertEqual(bAfter, b)
        // linked edit → both
        await c.adjustManual(lamp: nil, brightness: 55)
        await run(c, time, from: t0.addingTimeInterval(10), seconds: 3)
        assertState(await d.state("A"), on: true, brightness: 55)
        assertState(await d.state("B"), on: true, brightness: 55)
    }

    func testDriverWithoutFadesJumps() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: ["A": LampState(on: true, brightness: 40, color: .kelvin(3000)),
                                                  "B": LampState(on: true, brightness: 40, color: .kelvin(3000))],
                                caps: .init(minimumCommandInterval: 7, supportsFades: false))
        await c.syncFromLamps()
        time.set(t0)
        await c.step(now: t0)
        let day = CircadianCurve.standard.sample(at: t0, env: testEnv())
        assertState(await d.state("A"), on: true, brightness: day.brightness)   // immediately at target, no intermediate frames
        let n = await d.changes(for: "A").count
        XCTAssertLessThanOrEqual(n, 2)
    }

    func testIdentifyPulsesAndRestores() async {
        let t0 = mon(14)
        let (c, d, time) = make(at: t0, initial: [:])
        await c.step(now: t0)
        let before = await d.state("A")!
        time.set(t0.addingTimeInterval(1))
        await c.identify(["A"])
        await run(c, time, from: t0.addingTimeInterval(1), seconds: 5, dt: 0.1)
        let ch = await d.changes(for: "A")
        XCTAssertTrue(ch.compactMap(\.brightness).contains { $0 < 30 }, "dips")
        let restored = await d.state("A")!
        XCTAssertEqual(restored.brightness, before.brightness, accuracy: 1.01)
    }

    // MARK: pure helpers

    func testDiffHelper() {
        let on90 = LampState(on: true, brightness: 90, color: .kelvin(5000))
        let off = LampState(on: false, brightness: 1, color: .kelvin(5000))
        // off → on: everything
        XCTAssertEqual(Conductor.diff(from: off, to: on90, final: false), LampChange(power: true, brightness: 90, color: .kelvin(5000)))
        // on → off: park at 1 %, then power off (color not resent)
        XCTAssertEqual(Conductor.diff(from: on90, to: off, final: true), LampChange(power: false, brightness: 1))
        // off → off: nothing, even if stale brightness differs
        XCTAssertTrue(Conductor.diff(from: off, to: LampState(on: false, brightness: 80, color: .kelvin(2000)), final: true).isEmpty)
        // mid-fade: tiny kelvin step suppressed, final sends exact
        let nudged = LampState(on: true, brightness: 90, color: .kelvin(5010))
        XCTAssertTrue(Conductor.diff(from: on90, to: nudged, final: false).isEmpty)
        XCTAssertEqual(Conductor.diff(from: on90, to: nudged, final: true), LampChange(color: .kelvin(5010)))
        // unknown lamp: send everything
        XCTAssertEqual(Conductor.diff(from: nil, to: on90, final: true), LampChange(power: true, brightness: 90, color: .kelvin(5000)))
    }

    func testTrackInterpolation() {
        let a = LampState(on: true, brightness: 10, color: .kelvin(2000))
        let b = LampState(on: true, brightness: 90, color: .kelvin(6500))
        let t0 = mon(12)
        let tr = Track(from: a, segments: [.init(to: b, duration: 10, easing: .linear)], start: t0)
        XCTAssertEqual(tr.state(at: t0).state, a)
        XCTAssertEqual(tr.state(at: t0.addingTimeInterval(5)).state.brightness, 50, accuracy: 0.001)
        XCTAssertTrue(tr.state(at: t0.addingTimeInterval(10)).done)
        XCTAssertEqual(tr.state(at: t0.addingTimeInterval(99)).state, b)
        // power-up: starts at 1 %, uses destination colour from the beginning
        let up = Interp.state(from: .off, to: b, 0.5)
        XCTAssertTrue(up.on); XCTAssertEqual(up.color, .kelvin(6500)); XCTAssertEqual(up.brightness, 45.5, accuracy: 0.01)
        // power-down: stays on at the last frame before t==1
        let down = Interp.state(from: b, to: .off, 0.99)
        XCTAssertTrue(down.on); XCTAssertLessThan(down.brightness, 3)
    }
}
