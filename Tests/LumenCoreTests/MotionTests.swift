import XCTest
@testable import LumenCore

final class MotionTests: XCTestCase {
    let base = LampState(on: true, brightness: 50, color: .kelvin(2700))

    func samples(_ m: Motion, lamp: Int = 0, seconds: Double, step: Double = 0.25) -> [LampState] {
        stride(from: 0, through: seconds, by: step).map { m.frame(base: base, lampIndex: lamp, elapsed: $0) }
    }

    func testBreathingStaysBetweenTheMasterBrightnessAndItsDip() {
        let m = Motion(style: .breathe, colors: [.kelvin(2700)], period: 10, depth: 0.6)
        let b = samples(m, seconds: 30).map(\.brightness)
        XCTAssertEqual(b.max()!, 50, accuracy: 0.01)
        XCTAssertEqual(b.min()!, 20, accuracy: 0.01)
        XCTAssertEqual(m.frame(base: base, lampIndex: 0, elapsed: 4).brightness, 50, accuracy: 0.01, "full after the in-breath")
        XCTAssertEqual(m.speedLabel, "6 breaths a minute")
    }

    func testPeriodsAreClampedSoNothingCanBeMadeFast() {
        for style in Motion.Style.allCases {
            let m = Motion(style: style, colors: [.kelvin(2000), .kelvin(6500)], period: 0.01)
            XCTAssertGreaterThanOrEqual(m.effectivePeriod, 4, "\(style)")
            let nan = Motion(style: style, colors: [], period: .nan, depth: .nan)
            XCTAssertEqual(nan.effectivePeriod, style.periodRange.clamped(style.defaultPeriod), "\(style)")
            XCTAssertTrue(nan.frame(base: base, lampIndex: 0, elapsed: .nan).brightness.isFinite)
        }
        let many = Motion(style: .drift, colors: Array(repeating: .kelvin(3000), count: 5), period: 8)
        XCTAssertEqual(many.effectivePeriod, 20, "at least 4 s per colour")
    }

    func testDriftVisitsEachColourAndOffsetsTheSecondLamp() {
        let red = ColorSpec.rgb(RGB(r8: 200, g8: 80, b8: 0)), blue = ColorSpec.rgb(RGB(r8: 0, g8: 80, b8: 200))
        let m = Motion(style: .drift, colors: [red, blue], period: 20, spread: 0.5)
        XCTAssertEqual(m.frame(base: base, lampIndex: 0, elapsed: 0).color, red)
        XCTAssertEqual(m.frame(base: base, lampIndex: 0, elapsed: 10).color, blue)
        XCTAssertEqual(m.frame(base: base, lampIndex: 1, elapsed: 0).color, blue)
        XCTAssertEqual(m.frame(base: base, lampIndex: 0, elapsed: 20).color, red, "loops")
    }

    func testFiresideChangesGently() {
        for lamp in 0..<2 {
            let m = Motion(style: .fireside, colors: [.kelvin(2200), .kelvin(2000)], period: 4, depth: 1)
            let b = samples(m, lamp: lamp, seconds: 120).map(\.brightness)
            XCTAssertGreaterThanOrEqual(b.min()!, 50 * 0.6 - 0.01, "depth is capped")
            XCTAssertLessThanOrEqual(b.max()!, 50.01)
            let biggestStep = zip(b, b.dropFirst()).map { abs($0 - $1) }.max()!
            XCTAssertLessThan(biggestStep, 8, "no jumps between frames")
        }
    }

    func testSunriseOnlyEverGetsBrighterAndEnds() {
        let m = Motion(style: .sunrise, colors: [.kelvin(2000), .kelvin(4500)], period: 600)
        let full = LampState(on: true, brightness: 100, color: .kelvin(4500))
        let b = stride(from: 0.0, through: 700, by: 5).map { m.frame(base: full, lampIndex: 0, elapsed: $0).brightness }
        XCTAssertEqual(b.first!, 1, accuracy: 0.01)
        XCTAssertEqual(b.last!, 100, accuracy: 0.01)
        XCTAssertTrue(zip(b, b.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 })
        XCTAssertFalse(m.isFinished(elapsed: 599))
        XCTAssertTrue(m.isFinished(elapsed: 600))
    }

