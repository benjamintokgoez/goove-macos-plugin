import XCTest
@testable import LumenCore

final class EngineTests: XCTestCase {
    func config(enabling ids: [String] = []) -> Config {
        var c = Defaults.starter()
        for i in c.rules.indices where ids.contains(c.rules[i].id) { c.rules[i].enabled = true }
        return c
    }

    func testBaseLayerWhenIdle() {
        var e = makeEngine()
        let d = e.evaluate(facts(mon(14)))
        XCTAssertEqual(d.source, .base)
        XCTAssertEqual(d.reason, "Daylight curve")
        XCTAssertTrue(d.winnerChanged)
        XCTAssertEqual(d.scene?.id, "base")
        XCTAssertTrue(d.activeRuleIDs.isEmpty)
    }

    func testWinnerChangedOnlyOnChange() {
        var e = makeEngine()
        XCTAssertTrue(e.evaluate(facts(mon(14))).winnerChanged)
        XCTAssertFalse(e.evaluate(facts(mon(14, 0, 5))).winnerChanged)
        XCTAssertTrue(e.evaluate(facts(mon(14, 0, 10), camera: true)).winnerChanged)
        XCTAssertFalse(e.evaluate(facts(mon(14, 0, 11), camera: true)).winnerChanged)
    }

    func testCallRuleWinsAndLingers() {
        var e = makeEngine()
        _ = e.evaluate(facts(mon(14)))
        let on = e.evaluate(facts(mon(14, 0, 5), camera: true))
        XCTAssertEqual(on.source, .rule(id: "call"))
        XCTAssertEqual(on.scene?.id, "call")
        XCTAssertEqual(on.transition.seconds, 1.5)
        // camera off: linger 8 s keeps the call lighting (anti-flapping)
        XCTAssertEqual(e.evaluate(facts(mon(14, 0, 10))).source, .rule(id: "call"))
        XCTAssertEqual(e.evaluate(facts(mon(14, 0, 17))).source, .rule(id: "call"))
        let off = e.evaluate(facts(mon(14, 0, 19)))
        XCTAssertEqual(off.source, .base)
        XCTAssertEqual(off.transition.seconds, 4, "release transition of the call rule")
        XCTAssertTrue(off.winnerChanged)
    }

    func testLingerIsCancelledIfCameraComesBack() {
        var e = makeEngine()
        _ = e.evaluate(facts(mon(14), camera: true))
        _ = e.evaluate(facts(mon(14, 0, 3)))                               // linger starts
        _ = e.evaluate(facts(mon(14, 0, 5), camera: true))                  // back on → linger reset
        XCTAssertEqual(e.evaluate(facts(mon(14, 0, 12))).source, .rule(id: "call"))  // new linger window runs to 14:00:20
        XCTAssertEqual(e.evaluate(facts(mon(14, 0, 19))).source, .rule(id: "call"))
        XCTAssertEqual(e.evaluate(facts(mon(14, 0, 21))).source, .base)
    }

    func testHigherPriorityWins() {
        var e = Engine(config: config(enabling: ["focus-sleep"]), env: testEnv())
        let sleep = FocusStatus(isActive: true, name: "sleep")           // case-insensitive
        XCTAssertEqual(e.evaluate(facts(mon(23), focus: sleep)).source, .rule(id: "focus-sleep"))
        let both = e.evaluate(facts(mon(23, 1), camera: true, focus: sleep))
        XCTAssertEqual(both.source, .rule(id: "call"))
        XCTAssertEqual(both.activeRuleIDs, ["call", "focus-sleep"])
    }

    func testDisabledRuleIsIgnored() {
        var e = makeEngine()  // focus rules are disabled in the starter config
        XCTAssertEqual(e.evaluate(facts(mon(14), focus: FocusStatus(isActive: true, name: "Work"))).source, .base)
    }

    func testFocusIdentifierMatchAlsoWorks() {
        var cfg = config()
        cfg.rules.append(Rule(id: "dnd", name: "DND", priority: 40,
                              when: .focus(match: .named(names: ["com.apple.donotdisturb.mode.default"])), sceneID: "relax"))
        var e = Engine(config: cfg, env: testEnv())
        let f = FocusStatus(isActive: true, name: "Do Not Disturb", identifier: "com.apple.donotdisturb.mode.default")
        XCTAssertEqual(e.evaluate(facts(mon(14), focus: f)).source, .rule(id: "dnd"))
    }

    // MARK: wake-up boost

