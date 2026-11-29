import XCTest
@testable import LumenCore

final class FlashGuardTests: XCTestCase {
    let lamps = [LampConfig(id: "A", name: "Left"), LampConfig(id: "B", name: "Right")]
    let bright = LampState(on: true, brightness: 90, color: .kelvin(5000))
    let dim = LampState(on: true, brightness: 10, color: .kelvin(5000))

    /// Offer frames every `step` seconds; return the times at which the room actually changed.
    func play(_ frames: [[LampID: LampState]], step: Double) -> (times: [Double], sent: [[LampID: LampState]]) {
        var guardian = FlashGuard()
        var shown: [LampID: LampState] = [:]
        var times: [Double] = [], sent: [[LampID: LampState]] = []
        for (i, frame) in frames.enumerated() {
            let now = mon(12).addingTimeInterval(Double(i) * step)
            for id in frame.keys.sorted() {
                guard let s = frame[id], s != shown[id], guardian.permits(s, lamp: id, at: now) else { continue }
                guardian.record(s, lamp: id, at: now)
                shown[id] = s
                times.append(Double(i) * step)
            }
            sent.append(shown)
        }
        return (times, sent)
    }

    func testAStrobeIsSlowedToTwoChangesASecondAtMost() {
        // 10 changes a second for 6 seconds
        let frames = (0..<60).map { ["A": $0 % 2 == 0 ? bright : dim] }
        let times = play(frames, step: 0.1).times
        // the first two changes are free: nothing has turned around yet
        let gaps = zip(times.dropFirst(2), times.dropFirst(3)).map { $1 - $0 }
        XCTAssertFalse(gaps.isEmpty)
        XCTAssertGreaterThanOrEqual(gaps.min()!, 0.49)
    }

    func testTwoLampsTakingTurnsCannotAddUpToSomethingFaster() {
        let frames = (0..<80).map { i -> [LampID: LampState] in
            ["A": i % 2 == 0 ? bright : dim, "B": i % 2 == 0 ? dim : bright]
        }
        // offset B by half a step to make it worse
        var staggered: [[LampID: LampState]] = []
        for (i, f) in frames.enumerated() {
            staggered.append(["A": f["A"]!])
            staggered.append(["B": frames[max(0, i - 1)]["B"]!])
        }
        let times = play(staggered, step: 0.07).times
        let moments = Array(Set(times)).sorted().dropFirst(3)
        let perSecond = moments.map { t in moments.filter { $0 >= t && $0 < t + 1 - 0.001 }.count }
        XCTAssertLessThanOrEqual(perSecond.max()!, 3, "room-wide changes in any one second")
    }

    func testFadesInOneDirectionAreNeverSlowed() {
        let ramp = (0...40).map { ["A": LampState(on: true, brightness: 1 + Double($0) * 2.4, color: .kelvin(4000))] }
        XCTAssertEqual(play(ramp, step: 0.1).times.count, ramp.count)
    }

    func testSmallWigglesAreNotHeld() {
        let frames = (0..<40).map { ["A": LampState(on: true, brightness: $0 % 2 == 0 ? 50 : 45, color: .kelvin(4000))] }
        XCTAssertEqual(play(frames, step: 0.1).times.count, frames.count)
    }

    func testSwitchingOffIsNeverDelayedAndOnOffTogglingStaysSlow() {
        var guardian = FlashGuard()
        let t0 = mon(12)
        for (i, s) in [bright, dim, bright].enumerated() {
            guardian.record(s, lamp: "A", at: t0.addingTimeInterval(Double(i)))
        }
        XCTAssertTrue(guardian.permits(.off, lamp: "A", at: t0.addingTimeInterval(2.01)))

        let toggling = (0..<60).map { ["A": $0 % 2 == 0 ? bright : LampState.off] }
        let result = play(toggling, step: 0.1)
        let onsets = zip(result.sent, result.sent.dropFirst()).filter { $0.0["A"]?.on == false && $0.1["A"]?.on == true }.count
        XCTAssertLessThanOrEqual(onsets, 12, "6 s: at most two flashes a second")
    }

