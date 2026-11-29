import XCTest
@testable import LumenCore

/// Lights on when Lumen starts (`StartupSettings`).
final class StartupTests: XCTestCase {
    /// 02:00: the daylight curve says "dark".
    let night = mon(2)

    func started(at t: Date, _ change: (inout StartupSettings) -> Void = { _ in }) -> Engine {
        var c = Defaults.starter()
        change(&c.startupSettings)
        var e = makeEngine(c)
        e.beginStartup(at: t)
        return e
    }

    /// What the decision would show on a lamp that is currently off.
    func shown(_ d: Decision) -> LampState? { d.scene?.resolve(for: "A", current: .off, daylight: d.daylight) }

    func testWithoutStartupTheCurveKeepsLampsDarkAtNight() {
        var e = makeEngine()
        XCTAssertEqual(shown(e.evaluate(facts(night)))?.on, false)
    }

    func testStartAtNightTurnsLampsOnWarmAtTheMinimumBrightness() {
        var e = started(at: night)
        let d = e.evaluate(facts(night))
        XCTAssertEqual(d.source, .startup)
        XCTAssertEqual(shown(d), LampState(on: true, brightness: 30, color: .kelvin(2000)))
        XCTAssertEqual(d.reason, "Start-up: Daylight until 03:00")
    }

    func testStartByDayLooksLikeNormalDaylight() {
        var e = started(at: mon(14))
        var plain = makeEngine()
        XCTAssertEqual(shown(e.evaluate(facts(mon(14)))), shown(plain.evaluate(facts(mon(14)))))
    }

    func testWindowRunsOutAndStaysClosed() {
        var e = started(at: night)
        _ = e.evaluate(facts(night))
        XCTAssertEqual(e.evaluate(facts(mon(2, 59))).source, .startup)
        let after = e.evaluate(facts(mon(3)))
        XCTAssertEqual(after.source, .base)
        XCTAssertTrue(after.winnerChanged)
        XCTAssertEqual(shown(after)?.on, false)

        var longer = e.config
        longer.startupSettings.minutes = 600
        e.update(config: longer)
        XCTAssertEqual(e.evaluate(facts(mon(3, 1))).source, .base, "a later settings change must not relight the lamps")
    }

    func testZeroMinutesHasNoTimeLimit() {
        var e = started(at: night) { $0.minutes = 0 }
        XCTAssertEqual(e.evaluate(facts(mon(4, 30))).source, .startup)
        XCTAssertEqual(e.evaluate(facts(mon(4, 31))).reason, "Start-up: Daylight")
    }

    func testRulesStillWinAndStartupReturnsAfterThem() {
        var e = started(at: night)
        _ = e.evaluate(facts(night))
        XCTAssertEqual(e.evaluate(facts(mon(2, 5), camera: true)).source, .rule(id: "call"))
        _ = e.evaluate(facts(mon(2, 10)))   // camera off: the call rule lingers for 8 s
        let back = e.evaluate(facts(mon(2, 10, 20)))
        XCTAssertEqual(back.source, .startup)
        XCTAssertEqual(back.transition.seconds, 4, "uses the call rule's release fade")
    }

    func testWakeUpBoostIsNotSuppressed() {
        var e = started(at: mon(7))
        XCTAssertEqual(e.evaluate(facts(mon(7))).source, .rule(id: "wake"))
    }

    func testManualChoiceEndsStartupForGood() {
        let off = Defaults.starter().scene("off")!
        var e = started(at: night)
        _ = e.evaluate(facts(night))
        e.addOverride(Override(id: "manual", name: "Off", scene: off, createdAt: mon(2, 1)))
        XCTAssertEqual(e.evaluate(facts(mon(2, 1))).source, .override(id: "manual"))
        // going away changes the context, which drops the manual choice: the lamps must not come back on
        let away = e.evaluate(facts(mon(2, 2), locked: true))
        XCTAssertEqual(away.source, .rule(id: "away"))
        XCTAssertEqual(e.evaluate(facts(mon(2, 3))).source, .base)
    }

    func testPauseAndBackToAutomaticEndStartup() {
        var paused = started(at: night)
        paused.pause(until: mon(2, 10))
        XCTAssertEqual(paused.evaluate(facts(mon(2, 11))).source, .base)

        var cleared = started(at: night)
        cleared.clearOverrides()
        XCTAssertEqual(cleared.evaluate(facts(night)).source, .base)
    }

    func testTurnedOffFollowsTheAutomations() {
        var e = started(at: night) { $0.turnOn = false }
        let d = e.evaluate(facts(night))
        XCTAssertEqual(d.source, .base)
        XCTAssertEqual(shown(d)?.on, false)
    }

