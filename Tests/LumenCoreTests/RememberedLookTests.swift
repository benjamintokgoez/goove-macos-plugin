import XCTest
@testable import LumenCore

/// "Remember my look": a hand-made look is stored, automations take over, and it comes back.
final class RememberedLookTests: XCTestCase {
    let night = Defaults.starter().scene("night")!
    let relax = Defaults.starter().scene("relax")!

    func engine(_ mode: KeepMode = .today, memory: LookMemory = LookMemory()) -> Engine {
        var c = Defaults.starter()
        c.keepMode = mode
        return Engine(config: c, env: testEnv(), memory: memory)
    }

    /// What `Conductor.activate` does.
    func choose(_ e: inout Engine, _ scene: LumenScene, at t: Date) {
        e.clearOverrides()
        e.addOverride(Override(id: "manual", name: scene.name, scene: scene, createdAt: t))
        e.remember(scene, name: scene.name, motionEpoch: nil, at: t)
    }

    /// A call from 14:05 to 14:30 (the call rule lingers 8 s). Returns the decision afterwards.
    func call(_ e: inout Engine) -> Decision {
        XCTAssertEqual(e.evaluate(facts(mon(14, 5), camera: true)).source, .rule(id: "call"), "the webcam takes over")
        _ = e.evaluate(facts(mon(14, 30)))
        return e.evaluate(facts(mon(14, 31)))
    }

    func testTheLookComesBackAfterACall() {
        var e = engine(.today)
        _ = e.evaluate(facts(mon(14)))
        choose(&e, relax, at: mon(14))
        let after = call(&e)
        XCTAssertEqual(after.source, .kept)
        XCTAssertEqual(after.scene?.id, "relax")
        XCTAssertEqual(after.reason, "Your look: Relax (remembered for today)")
    }

    func testReturningUsesTheCallRulesFadeOut() {
        var e = engine()
        _ = e.evaluate(facts(mon(14)))
        choose(&e, relax, at: mon(14))
        _ = e.evaluate(facts(mon(14, 5), camera: true))
        _ = e.evaluate(facts(mon(14, 30)))
        let back = e.evaluate(facts(mon(14, 30, 20)))
        XCTAssertEqual(back.source, .kept)
        XCTAssertEqual(back.transition.seconds, 4)
        XCTAssertTrue(back.winnerChanged)
    }

    func testWithRememberOffTheCallEndsInDaylightButTheLookIsStillStored() {
        var e = engine(.off)
        _ = e.evaluate(facts(mon(14)))
        choose(&e, relax, at: mon(14))
        XCTAssertEqual(call(&e).source, .base)
        XCTAssertNil(e.memory.kept)
        XCTAssertEqual(e.memory.last?.name, "Relax", "can still be brought back by hand")
    }

    func testAChangeDuringACallIsOnlyForTheCall() {
        var e = engine()
        _ = e.evaluate(facts(mon(14)))
        choose(&e, relax, at: mon(14))
        XCTAssertEqual(e.evaluate(facts(mon(14, 5), camera: true)).takeoverRuleID, "call")
        choose(&e, night, at: mon(14, 6))
        XCTAssertEqual(e.evaluate(facts(mon(14, 7), camera: true)).scene?.id, "night", "applies at once")
        _ = e.evaluate(facts(mon(14, 30)))
        let after = e.evaluate(facts(mon(14, 31)))
        XCTAssertEqual(after.scene?.id, "relax", "the remembered look is untouched")
        XCTAssertEqual(e.memory.last?.name, "Night")
    }

    func testKeepThisReplacesTheRememberedLookEvenDuringACall() {
        var e = engine()
        _ = e.evaluate(facts(mon(14)))
        choose(&e, relax, at: mon(14))
        _ = e.evaluate(facts(mon(14, 5), camera: true))
        e.keep(night, name: "Night", motionEpoch: nil, at: mon(14, 6))
        _ = e.evaluate(facts(mon(14, 30)))
        XCTAssertEqual(e.evaluate(facts(mon(14, 31))).scene?.id, "night")
    }

    func testAClockOnlyAutomationDoesNotCountAsTakingOver() {
        var e = engine()
        XCTAssertEqual(e.evaluate(facts(mon(7))).source, .rule(id: "wake"))
        XCTAssertNil(e.takeoverRuleID)
        choose(&e, relax, at: mon(7, 1))
        XCTAssertEqual(e.evaluate(facts(mon(7, 2))).scene?.id, "relax")
        let afterBoost = e.evaluate(facts(mon(8)))
        XCTAssertEqual(afterBoost.source, .kept)
        XCTAssertEqual(afterBoost.scene?.id, "relax", "nothing changes when the wake-up boost runs out")
    }