    func testWindDownEndsOffUnlessAskedNotTo() {
        var m = Motion(style: .windDown, colors: [.kelvin(3000), .kelvin(2000)], period: 600)
        XCTAssertEqual(m.frame(base: base, lampIndex: 0, elapsed: 0).brightness, 50, accuracy: 0.01)
        XCTAssertFalse(m.frame(base: base, lampIndex: 0, elapsed: 600).on)
        m.endsOff = false
        XCTAssertEqual(m.frame(base: base, lampIndex: 0, elapsed: 600), LampState(on: true, brightness: 1, color: .kelvin(2000)))
    }

    func testAnOffLampStaysOff() {
        let m = Motion(style: .wave, colors: [.kelvin(3000)])
        XCTAssertFalse(m.frame(base: .off, lampIndex: 0, elapsed: 3).on)
    }

    func testChangingTheSpeedKeepsTheSamePointOfTheCycle() {
        let old = Motion(style: .wave, colors: [.kelvin(3000)], period: 12)
        var new = old; new.period = 30
        let start = mon(12), now = start.addingTimeInterval(27)          // 2.25 cycles in
        let epoch = new.epoch(continuing: old, since: start, now: now)!
        XCTAssertEqual(old.frame(base: base, lampIndex: 0, elapsed: 27).brightness,
                       new.frame(base: base, lampIndex: 0, elapsed: now.timeIntervalSince(epoch)).brightness, accuracy: 0.01)
        XCTAssertNil(Motion(style: .breathe, colors: []).epoch(continuing: old, since: start, now: now))
    }

    func testMotionSurvivesConfigFilesAndShortHandWrittenOnes() throws {
        var config = Defaults.starter()
        config.scenes.append(SceneLibrary.moving[3].scene(for: [LampConfig(id: "A", name: "L")]))
        let back = try ConfigStore.decoder().decode(Config.self, from: ConfigStore.encoder().encode(config))
        XCTAssertEqual(back, config)

        let short = try ConfigStore.decoder().decode(Motion.self, from: Data(#"{"style":"breathe"}"#.utf8))
        XCTAssertEqual(short.effectivePeriod, 10)
        XCTAssertEqual(short.palette, [.kelvin(2700)])
    }

    func testStillScenesAndOlderConfigsHaveNoMotionOrKeepKeys() throws {
        let json = String(decoding: try ConfigStore.encoder().encode(Defaults.starter()), as: UTF8.self)
        XCTAssertFalse(json.contains("\"motion\""))
        XCTAssertFalse(json.contains("\"keepLook\""))
        let loaded = try ConfigStore.decoder().decode(Config.self, from: Data(json.utf8))
        XCTAssertEqual(loaded.keepMode, .today)
    }

    func testHueAndSaturationRoundTrip() {
        for hue in stride(from: 0.0, to: 1.0, by: 0.083) {
            let c = RGB(hue: hue, saturation: 0.8)
            XCTAssertEqual(c.hsv.hue, hue, accuracy: 0.005)
            XCTAssertEqual(c.hsv.saturation, 0.8, accuracy: 0.005)
        }
        XCTAssertEqual(RGB(hue: 0, saturation: 1), RGB(r8: 255, g8: 0, b8: 0))
        XCTAssertEqual(RGB.white.hsv.saturation, 0)
    }

    func testDimEveningsCurveNeverBrightensAfterTheAfternoon() {
        // also in midsummer far north, where sunset anchors move the most
        let env = testEnv(location: GeoLocation(latitude: 54, longitude: 10))
        for day in [date(2026, 6, 21), date(2026, 12, 21)] {
            let evening = stride(from: 13 * 60, to: 24 * 60, by: 10).map {
                CircadianCurve.dimEvenings.sample(at: day.addingTimeInterval(Double($0) * 60), env: env).brightness
            }
            XCTAssertTrue(zip(evening, evening.dropFirst()).allSatisfy { $0 >= $1 - 1e-9 }, "\(day)")
        }
    }
}

private extension ClosedRange where Bound == Double {
    func clamped(_ v: Double) -> Double { Swift.min(upperBound, Swift.max(lowerBound, v)) }
}