    func testWakeUpBoostScenario() {
        var e = makeEngine()
        // 06:50 – login screen, not present
        XCTAssertEqual(e.evaluate(facts(mon(6, 50), locked: true)).source, .rule(id: "away"))
        // 07:00 – unlocked: first activity of the day
        var d = e.evaluate(facts(mon(7, 0)))
        XCTAssertEqual(d.source, .rule(id: "wake"))
        XCTAssertEqual(d.scene?.id, "wake")
        XCTAssertEqual(d.transition.seconds, 90)
        XCTAssertEqual(e.evaluate(facts(mon(7, 44))).source, .rule(id: "wake"))
        // 45 min later it hands over to the daylight curve, with the rule's release fade
        d = e.evaluate(facts(mon(7, 46)))
        XCTAssertEqual(d.source, .base)
        XCTAssertEqual(d.transition.seconds, 60)
        // lock + unlock later the same morning does NOT replay it
        _ = e.evaluate(facts(mon(9, 0), locked: true))
        XCTAssertEqual(e.evaluate(facts(mon(9, 5))).source, .base)
        // next day it fires again
        let tue = { (h: Int, m: Int) in date(2026, 6, 23, h, m) }
        XCTAssertEqual(e.evaluate(facts(tue(6, 55))).source, .rule(id: "wake"))
    }

    func testLockingDuringWakeBoostDimsAndReturningResumesIt() {
        var e = makeEngine()
        XCTAssertEqual(e.evaluate(facts(mon(7, 0))).source, .rule(id: "wake"))
        XCTAssertEqual(e.evaluate(facts(mon(7, 10), locked: true)).source, .rule(id: "away"), "empty room must not stay at 100 %")
        XCTAssertEqual(e.evaluate(facts(mon(7, 20))).source, .rule(id: "wake"), "back within 45 min → boost continues (once-per-day not burned)")
        XCTAssertEqual(e.evaluate(facts(mon(7, 50))).source, .base)
    }

    func testAwayBeatsWorkFocus() {
        var e = Engine(config: config(enabling: ["focus-work"]), env: testEnv())
        let work = FocusStatus(isActive: true, name: "Work")
        XCTAssertEqual(e.evaluate(facts(mon(14), focus: work)).source, .rule(id: "focus-work"))
        XCTAssertEqual(e.evaluate(facts(mon(14, 5), focus: work, locked: true)).source, .rule(id: "away"))
    }

    func testNoWakeBoostWhenFirstActivityIsAtNoon() {
        var e = makeEngine()
        XCTAssertEqual(e.evaluate(facts(mon(12, 0))).source, .base)
        XCTAssertEqual(e.evaluate(facts(mon(12, 5))).source, .base)
    }

    func testRestartDoesNotReplayFirstActivity() {
        // app restarted at 12:00; persisted day state says first activity was 07:00 today
        let ds = Engine.DayState(dayKey: "2026-06-22", firstActiveAt: mon(7, 0))
        var e = makeEngine(dayState: ds)
        XCTAssertEqual(e.evaluate(facts(mon(12, 0))).source, .base)
        XCTAssertEqual(e.dayState.firstActiveAt, mon(7, 0))
        // ...but a restart at 07:30 continues the boost
        var e2 = makeEngine(dayState: ds)
        XCTAssertEqual(e2.evaluate(facts(mon(7, 30))).source, .rule(id: "wake"))
    }

    func testDayBoundaryIsFourAM() {
        var e = makeEngine()
        _ = e.evaluate(facts(mon(23, 0)))
        let key1 = e.dayState.dayKey
        _ = e.evaluate(facts(date(2026, 6, 23, 3, 30)))
        XCTAssertEqual(e.dayState.dayKey, key1, "03:30 still belongs to the previous day")
        _ = e.evaluate(facts(date(2026, 6, 23, 4, 5)))
        XCTAssertNotEqual(e.dayState.dayKey, key1)
        XCTAssertEqual(e.dayState.firstActiveAt, date(2026, 6, 23, 4, 5))
    }

    func testIdleMeansAway() {
        var e = makeEngine()
        let d = e.evaluate(facts(mon(14), idle: 700))
        XCTAssertEqual(d.source, .rule(id: "away"))
        XCTAssertNil(e.dayState.firstActiveAt, "idle user is not 'present'")
    }

    func testAsleepBeatsAway() {
        var e = makeEngine()
        let d = e.evaluate(facts(mon(23, 0), locked: true, asleep: true))
        XCTAssertEqual(d.source, .rule(id: "asleep"))
        XCTAssertEqual(d.scene?.id, "off")
        XCTAssertEqual(d.transition.seconds, 0)
    }

    // MARK: once per day / max duration

    func testOncePerDayAndMaxDuration() {
        var cfg = config()
        cfg.rules = [Rule(id: "r", name: "Stretch", priority: 10, when: .always, sceneID: "relax",
                          oncePerDay: true, maxDurationSeconds: 60)]
        var e = Engine(config: cfg, env: testEnv())
        XCTAssertEqual(e.evaluate(facts(mon(10, 0, 0))).source, .rule(id: "r"))
        XCTAssertEqual(e.evaluate(facts(mon(10, 0, 30))).source, .rule(id: "r"))
        XCTAssertEqual(e.evaluate(facts(mon(10, 1, 0))).source, .base, "max duration reached")
        XCTAssertEqual(e.evaluate(facts(mon(10, 30))).source, .base, "stays spent while condition stays true")
        XCTAssertEqual(e.evaluate(facts(date(2026, 6, 23, 10, 0))).source, .rule(id: "r"), "new day re-arms it")
    }

