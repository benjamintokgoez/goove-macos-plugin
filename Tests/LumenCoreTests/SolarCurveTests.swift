import XCTest
@testable import LumenCore

final class SolarCurveTests: XCTestCase {
    let berlin = GeoLocation(latitude: 52.52, longitude: 13.405)

    func testBerlinSummerSolstice() {
        let t = Solar.times(on: date(2026, 6, 21, 12), at: berlin, calendar: testCal) // UTC+2 = CEST
        XCTAssertEqual(t.sunrise!, 4 * 60 + 43, accuracy: 8)   // 04:43
        XCTAssertEqual(t.sunset!, 21 * 60 + 33, accuracy: 8)   // 21:33
    }

    func testBerlinWinterSolstice() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 3600)!
        let noon = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!
        let t = Solar.times(on: noon, at: berlin, calendar: cal)
        XCTAssertEqual(t.sunrise!, 8 * 60 + 16, accuracy: 8)   // 08:16
        XCTAssertEqual(t.sunset!, 15 * 60 + 54, accuracy: 8)   // 15:54
    }

    func testPolarDayHasNoSunrise() {
        let t = Solar.times(on: date(2026, 6, 21, 12), at: GeoLocation(latitude: 80, longitude: 15), calendar: testCal)
        XCTAssertNil(t.sunrise)
    }

    func testAnchorsResolve() {
        let env = testEnv(location: berlin)
        let d = date(2026, 6, 21, 12)
        let sunset = TimeAnchor.sunset(offset: 0).minutes(on: d, env: env)
        XCTAssertEqual(TimeAnchor.sunset(offset: -60).minutes(on: d, env: env), sunset - 60, accuracy: 0.001)
        XCTAssertEqual(TimeAnchor.at(7, 30).minutes(on: d, env: env), 450)
        // no location → fallback sunset (18:00)
        XCTAssertEqual(TimeAnchor.sunset(offset: 0).minutes(on: d, env: testEnv()), 18 * 60)
    }

    func testCurveHitsKeysExactly() {
        let env = testEnv()
        let s = CircadianCurve.standard.sample(at: mon(9, 0), env: env)
        XCTAssertEqual(s.kelvin, 5600, accuracy: 1); XCTAssertEqual(s.brightness, 100, accuracy: 0.01)
        let n = CircadianCurve.standard.sample(at: mon(13, 0), env: env)
        XCTAssertEqual(n.kelvin, 5000, accuracy: 1)
    }

    func testCurveIsMonotoneInTheEveningAndWarmsUp() {
        let env = testEnv()
        var lastK = Double.infinity, lastB = Double.infinity
        for h in stride(from: 13.0, through: 23.5, by: 0.25) {
            let s = CircadianCurve.standard.sample(at: mon(Int(h), Int((h - floor(h)) * 60)), env: env)
            XCTAssertLessThanOrEqual(s.kelvin, lastK + 0.5, "Kelvin must not rise in the evening at \(h)")
            XCTAssertLessThanOrEqual(s.brightness, lastB + 0.01, "brightness must not rise in the evening at \(h)")
            lastK = s.kelvin; lastB = s.brightness
        }
    }

    func testLampsStayDarkAllNight() {
        let env = testEnv()
        for h in [0, 1, 2, 3, 4, 5] {
            XCTAssertEqual(CircadianCurve.standard.sample(at: mon(h, 30), env: env).brightness, 0, accuracy: 0.001,
                           "curve must be dark at \(h):30")
        }
        XCTAssertEqual(CircadianCurve.standard.sample(at: mon(23, 50), env: env).brightness, 0, accuracy: 0.001)
        // ...and ramps up between 06:00 and 06:30
        let mid = CircadianCurve.standard.sample(at: mon(6, 15), env: env)
        XCTAssertGreaterThan(mid.brightness, 5); XCTAssertLessThan(mid.brightness, 65)
    }

    func testWrappedAnchorsSortCorrectly() {
        // night-owl uses 24:30 / 26:00 anchors that wrap past midnight
        let env = testEnv()
        let s = CircadianCurve.nightOwl.sample(at: mon(1, 0), env: env)
        XCTAssertGreaterThan(s.brightness, 0); XCTAssertLessThan(s.brightness, 40)
        XCTAssertEqual(CircadianCurve.nightOwl.sample(at: mon(4, 0), env: env).brightness, 0, accuracy: 0.001)
    }

    func testEmptyAndSingleKeyCurves() {
        XCTAssertEqual(CircadianCurve(keys: []).sample(at: mon(12), env: testEnv()), .neutral)
        let one = CircadianCurve(keys: [CurveKey(at: .at(12), kelvin: 4500, brightness: 50)])
        XCTAssertEqual(one.sample(at: mon(3), env: testEnv()).kelvin, 4500)
    }
}
