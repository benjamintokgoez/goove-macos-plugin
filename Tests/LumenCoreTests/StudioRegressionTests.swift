import XCTest
@testable import LumenCore

/// A lamp whose commands take (virtual) time to arrive.
actor LaggyDriver: LampDriver {
    nonisolated let capabilities = DriverCapabilities(minimumCommandInterval: 0, supportsFades: true)
    private let time: ManualTime
    private var seed: UInt64 = 7
    private var states: [LampID: LampState] = [:]
    private(set) var arrivals: [(lamp: LampID, at: Date, state: LampState)] = []

    init(time: ManualTime) { self.time = time }

    /// Deterministic "random": a quarter of the commands take 0.4–2.0 s.
    private func latency() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let roll = Double(seed >> 40) / Double(1 << 24)
        return roll < 0.25 ? 0.4 + roll * 6.4 : 0
    }

    func apply(_ change: LampChange, to lamp: LampID) async throws {
        time.set(time.now().addingTimeInterval(latency()))
        var s = states[lamp] ?? .off
        if let p = change.power { s.on = p }
        if let b = change.brightness { s.brightness = Double(b) }
        if let c = change.color { s.color = c }
        states[lamp] = s
        arrivals.append((lamp, time.now(), s))
    }

    func fetchState(of lamp: LampID) async throws -> LampState { states[lamp] ?? .off }
}

/// Times at which a brightness series changed direction by at least 10 % of full scale.
private struct LuminanceTurns {
    private var extreme: Double?
    private var rising: Bool?
    private(set) var times: [Date] = []

    mutating func see(_ level: Double, at time: Date) {
        guard let e = extreme else { extreme = level; return }
        if let r = rising, level != e, (level > e) == r { extreme = level; return }
        guard abs(level - e) >= 0.1 else { return }
        if rising != nil { times.append(time) }
        rising = level > e
        extreme = level
    }

    var busiestSecond: Int {
        times.map { start in times.filter { $0 >= start && $0.timeIntervalSince(start) < 0.999 }.count }.max() ?? 0
    }
}

/// Problems found while reviewing the Studio change, each pinned down.
final class StudioRegressionTests: XCTestCase {
    let lamps = [LampConfig(id: "A", name: "Left"), LampConfig(id: "B", name: "Right")]

    func make(memory: LookMemory = LookMemory()) -> (Conductor, FakeDriver, ManualTime) {
        let driver = FakeDriver([:])
        let time = ManualTime(mon(14))
        return (Conductor(config: Defaults.starter(lamps: lamps), driver: driver, time: time, env: testEnv(),
                          memory: memory), driver, time)
    }

    func run(_ c: Conductor, _ time: ManualTime, from: Double, seconds: Double) async {
        var t = from
        while t <= from + seconds + 1e-9 {
            let now = mon(14).addingTimeInterval(t)
            time.set(now)
            await c.step(now: now)
            t += 0.25
        }
    }

    func at(_ time: ManualTime, _ seconds: Double) { time.set(mon(14).addingTimeInterval(seconds)) }

    func library(_ id: String) -> LumenScene { SceneLibrary.all.first { $0.id == id }!.scene(for: lamps) }
    let relax = Defaults.starter().scene("relax")!
    let night = Defaults.starter().scene("night")!

    // MARK: a finished ramp

    func finishedWindDown(endsOff: Bool = true) async -> (Conductor, FakeDriver, ManualTime, Box<Snapshot?>) {
        let (c, d, time) = make()
        let snapshot = Box<Snapshot?>(nil)
        await c.setObserver { snapshot.value = $0 }
        await c.step(now: mon(14))
        var scene = library("wind-down")
        scene.motion?.period = 60
        scene.motion?.endsOff = endsOff
        at(time, 1)
        await c.activate(scene: scene)
        await run(c, time, from: 1, seconds: 70)
        return (c, d, time, snapshot)
    }