    // MARK: time windows

    func testTimeWindowWrapsMidnightAndRespectsWeekdays() {
        var cfg = config()
        cfg.rules = [Rule(id: "night", name: "Fri night", priority: 10,
                          when: .timeWindow(from: .at(22), to: .at(6), weekdays: [5]), sceneID: "relax")]
        var e = Engine(config: cfg, env: testEnv())
        let fri = { (h: Int) in date(2026, 6, 26, h) }, sat = { (h: Int) in date(2026, 6, 27, h) }
        XCTAssertEqual(e.evaluate(facts(fri(23))).source, .rule(id: "night"))
        XCTAssertEqual(e.evaluate(facts(sat(2))).source, .rule(id: "night"), "after midnight still belongs to Friday's window")
        XCTAssertEqual(e.evaluate(facts(sat(23))).source, .base)
        XCTAssertEqual(e.evaluate(facts(fri(2))).source, .base, "Fri 02:00 belongs to Thursday's window")
        XCTAssertEqual(e.evaluate(facts(fri(12))).source, .base)
    }

    func testSunAnchoredWindow() {
        var cfg = config()
        cfg.location = GeoLocation(latitude: 52.52, longitude: 13.405)
        cfg.rules = [Rule(id: "dusk", name: "Dusk", priority: 10,
                          when: .timeWindow(from: .sunset(offset: -30), to: .at(23), weekdays: nil), sceneID: "relax")]
        var e = Engine(config: cfg, env: testEnv(location: cfg.location))
        XCTAssertEqual(e.evaluate(facts(date(2026, 6, 21, 18, 0))).source, .base)          // sunset ≈ 21:33
        XCTAssertEqual(e.evaluate(facts(date(2026, 6, 21, 21, 15))).source, .rule(id: "dusk"))
    }

    func testFrontmostAppAndMic() {
        var cfg = config()
        cfg.rules = [
            Rule(id: "zoom", name: "Zoom", priority: 20, when: .frontmostApp(bundleIDs: ["us.zoom.xos"]), sceneID: "call"),
            Rule(id: "mic", name: "Mic", priority: 10, when: .microphone(active: true), sceneID: "work"),
        ]
        var e = Engine(config: cfg, env: testEnv())
        XCTAssertEqual(e.evaluate(facts(mon(14), app: "us.zoom.xos")).source, .rule(id: "zoom"))
        XCTAssertEqual(e.evaluate(facts(mon(14, 1), mic: true, app: "com.apple.Safari")).source, .rule(id: "mic"))
    }

    // MARK: overrides & pause

    func testOverrideBeatsRulesUntilContextChanges() {
        var e = makeEngine()
        _ = e.evaluate(facts(mon(14)))
        let relax = Defaults.starter().scene("relax")!
        let o = Override(id: "o1", name: "Relax", scene: relax, createdAt: mon(14))
        e.addOverride(o)
        XCTAssertEqual(e.evaluate(facts(mon(14, 0, 1))).source, .override(id: "o1"))
        XCTAssertEqual(e.evaluate(facts(mon(14, 2))).source, .override(id: "o1"), "survives time passing")
        // a call starts → context change → manual choice is dropped, call lighting takes over
        XCTAssertEqual(e.evaluate(facts(mon(14, 5), camera: true)).source, .rule(id: "call"))
        XCTAssertTrue(e.overrides.isEmpty)
        // call ends → daylight, the old manual choice does not come back
        _ = e.evaluate(facts(mon(14, 30)))
        XCTAssertEqual(e.evaluate(facts(mon(14, 31))).source, .base)
    }

    func testOverrideCreatedDuringCallOutranksItUntilCallEnds() {
        var e = makeEngine()
        _ = e.evaluate(facts(mon(14), camera: true))
        e.addOverride(Override(id: "o", name: "Dim", scene: Defaults.starter().scene("night")!, createdAt: mon(14)))
        XCTAssertEqual(e.evaluate(facts(mon(14, 1), camera: true)).source, .override(id: "o"))
        _ = e.evaluate(facts(mon(14, 10)))                                     // camera off, linger
        XCTAssertEqual(e.evaluate(facts(mon(14, 10, 3))).source, .override(id: "o"))
        XCTAssertEqual(e.evaluate(facts(mon(14, 10, 20))).source, .base, "call ended → context changed → override cleared")
    }