    func testWhichAutomationsMakeAChoiceTemporary() {
        let window = Condition.timeWindow(from: .at(5), to: .at(11), weekdays: nil)
        XCTAssertFalse(Condition.all(of: [window, .sinceFirstActivityToday(lessThanMinutes: 45)]).isForTheMoment)
        XCTAssertFalse(Condition.always.isForTheMoment)
        XCTAssertFalse(Condition.any(of: [.screenLocked(true), .idle(atLeastSeconds: 600)]).isForTheMoment)
        XCTAssertFalse(Condition.camera(active: false).isForTheMoment, "'no call' is the normal state")
        XCTAssertFalse(Condition.focus(match: FocusMatch.none).isForTheMoment)
        XCTAssertTrue(Condition.all(of: [window, .camera(active: true)]).isForTheMoment)
        XCTAssertTrue(Condition.focus(match: .any).isForTheMoment)
        XCTAssertTrue(Condition.frontmostApp(bundleIDs: ["us.zoom.xos"]).isForTheMoment)
    }

    func testAChoiceMadeJustAsYouComeBackIsRemembered() {
        var e = engine()
        _ = e.evaluate(facts(mon(14)))
        choose(&e, relax, at: mon(14))
        XCTAssertEqual(e.evaluate(facts(mon(14, 20), idle: 900)).source, .rule(id: "away"))
        // you are back and click before the idle time has been re-read
        choose(&e, night, at: mon(14, 20, 1))
        _ = e.evaluate(facts(mon(14, 20, 2), idle: 900))
        XCTAssertEqual(e.evaluate(facts(mon(14, 20, 4))).scene?.id, "night")
        XCTAssertEqual(e.memory.kept?.name, "Night")
    }

    func testSteppingAwayAndBackBringsTheLookBack() {
        var e = engine()
        _ = e.evaluate(facts(mon(20)))
        choose(&e, relax, at: mon(20))
        XCTAssertEqual(e.evaluate(facts(mon(20, 30), locked: true)).source, .rule(id: "away"))
        XCTAssertEqual(e.evaluate(facts(mon(21))).scene?.id, "relax")
    }

    func testTodayForgetsAtTheStartOfTheNextDay() {
        var e = engine(.today)
        _ = e.evaluate(facts(mon(22)))
        choose(&e, relax, at: mon(22))
        _ = e.evaluate(facts(mon(22, 30), locked: true))
        XCTAssertEqual(e.evaluate(facts(mon(22, 31))).source, .kept)
        let nextNoon = date(2026, 6, 23, 12)
        XCTAssertEqual(e.evaluate(facts(nextNoon, locked: true)).source, .rule(id: "away"))
        XCTAssertEqual(e.evaluate(facts(nextNoon.addingTimeInterval(60))).source, .base)
        XCTAssertNil(e.memory.kept)
        XCTAssertNotNil(e.memory.last)
    }

    func testAlwaysSurvivesTheNextDay() {
        var e = engine(.always)
        _ = e.evaluate(facts(mon(22)))
        choose(&e, relax, at: mon(22))
        _ = e.evaluate(facts(mon(23), locked: true))
        XCTAssertEqual(e.evaluate(facts(date(2026, 6, 30, 12))).source, .kept)
    }

    func testItSurvivesARestartAndBeatsTheStartupLook() {
        var first = engine()
        _ = first.evaluate(facts(mon(14)))
        choose(&first, relax, at: mon(14))
        let stored = first.memory

        var second = engine(memory: stored)
        second.beginStartup(at: mon(15))
        let d = second.evaluate(facts(mon(15)))
        XCTAssertEqual(d.source, .kept)
        XCTAssertEqual(d.scene?.id, "relax")

        var nextDay = engine(memory: stored)
        nextDay.beginStartup(at: date(2026, 6, 23, 15))
        XCTAssertEqual(nextDay.evaluate(facts(date(2026, 6, 23, 15))).source, .startup, "yesterday's look is not brought back")
    }

    func testFlippingTheSwitchDoesNotChangeWhatIsShowing() {
        var e = engine(.today)
        _ = e.evaluate(facts(mon(14)))
        choose(&e, relax, at: mon(14))
        _ = e.evaluate(facts(mon(14, 1), locked: true))
        XCTAssertEqual(e.evaluate(facts(mon(14, 2))).source, .kept)

        var config = e.config
        config.keepMode = .off
        e.update(config: config)
        let off = e.evaluate(facts(mon(14, 3)))
        XCTAssertEqual(off.scene?.id, "relax", "still showing, now as an ordinary manual choice")
        XCTAssertNil(e.memory.kept)

        config.keepMode = .always
        e.update(config: config)
        XCTAssertEqual(e.memory.kept?.name, "Relax", "switching it on captures the current manual look")
    }