    func testAFinishedWindDownShowsAsOffAndStillInTheControls() async {
        let (_, d, _, snapshot) = await finishedWindDown()
        let on = await d.state("A")!.on
        XCTAssertFalse(on)
        XCTAssertEqual(snapshot.value?.lamps.first?.base?.on, false)
        XCTAssertNil(snapshot.value?.motion)
    }

    func testBrightnessWorksAfterAWindDown() async {
        let (c, d, time, _) = await finishedWindDown()
        at(time, 80)
        await c.adjustManual(lamp: nil, brightness: 80)
        await run(c, time, from: 80, seconds: 4)
        let a = await d.state("A")!
        XCTAssertEqual(a, LampState(on: true, brightness: 80, color: .kelvin(2000)))
    }

    func testPowerOnAfterAWindDownGivesAVisibleLight() async {
        let (c, d, time, _) = await finishedWindDown()
        at(time, 80)
        await c.adjustManual(lamp: nil, power: .on)
        await run(c, time, from: 80, seconds: 4)
        let a = await d.state("A")!
        XCTAssertTrue(a.on)
        XCTAssertEqual(a.brightness, 35, accuracy: 1, "the brightness it started from, not 1 %")
    }

    func testBrightnessWorksAfterARampThatStaysOn() async {
        let (c, d, time, _) = await finishedWindDown(endsOff: false)
        at(time, 80)
        await c.adjustManual(lamp: nil, brightness: 50)
        await run(c, time, from: 80, seconds: 4)
        let level = await d.state("A")!.brightness
        XCTAssertEqual(level, 50, accuracy: 1)
    }

    // MARK: motion edge cases