    func testTimerOverrideExpiresWithEndCue() {
        var e = makeEngine()
        let o = Override(id: "pomo", name: "Focus 25", scene: Defaults.starter().scene("work")!, createdAt: mon(14),
                         expiresAt: mon(14, 25), clearOnContextChange: false, endCue: .pulse)
        _ = e.evaluate(facts(mon(14)))
        e.addOverride(o)
        XCTAssertEqual(e.evaluate(facts(mon(14, 24))).source, .override(id: "pomo"))
        let d = e.evaluate(facts(mon(14, 26)))
        XCTAssertEqual(d.source, .base)
        XCTAssertEqual(d.expiredOverrides.map(\.id), ["pomo"])
        XCTAssertEqual(d.expiredOverrides.first?.endCue, .pulse)
    }

    func testPauseHoldsAndResumes() {
        var e = makeEngine()
        _ = e.evaluate(facts(mon(14)))
        e.pause(until: mon(15))
        let p = e.evaluate(facts(mon(14, 10), camera: true))
        XCTAssertEqual(p.source, .paused)
        XCTAssertNil(p.scene)
        XCTAssertEqual(e.evaluate(facts(mon(15, 1), camera: true)).source, .rule(id: "call"))
        XCTAssertNil(e.pausedUntil)
    }

    // MARK: scene resolution & config

    func testSceneResolveKeepAndDaylight() {
        let cur = LampState(on: true, brightness: 70, color: .kelvin(3000))
        let day = CircadianSample(kelvin: 5200, brightness: 80)
        let follow = LumenScene(id: "s", name: "s", entries: [SceneEntry(.all, .daylight)])
        let r = follow.resolve(for: "A", current: cur, daylight: day)!
        XCTAssertEqual(r.brightness, 80); XCTAssertEqual(r.color, .kelvin(5200)); XCTAssertTrue(r.on)

        let half = LumenScene(id: "s", name: "s", entries: [
            SceneEntry(.all, LampSetting(power: .on, brightness: .daylight(scale: 0.5), color: .daylight(shift: -400))),
            SceneEntry(.lamp(id: "B"), .white(2700, 20)),
        ])
        XCTAssertEqual(half.resolve(for: "A", current: cur, daylight: day)!.brightness, 40)
        XCTAssertEqual(half.resolve(for: "A", current: cur, daylight: day)!.color, .kelvin(4800))
        XCTAssertEqual(half.resolve(for: "B", current: cur, daylight: day)!.brightness, 20, "per-lamp entry overrides .all")

        let keep = LumenScene(id: "k", name: "k", entries: [SceneEntry(.all, LampSetting(power: .keep, brightness: .keep, color: .keep))])
        XCTAssertEqual(keep.resolve(for: "A", current: cur, daylight: day), cur)

        let dark = CircadianSample(kelvin: 2000, brightness: 0)
        XCTAssertFalse(follow.resolve(for: "A", current: cur, daylight: dark)!.on, "curve at 0 % switches the lamp off")

        let onlyA = LumenScene(id: "a", name: "a", entries: [SceneEntry(.lamp(id: "A"), .off)])
        XCTAssertNil(onlyA.resolve(for: "B", current: cur, daylight: day), "scene silent about B leaves it alone")
    }

    func testConfigRoundTripAndValidation() throws {
        let cfg = Defaults.starter(lamps: [LampConfig(id: "AA:BB", name: "Left")],
                                   location: GeoLocation(latitude: 1, longitude: 2))
        XCTAssertEqual(cfg.validate(), [])
        let data = try ConfigStore.encoder().encode(cfg)
        let back = try ConfigStore.decoder().decode(Config.self, from: data)
        XCTAssertEqual(back, cfg)

        var bad = cfg
        bad.rules.append(Rule(id: "x", name: "X", priority: 1, when: .always, sceneID: "nope"))
        bad.scenes.append(LumenScene(id: "off", name: "dup", entries: []))
        bad.base.entries.append(SceneEntry(.lamp(id: "ghost"), .off))
        let issues = bad.validate()
        XCTAssertEqual(issues.count, 3, "\(issues)")
    }

    func testConfigStoreCreatesAndReloads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumen-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(directory: dir)
        let created = try store.loadOrCreate()
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.configURL.path))
        var edited = created; edited.dayStartHour = 5
        try store.save(edited)
        XCTAssertEqual(try store.loadOrCreate().dayStartHour, 5)
        store.save(dayState: .init(dayKey: "2026-06-22", firstActiveAt: mon(7)))
        XCTAssertEqual(store.loadDayState()?.firstActiveAt, mon(7))
    }

    func testConditionSummaryIsReadable() {
        let c = Defaults.starter().rules.first { $0.id == "wake" }!.when
        XCTAssertEqual(c.summary, "between 05:00 and 11:00 and within 45 min of first activity today")
    }
}