    func testSwitchingFromAlwaysToTodayStartsTodaysClock() {
        var e = engine(.always)
        _ = e.evaluate(facts(mon(14)))
        choose(&e, relax, at: mon(14))
        _ = e.evaluate(facts(date(2026, 6, 25, 14), locked: true))
        var config = e.config
        config.keepMode = .today
        e.update(config: config)
        XCTAssertEqual(e.evaluate(facts(date(2026, 6, 25, 14, 1))).source, .kept)
    }

    func testForgettingReturnsToTheDaylightCurve() {
        var e = engine()
        _ = e.evaluate(facts(mon(14)))
        choose(&e, relax, at: mon(14))
        e.forgetKeptLook()
        e.clearOverrides()
        XCTAssertEqual(e.evaluate(facts(mon(14, 1))).source, .base)
    }

    func testPauseHoldsAutomationButNotYourOwnHand() {
        var e = engine()
        _ = e.evaluate(facts(mon(14)))
        choose(&e, relax, at: mon(14))
        e.pause(until: mon(15))
        XCTAssertEqual(e.evaluate(facts(mon(14, 1))).source, .paused, "pausing leaves the lamps alone")
        choose(&e, night, at: mon(14, 2))
        // pause() came first, so this choice was made during the pause
        XCTAssertEqual(e.evaluate(facts(mon(14, 2))).scene?.id, "night")
        XCTAssertEqual(e.evaluate(facts(mon(14, 3), camera: true)).source, .paused, "automations still wait")
    }

    func testLooksAreWrittenToDiskAndReadBack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumen-looks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(directory: dir)
        XCTAssertNil(store.loadLookMemory())
        let look = RememberedLook(name: "Aurora", scene: SceneLibrary.moving[3].scene(for: [LampConfig(id: "A", name: "L")]),
                                  savedAt: mon(14), dayKey: "2026-06-22", motionEpoch: mon(13, 59))
        let memory = LookMemory(kept: look, last: look)
        store.save(lookMemory: memory)
        XCTAssertEqual(store.loadLookMemory(), memory)
    }
}

final class RememberedLookConductorTests: XCTestCase {
    let lamps = [LampConfig(id: "A", name: "Left"), LampConfig(id: "B", name: "Right")]

    func make(memory: LookMemory = LookMemory(), at start: Date = mon(14)) -> (Conductor, FakeDriver, ManualTime) {
        let driver = FakeDriver([:])
        let time = ManualTime(start)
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

    func movingScene(_ id: String) -> LumenScene { SceneLibrary.all.first { $0.id == id }!.scene(for: lamps) }

    func testAMovingLookMovesStopsForACallAndResumes() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: movingScene("aurora"))
        await run(c, time, from: 1, seconds: 5)
        let early = await d.state("A")!
        await run(c, time, from: 6, seconds: 12)
        let later = await d.state("A")!
        XCTAssertNotEqual(early.color, later.color, "it moves")
        let other = await d.state("B")!
        XCTAssertNotEqual(later.color, other.color, "the second lamp is offset")

        at(time, 20)
        await c.update { $0.cameraActive = true }
        await run(c, time, from: 20, seconds: 4)
        let onCall = await d.state("A")!
        XCTAssertEqual(onCall.color, .kelvin(5000))
        XCTAssertEqual(onCall.brightness, 90, accuracy: 1)
        let sentOnCall = await d.log.count
        await run(c, time, from: 24, seconds: 4)
        let stillOnCall = await d.log.count
        XCTAssertEqual(stillOnCall, sentOnCall, "nothing moves during the call")