    func testSaturatedRedIsHeldLonger() {
        let red = LampState(on: true, brightness: 100, color: .rgb(RGB(r8: 255, g8: 0, b8: 0)))
        let blue = LampState(on: true, brightness: 100, color: .rgb(RGB(r8: 0, g8: 0, b8: 255)))
        let times = play((0..<60).map { ["A": $0 % 2 == 0 ? red : blue] }, step: 0.1).times
        XCTAssertGreaterThanOrEqual(zip(times.dropFirst(2), times.dropFirst(3)).map { $1 - $0 }.min()!, 0.99)
    }

    func testAColourSwapAtEqualBrightnessCounts() {
        let green = LampState(on: true, brightness: 60, color: .rgb(RGB(r8: 0, g8: 255, b8: 0)))
        let blue = LampState(on: true, brightness: 60, color: .rgb(RGB(r8: 0, g8: 0, b8: 255)))
        let times = play((0..<40).map { ["A": $0 % 2 == 0 ? green : blue] }, step: 0.1).times
        XCTAssertLessThan(times.count, 11)
    }

    /// The shipped moving looks must be gentle enough that the safety net never has to step in.
    func testEveryLibraryMotionPlaysWithoutBeingHeld() {
        for item in SceneLibrary.moving {
            let motion = item.motion!
            var fastest = motion
            fastest.period = motion.style.periodRange.lowerBound
            // one-shots are tried at their normal length: compressing them is not how they are used
            let variants = motion.style.isOneShot ? [motion] : [motion, fastest]
            for m in variants {
                var guardian = FlashGuard()
                var held = 0
                let length = m.style.isOneShot ? m.effectivePeriod + 5 : max(120, m.effectivePeriod * 3)
                var t = 0.0
                while t <= length {
                    let now = mon(12).addingTimeInterval(t)
                    for (i, id) in ["A", "B"].enumerated() {
                        let s = m.frame(base: item.states[i % item.states.count], lampIndex: i, elapsed: t)
                        if guardian.permits(s, lamp: id, at: now) { guardian.record(s, lamp: id, at: now) } else { held += 1 }
                    }
                    t += 0.25
                }
                XCTAssertEqual(held, 0, "\(item.id) with period \(m.effectivePeriod)")
            }
        }
    }

    /// End to end: hammer the conductor with opposite brightness levels and measure what the lamps actually did.
    /// The measurement is deliberately separate from the guard's own code: it only looks at the lamps.
    func testConductorNeverLetsAFlashThrough() async {
        let driver = FakeDriver([:])
        let time = ManualTime(mon(14))
        let c = Conductor(config: Defaults.starter(lamps: lamps), driver: driver, time: time, env: testEnv())
        await c.step(now: mon(14))

        var meters = ["A": ReversalMeter(), "B": ReversalMeter()]
        var turns: Set<Double> = []
        for i in 0..<150 {                                  // a new, opposite request every 0.1 s for 15 s
            let t = Double(i) * 0.1 + 5
            time.set(mon(14).addingTimeInterval(t))
            await c.adjustManual(lamp: i % 4 < 2 ? "A" : "B", brightness: i % 2 == 0 ? 100 : 5)
            for id in ["A", "B"] {
                let level = await driver.state(id)!.brightness
                if meters[id]!.turned(level) { turns.insert(t) }
            }
        }
        let steady = turns.filter { $0 > 7 }.sorted()
        XCTAssertFalse(steady.isEmpty, "the lamps do keep following")
        let perSecond = steady.map { t in steady.filter { $0 >= t && $0 < t + 1 - 0.001 }.count }
        XCTAssertLessThanOrEqual(perSecond.max()!, 2, "at most one full flash a second, both lamps together")

        // and the last thing asked for does arrive
        for i in 1...20 {
            let now = mon(14).addingTimeInterval(25 + Double(i) * 0.25)
            time.set(now)
            await c.step(now: now)
        }
        let b = await driver.state("B")
        XCTAssertEqual(b?.brightness ?? 0, 5, accuracy: 1)
    }
}

/// Counts changes of direction of at least 10 % in a series of brightness levels.
private struct ReversalMeter {
    private var extreme: Double?
    private var rising: Bool?

    mutating func turned(_ level: Double) -> Bool {
        guard let e = extreme else { extreme = level; return false }
        if let r = rising, (level > e) == r, level != e { extreme = level; return false }
        guard abs(level - e) >= 10 else { return false }
        let reversal = rising != nil
        rising = level > e
        extreme = level
        return reversal
    }
}