    func testAMovingSceneThatKeepsBrightnessDoesNotSinkAway() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: relax)
        await run(c, time, from: 1, seconds: 4)
        let scene = LumenScene(id: "k", name: "Keep", entries: [SceneEntry(.all, LampSetting(brightness: .keep, color: .keep))],
                               motion: Motion(style: .breathe, colors: [.kelvin(2700)], depth: 0.8))
        at(time, 6)
        await c.activate(scene: scene)
        var highest = 0.0
        await run(c, time, from: 6, seconds: 30)
        for i in 0..<40 {
            await run(c, time, from: 36 + Double(i) * 0.25, seconds: 0)
            highest = max(highest, await d.state("A")!.brightness)
        }
        XCTAssertEqual(highest, 40, accuracy: 2)
    }

    func testSwitchingAMovingLookOffAndOnKeepsTheMotion() async {
        let (c, d, time) = make()
        let snapshot = Box<Snapshot?>(nil)
        await c.setObserver { snapshot.value = $0 }
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: library("aurora"))
        await run(c, time, from: 1, seconds: 3)
        at(time, 5)
        await c.adjustManual(lamp: nil, power: .off)
        await run(c, time, from: 5, seconds: 3)
        XCTAssertNotNil(snapshot.value?.motion, "the editor must not lose the motion while the lamps are off")
        at(time, 9)
        await c.adjustManual(lamp: nil, power: .on)
        await run(c, time, from: 9, seconds: 3)
        let a = await d.state("A")!
        await run(c, time, from: 12, seconds: 9)
        let b = await d.state("A")!
        XCTAssertTrue(b.on)
        XCTAssertNotEqual(a.color, b.color)
    }

    func testALampAddedLaterFollowsTheDaylightLookUnderARememberedLook() async {
        let onlyA = LumenScene(id: "x", name: "Left only", entries: [SceneEntry(.lamp(id: "A"), .white(2700, 20))])
        let look = RememberedLook(name: "Left only", scene: onlyA, savedAt: mon(13), dayKey: "2026-06-22")
        let (c, d, time) = make(memory: LookMemory(kept: look, last: look))
        await run(c, time, from: 0, seconds: 3)
        let b = await d.state("B")
        XCTAssertEqual(b?.on, true)
        XCTAssertEqual(b?.brightness ?? 0, CircadianCurve.standard.sample(at: mon(14), env: testEnv()).brightness, accuracy: 2)
    }

    func testRemovingALampWhileItMovesDoesNotStopDriftCorrection() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: library("aurora"))
        await run(c, time, from: 1, seconds: 3)
        await c.reload(config: Defaults.starter(lamps: [lamps[0]]))
        at(time, 5)
        await c.activate(scene: relax)
        await run(c, time, from: 5, seconds: 5)
        await d.externalSet("A", .off)
        await run(c, time, from: 11, seconds: 45)
        let on = await d.state("A")!.on
        XCTAssertTrue(on)
    }

    // MARK: choices made while a command is still on its way

    func testEditingRightAfterChoosingKeepsTheChoice() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: night)
        await run(c, time, from: 1, seconds: 4)
        await d.delayOnCommands(nanoseconds: 150_000_000)
        at(time, 6)
        // instant, so a command really is on its way (a fade's first frame sends nothing)
        let busy = Task { await c.activate(scene: Defaults.starter().scene("work")!, transition: .instant) }
        try? await Task.sleep(nanoseconds: 40_000_000)
        await c.activate(scene: relax)                        // neither of these has reached a lamp yet …
        await c.adjustManual(lamp: nil, brightness: 20)       // … and this must edit Relax, not what came before
        await busy.value
        await d.delayOnCommands(nanoseconds: 0)
        await run(c, time, from: 6, seconds: 5)
        let a = await d.state("A")!
        XCTAssertEqual(a, LampState(on: true, brightness: 20, color: .kelvin(2700)))
    }

    func testABlinkRequestedWhileAFrameIsOnItsWayStillHappens() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        await d.delayOnCommands(nanoseconds: 150_000_000)
        at(time, 5)
        // instant: the one frame on its way is also the last frame of its track
        let busy = Task { await c.activate(scene: relax, transition: .instant) }
        try? await Task.sleep(nanoseconds: 40_000_000)
        await c.identify(["A"])
        await busy.value
        await d.delayOnCommands(nanoseconds: 0)
        let before = await d.changes(for: "A").count
        await run(c, time, from: 6, seconds: 6)
        let dips = await d.changes(for: "A").dropFirst(before).compactMap(\.brightness).contains { $0 < 30 }
        XCTAssertTrue(dips)
    }

    func testAChoiceMadeAsACallStartsIsOnlyForTheCall() {
        var e = Engine(config: Defaults.starter(), env: testEnv())
        _ = e.evaluate(facts(mon(14)))
        e.remember(relax, name: "Relax", motionEpoch: nil, at: mon(14), facts: facts(mon(14)))
        // the camera is on already, but the engine has not evaluated that yet
        e.remember(night, name: "Night", motionEpoch: nil, at: mon(14, 5), facts: facts(mon(14, 5), camera: true))
        XCTAssertEqual(e.memory.kept?.name, "Relax")
        XCTAssertEqual(e.memory.last?.name, "Night")
    }

    func testATriedSceneCannotBePickedUpByTheSwitchLater() {
        var config = Defaults.starter()
        config.keepMode = .off
        var e = Engine(config: config, env: testEnv())
        _ = e.evaluate(facts(mon(14)))
        e.addOverride(Override(id: "manual", name: "Night", scene: night, createdAt: mon(14), rememberable: false))
        _ = e.evaluate(facts(mon(14)))
        config.keepMode = .today
        e.update(config: config)
        XCTAssertNil(e.memory.kept)
    }

    func testMovingTheStartOfTheDayKeepsTodaysLook() {
        var e = Engine(config: Defaults.starter(), env: testEnv())
        _ = e.evaluate(facts(mon(14)))
        e.remember(relax, name: "Relax", motionEpoch: nil, at: mon(14))
        var config = e.config
        config.dayStartHour = 15
        e.update(config: config)
        XCTAssertEqual(e.evaluate(facts(mon(14, 1), locked: false)).source, .kept)
    }

    func testYourOwnSceneNeverTakesAStarterSceneID() {
        var config = Defaults.starter(lamps: lamps)
        config.scenes.removeAll { $0.id == "relax" }
        let id = config.uniqueID("Relax")
        XCTAssertEqual(id, "relax-2")
        config.scenes.append(LumenScene(id: id, name: "Relax", entries: [SceneEntry(.all, .white(2500, 33))]))
        config.restoreStarter()
        XCTAssertEqual(config.scene("relax-2")?.setting(for: "A"), .white(2500, 33))
    }

    // MARK: flash guard

    /// Slow commands must not make an earlier change look older than it is.
    func testSlowCommandsCannotSqueezeTurnsTogether() async {
        let time = ManualTime(mon(14))
        let driver = LaggyDriver(time: time)
        let c = Conductor(config: Defaults.starter(lamps: lamps), driver: driver, time: time, env: testEnv())
        await c.step(now: time.now())
        time.set(time.now().addingTimeInterval(10))
        for i in 0..<400 {
            time.set(time.now().addingTimeInterval(0.07))
            await c.adjustManual(lamp: [nil, "A", "B"][i % 3], brightness: i % 2 == 0 ? 100 : 5)
        }
        for lamp in ["A", "B"] {
            var extreme: Double?, rising: Bool?
            var turns: [Date] = []
            for arrival in await driver.arrivals where arrival.lamp == lamp {
                let level = arrival.state.on ? arrival.state.brightness : 0
                guard let e = extreme else { extreme = level; continue }
                if let r = rising, level != e, (level > e) == r { extreme = level; continue }
                guard abs(level - e) >= 12 else { continue }
                if rising != nil { turns.append(arrival.at) }
                rising = level > e
                extreme = level
            }
            let gaps = zip(turns, turns.dropFirst()).map { $1.timeIntervalSince($0) }
            XCTAssertGreaterThan(gaps.count, 10, "the lamp keeps following")
            XCTAssertGreaterThanOrEqual(gaps.min() ?? 0, 0.49, lamp)
        }
    }

    /// A loop of colours that never turns sharply, but whose brightness goes up and down four times a second.
    func testAColourLoopThatSwingsInBrightnessIsHeld() {
        let loop: [LampState] = (0..<6).map { i in
            let angle = Double(i) / 6 * 2 * .pi
            let (r, g, b) = (0.5 + 0.3 * sin(angle), 0.5 + 0.33 * cos(angle), 0.5 - 0.3 * sin(angle))
            return LampState(on: true, brightness: 100, color: .rgb(RGB(r: OKLab.fromLinear(r), g: OKLab.fromLinear(g),
                                                                       b: OKLab.fromLinear(b))))
        }
        var guardian = FlashGuard()
        var sent: [(Double, Double)] = []
        for i in 0..<240 {                                       // 24 frames a second for 10 s
            let t = Double(i) / 24, now = mon(12).addingTimeInterval(t)
            let s = loop[i % 6]
            guard guardian.permits(s, lamp: "A", at: now) else { continue }
            guardian.record(s, lamp: "A", at: now)
            let c = s.color.approxRGB
            sent.append((t, 0.2126 * OKLab.toLinear(c.r) + 0.7152 * OKLab.toLinear(c.g) + 0.0722 * OKLab.toLinear(c.b)))
        }
        var extreme = sent[0].1, rising: Bool?
        var turns: [Double] = []
        for (t, level) in sent {
            if let r = rising, level != extreme, (level > extreme) == r { extreme = level; continue }
            guard abs(level - extreme) >= 0.1 else { continue }
            if rising != nil { turns.append(t) }
            rising = level > extreme
            extreme = level
        }
        let busiest = turns.map { start in turns.filter { $0 >= start && $0 < start + 0.999 }.count }.max() ?? 0
        XCTAssertLessThanOrEqual(busiest, 2)
    }

    /// The promise itself: whatever happens, never three flashes a second. Random edits, scenes, motions, blinks,
    /// calls and pauses, with slow commands; judged only by when each lamp's brightness really changed.
    func testNothingRandomEverGetsNearThreeFlashesASecond() async {
        let colors: [LumenCore.ColorSpec] = [.kelvin(2000), .kelvin(6500), .rgb(RGB(r8: 255, g8: 0, b8: 0)),
                                   .rgb(RGB(r8: 0, g8: 255, b8: 0)), .rgb(RGB(r8: 0, g8: 0, b8: 255)),
                                   .rgb(RGB(r8: 255, g8: 255, b8: 0))]
        var worstSingle = 0, worstTogether = 0, measured = 0
        for seed in 1...12 {
            var state = UInt64(seed) &* 0x9E3779B97F4A7C15
            func roll(_ n: Int) -> Int {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Int((state >> 33) % UInt64(n))
            }
            let time = ManualTime(mon(14))
            let driver = LaggyDriver(time: time)
            let c = Conductor(config: Defaults.starter(lamps: lamps), driver: driver, time: time, env: testEnv())
            await c.step(now: time.now())
            for _ in 0..<500 {
                time.set(time.now().addingTimeInterval(Double(2 + roll(18)) / 100))
                let lamp: LampID? = [nil, "A", "B"][roll(3)]
                switch roll(12) {
                case 0, 1, 2: await c.adjustManual(lamp: lamp, brightness: [1, 5, 50, 100][roll(4)])
                case 3, 4: await c.adjustManual(lamp: lamp, color: colors[roll(colors.count)])
                case 5: await c.adjustManual(lamp: lamp, power: roll(2) == 0 ? .on : .off)
                case 6: await c.activate(scene: SceneLibrary.all[roll(SceneLibrary.all.count)].scene(for: lamps),
                                         transition: roll(2) == 0 ? .instant : Fade(seconds: 0.5), restartMotion: roll(2) == 0)
                case 7: await c.identify(lamp.map { [$0] })
                case 8: let on = roll(2) == 0; await c.update { $0.cameraActive = on }
                case 9: if roll(4) == 0 { await c.pause(forSeconds: nil) } else { await c.resume() }
                case 10: await c.backToAutomatic()
                default: await c.step(now: time.now())
                }
            }
            // relative luminance of what each lamp showed, in arrival order
            var level = ["A": 0.0, "B": 0.0]
            var single: [String: LuminanceTurns] = ["A": LuminanceTurns(), "B": LuminanceTurns()]
            var room = LuminanceTurns()
            for arrival in await driver.arrivals {
                let rgb = arrival.state.color.approxRGB
                let y = arrival.state.on ? arrival.state.brightness / 100
                    * (0.2126 * OKLab.toLinear(rgb.r) + 0.7152 * OKLab.toLinear(rgb.g) + 0.0722 * OKLab.toLinear(rgb.b)) : 0
                level[arrival.lamp] = y
                single[arrival.lamp]!.see(y, at: arrival.at)
                room.see(level["A"]! + level["B"]!, at: arrival.at)
            }
            measured += room.times.count
            worstSingle = max(worstSingle, single.values.map(\.busiestSecond).max()!)
            worstTogether = max(worstTogether, room.busiestSecond)
        }
        XCTAssertGreaterThan(measured, 200, "the stress run really does turn the lamps around")
        // three flashes are six changes of direction
        XCTAssertLessThanOrEqual(worstSingle, 2, "one lamp")
        XCTAssertLessThanOrEqual(worstTogether, 4, "both lamps' light added up")
        print("flash stress: \(measured) turns, worst second: one lamp \(worstSingle), both together \(worstTogether)")
    }

    func testSettingTheClockBackDoesNotFreezeTheLamps() {
        var guardian = FlashGuard()
        let up = LampState(on: true, brightness: 90, color: .kelvin(4000))
        let down = LampState(on: true, brightness: 10, color: .kelvin(4000))
        for (i, s) in [down, up, down].enumerated() { guardian.record(s, lamp: "A", at: mon(14, 0, i)) }
        XCTAssertFalse(guardian.permits(up, lamp: "A", at: mon(14, 0, 2).addingTimeInterval(0.1)))
        XCTAssertTrue(guardian.permits(up, lamp: "A", at: mon(13, 0, 0)))
    }
}