        at(time, 30)
        await c.update { $0.cameraActive = false }
        await run(c, time, from: 30, seconds: 20)
        let back = await d.state("A")!
        await run(c, time, from: 50, seconds: 9)
        let moved = await d.state("A")!
        if case .rgb = back.color {} else { XCTFail("the drift is back, got \(back.color)") }
        XCTAssertNotEqual(back.color, moved.color)
    }

    func testBrightnessKeepsItMovingAndAColourMakesItStill() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: movingScene("aurora"))
        await run(c, time, from: 1, seconds: 4)

        at(time, 6)
        await c.adjustManual(lamp: nil, brightness: 20)
        await run(c, time, from: 6, seconds: 3)
        let a = await d.state("A")!
        await run(c, time, from: 9, seconds: 12)
        let b = await d.state("A")!
        XCTAssertEqual(b.brightness, 20, accuracy: 1)
        XCTAssertNotEqual(a.color, b.color)

        at(time, 22)
        await c.adjustManual(lamp: nil, color: .kelvin(3000))
        await run(c, time, from: 22, seconds: 3)
        let still = await d.log.count
        await run(c, time, from: 25, seconds: 5)
        let after = await d.log.count
        XCTAssertEqual(after, still)
        let final = await d.state("A")!
        XCTAssertEqual(final.color, .kelvin(3000))
    }

    func testQuickEditsToDifferentLampsDoNotUndoEachOther() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        await d.delayOnCommands(nanoseconds: 60_000_000)
        at(time, 5)
        let first = Task { await c.adjustManual(lamp: "A", brightness: 20) }
        try? await Task.sleep(nanoseconds: 20_000_000)
        await c.adjustManual(lamp: "B", brightness: 30)    // arrives while the first command is still on its way
        await first.value
        await d.delayOnCommands(nanoseconds: 0)
        await run(c, time, from: 5, seconds: 4)
        let a = await d.state("A")!, b = await d.state("B")!
        XCTAssertEqual(a.brightness, 20, accuracy: 1)
        XCTAssertEqual(b.brightness, 30, accuracy: 1)
    }

    func testBlinkingALampDoesNotEndTheMotion() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: movingScene("aurora"))
        await run(c, time, from: 1, seconds: 3)
        at(time, 5)
        await c.identify(["A"])
        await run(c, time, from: 5, seconds: 8)
        let a = await d.state("A")!
        await run(c, time, from: 13, seconds: 10)
        let b = await d.state("A")!
        XCTAssertNotEqual(a.color, b.color)
    }

    func testPauseFreezesAMotion() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: movingScene("aurora"))
        await run(c, time, from: 1, seconds: 3)
        at(time, 5)
        await c.pause(forSeconds: nil)
        let frozen = await d.log.count
        await run(c, time, from: 5, seconds: 10)
        let after = await d.log.count
        XCTAssertEqual(after, frozen)
        at(time, 16)
        await c.resume()
        await run(c, time, from: 16, seconds: 10)
        let resumed = await d.log.count
        XCTAssertGreaterThan(resumed, after)
    }

    func testWindDownFinishesOffAndStaysOff() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        var scene = movingScene("wind-down")
        scene.motion?.period = 60
        at(time, 1)
        await c.activate(scene: scene)
        await run(c, time, from: 1, seconds: 70)
        let end = await d.state("A")!
        XCTAssertFalse(end.on)
        let sent = await d.log.count
        await run(c, time, from: 71, seconds: 45)          // includes drift correction
        let later = await d.log.count
        XCTAssertEqual(later, sent)
    }

    func testALostPowerOnIsRepairedWhileMoving() async {
        let (c, d, time) = make()
        await d.externalSet("A", .off)
        await c.syncFromLamps()
        await d.loseNext(1, for: "A")
        await c.activate(scene: movingScene("aurora"))
        await run(c, time, from: 0, seconds: 45)
        let a = await d.state("A")!
        XCTAssertTrue(a.on)
    }

    func testARememberedLookIsShownAfterARestart() async {
        let (first, _, time) = make()
        await first.step(now: mon(14))
        at(time, 1)
        await first.activate(scene: Defaults.starter().scene("relax")!)
        let memory = await first.lookMemory()
        await first.shutDown()                                    // quitting switches the lamps off …
        let afterQuit = await first.lookMemory()
        XCTAssertEqual(afterQuit, memory, "… without replacing the look")

        let (second, d, time2) = make(memory: memory)
        await second.beginStartup()
        await second.step(now: mon(14))
        await run(second, time2, from: 0, seconds: 6)
        let a = await d.state("A")!
        XCTAssertEqual(a, LampState(on: true, brightness: 40, color: .kelvin(2700)))
    }

    func testPreviewsAndTimersAreNotRemembered() async {
        let (c, _, time) = make()
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: Defaults.starter().scene("relax")!)
        await c.activate(scene: Defaults.starter().scene("night")!, remember: false)
        await c.activate(scene: Defaults.starter().scene("work")!, forSeconds: 60, clearOnContextChange: false)
        let memory = await c.lookMemory()
        XCTAssertEqual(memory.kept?.name, "Relax")
        XCTAssertEqual(memory.last?.name, "Relax")
    }

    func testASceneThatKeepsValuesIsRememberedAsWhatYouSaw() async {
        let (c, _, time) = make()
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: Defaults.starter().scene("relax")!)
        let dimmer = LumenScene(id: "dimmer", name: "Dimmer",
                                entries: [SceneEntry(.all, LampSetting(brightness: .fixed(value: 12), color: .keep))])
        await c.activate(scene: dimmer)
        let kept = await c.lookMemory().kept!
        XCTAssertEqual(kept.scene.setting(for: "A"), LampSetting(brightness: .fixed(value: 12), color: .fixed(color: .kelvin(2700))))
    }

    func testBackToAutomaticForgetsAndRestoreBringsItBack() async {
        let (c, d, time) = make()
        await c.step(now: mon(14))
        at(time, 1)
        await c.activate(scene: Defaults.starter().scene("relax")!)
        await c.backToAutomatic()
        await run(c, time, from: 1, seconds: 8)
        let daylight = CircadianCurve.standard.sample(at: mon(14, 0, 9), env: testEnv())
        let auto = await d.state("A")!
        XCTAssertEqual(auto.brightness, daylight.brightness, accuracy: 1.5)
        at(time, 10)
        await c.restoreLastLook()
        await run(c, time, from: 10, seconds: 4)
        let restored = await d.state("A")!
        XCTAssertEqual(restored.brightness, 40, accuracy: 1)
    }
}