    func testChosenSceneIsUsedAndADeletedOneFallsBackToDaylight() {
        var e = started(at: night) { $0.sceneID = "relax" }
        XCTAssertEqual(shown(e.evaluate(facts(night))), LampState(on: true, brightness: 40, color: .kelvin(2700)))

        var gone = started(at: night) { $0.sceneID = "no-such-scene" }
        XCTAssertEqual(gone.evaluate(facts(night)).scene?.id, "base")
        XCTAssertEqual(gone.config.validate(), ["start-up uses unknown scene 'no-such-scene'"])
    }

    func testOlderAndPartialConfigFilesStillLoad() throws {
        var old = Defaults.starter()
        old.startup = nil
        let data = try ConfigStore.encoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("\"startup\""))
        let loaded = try ConfigStore.decoder().decode(Config.self, from: data)
        XCTAssertEqual(loaded.startupSettings, StartupSettings(), "no key → lights on with the defaults")

        let partial = try ConfigStore.decoder().decode(StartupSettings.self, from: Data(#"{"turnOn": false}"#.utf8))
        XCTAssertEqual(partial, StartupSettings(turnOn: false))

        var custom = Defaults.starter()
        custom.startupSettings = StartupSettings(sceneID: "relax", minutes: 0, minimumBrightness: 55)
        let back = try ConfigStore.decoder().decode(Config.self, from: ConfigStore.encoder().encode(custom))
        XCTAssertEqual(back, custom)
    }

    /// A conductor that has just started at night, with one lamp that is off.
    func startedConductor(minutes: Double = 0) async -> (Conductor, FakeDriver, ManualTime) {
        var config = Defaults.starter(lamps: [LampConfig(id: "A", name: "Left")])
        config.startupSettings.minutes = minutes
        let driver = FakeDriver(["A": .off])
        let time = ManualTime(night)
        let c = Conductor(config: config, driver: driver, time: time, env: testEnv())
        await c.syncFromLamps()
        await c.beginStartup()
        return (c, driver, time)
    }

    /// Move the clock and tick, then again once any fade is over.
    func settle(_ c: Conductor, _ time: ManualTime, at t: Date) async {
        for now in [t, t.addingTimeInterval(10)] {
            time.set(now)
            await c.step(now: now)
        }
    }

    func testSleepEndsStartupSoWakingDoesNotRelightTheLamps() async {
        let (c, driver, time) = await startedConductor()   // no time limit: only sleep can end it here
        await settle(c, time, at: night)
        let lit = await driver.state("A")?.on
        XCTAssertEqual(lit, true)

        time.set(mon(2, 5))
        await c.update { $0.systemAsleep = true }
        await settle(c, time, at: mon(2, 5))
        time.set(mon(2, 20))
        await c.update { $0.systemAsleep = false }
        await settle(c, time, at: mon(2, 20))

        let afterWake = await driver.state("A")?.on
        XCTAssertEqual(afterWake, false)
        let source = await c.currentDecision()?.source
        XCTAssertEqual(source, .base)
    }

    func testSleepIsNotMissedWhileALampCommandIsStillOnItsWay() async throws {
        let (c, driver, time) = await startedConductor()
        await driver.delayOnCommands(nanoseconds: 150_000_000)
        let busy = Task { await c.step(now: night) }
        try await Task.sleep(nanoseconds: 40_000_000)
        // both arrive before the busy step gets to evaluate again
        await c.update { $0.systemAsleep = true }
        await c.update { $0.systemAsleep = false }
        await busy.value
        await driver.delayOnCommands(nanoseconds: 0)
        await settle(c, time, at: mon(2, 1))

        let source = await c.currentDecision()?.source
        XCTAssertEqual(source, .base)
        let on = await driver.state("A")?.on
        XCTAssertEqual(on, false)
    }

    func testConductorTurnsDarkLampsOnAtNightThenOffAgain() async {
        let lamps = [LampConfig(id: "A", name: "Left")]
        let driver = FakeDriver(["A": .off])
        let time = ManualTime(night)
        let c = Conductor(config: Defaults.starter(lamps: lamps), driver: driver, time: time, env: testEnv())
        await c.syncFromLamps()
        await c.beginStartup()

        func advance(to target: Date) async {
            time.set(target)
            await c.step(now: target)
        }
        await advance(to: night)
        await advance(to: night.addingTimeInterval(10))   // past the fade-in
        let lit = await driver.state("A")
        XCTAssertEqual(lit?.on, true)
        XCTAssertEqual(lit?.brightness ?? 0, 30, accuracy: 1)

        await advance(to: mon(3))
        await advance(to: mon(3).addingTimeInterval(10))
        let dark = await driver.state("A")?.on
        XCTAssertEqual(dark, false)
    }
}