final class StudioLookTests: XCTestCase {
    let lamps = [LampConfig(id: "A", name: "Left"), LampConfig(id: "B", name: "Right")]

    func testMatchingLampsCollapseToOneEntryAndDifferingOnesDoNot() {
        var look = SceneLibrary.moments.first { $0.id == "relax" }!.look(for: lamps)
        XCTAssertEqual(look.scene(id: "x", name: "X", lamps: lamps).entries.map(\.target), [.all])
        look.apply(brightness: 70, to: .lamp(id: "B"))
        XCTAssertEqual(look.scene(id: "x", name: "X", lamps: lamps).entries.map(\.target), [.lamp(id: "A"), .lamp(id: "B")])
        XCTAssertEqual(look.state(for: .lamp(id: "A"), order: lamps).brightness, 35)
        XCTAssertEqual(look.state(for: .lamp(id: "B"), order: lamps).brightness, 70)
    }

    func testSceneRoundTripKeepsEverythingIncludingAnOffLamp() {
        var look = SceneLibrary.all.first { $0.id == "aurora" }!.look(for: lamps)
        look.apply(power: false, to: .lamp(id: "B"))
        let scene = look.scene(id: "x", name: "X", lamps: lamps)
        let back = StudioLook(scene: scene, lamps: lamps, current: [:], daylight: .neutral)
        XCTAssertEqual(back, look)
    }

    func testChoosingAColourEndsTheMotionButBrightnessDoesNot() {
        var look = SceneLibrary.all.first { $0.id == "ocean" }!.look(for: lamps)
        look.apply(brightness: 10, to: .all)
        XCTAssertNotNil(look.motion)
        look.apply(color: .kelvin(3000), to: .all)
        XCTAssertNil(look.motion)
    }

    func testRestoringTheStarterSetKeepsScenesYouSaved() {
        var config = Defaults.starter(lamps: lamps)
        config.scenes.append(SceneLibrary.moving[3].scene(for: lamps))
        config.scenes[0].name = "Renamed starter"
        config.rules.removeAll()
        config.restoreStarter()
        XCTAssertEqual(config.scenes.map(\.id), Defaults.starter().scenes.map(\.id) + ["look-aurora"])
        XCTAssertEqual(config.scenes[0].name, "Wake-up Boost")
        XCTAssertEqual(config.rules, Defaults.starter().rules)
    }

    func testTheLibraryIsConsistent() {
        XCTAssertEqual(Set(SceneLibrary.all.map(\.id)).count, SceneLibrary.all.count)
        for item in SceneLibrary.all {
            XCTAssertFalse(item.states.isEmpty, item.id)
            XCTAssertFalse(item.note.isEmpty, item.id)
            XCTAssertEqual(item.motion == nil, item.group == .moment, item.id)
            XCTAssertEqual(SceneLibrary.look(sceneID: item.sceneID)?.id, item.id)
            var config = Defaults.starter(lamps: lamps)
            config.scenes.append(item.scene(for: lamps))
            XCTAssertEqual(config.validate(), [], item.id)
        }
    }
}
