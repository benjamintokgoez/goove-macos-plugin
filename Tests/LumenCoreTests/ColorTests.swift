import XCTest
@testable import LumenCore

final class ColorTests: XCTestCase {
    func testHexRoundTripAndCodable() throws {
        let c = RGB(hex: "#FF8000")!
        XCTAssertEqual(c.r8, 255); XCTAssertEqual(c.g8, 128); XCTAssertEqual(c.b8, 0)
        XCTAssertEqual(c.hex, "#FF8000")
        let data = try JSONEncoder().encode(["c": c])
        XCTAssertEqual(String(data: data, encoding: .utf8), ##"{"c":"#FF8000"}"##)
        XCTAssertEqual(try JSONDecoder().decode([String: RGB].self, from: data)["c"], c)
        XCTAssertNil(RGB(hex: "nope"))
    }

    func testKelvinToRGBIsSane() {
        let warm = Kelvin.rgb(2000), neutral = Kelvin.rgb(6500), cool = Kelvin.rgb(9000)
        XCTAssertEqual(warm.r8, 255)
        XCTAssertLessThan(warm.b8, 60)                 // candle-ish: almost no blue
        XCTAssertGreaterThan(neutral.b8, 240)          // ~D65 is near-white
        XCTAssertGreaterThan(neutral.g8, 240)
        XCTAssertGreaterThan(cool.b8, cool.r8)         // 9000 K is bluish
    }

    func testMiredMixIsPerceptual() {
        // midpoint in mired between 2000 K (500) and 6500 K (153.8) = 326.9 → ≈ 3059 K, not the naive 4250 K
        let mid = Kelvin.mix(2000, 6500, 0.5)
        XCTAssertEqual(mid, 3059, accuracy: 5)
    }

    func testColorSpecMix() {
        XCTAssertEqual(ColorSpec.mix(.kelvin(3000), .kelvin(3000), 0.5), .kelvin(3000))
        XCTAssertEqual(ColorSpec.mix(.kelvin(2000), .rgb(.white), 1), .rgb(.white))   // snaps to target kind at t=1
        XCTAssertEqual(ColorSpec.mix(.kelvin(2000), .rgb(.white), 0), .kelvin(2000))
        if case .rgb = ColorSpec.mix(.kelvin(2000), .rgb(.white), 0.5) {} else { XCTFail("mixed kinds blend via RGB") }
        let red = RGB(r: 1, g: 0, b: 0), blue = RGB(r: 0, g: 0, b: 1)
        let mid = RGB.mix(red, blue, 0.5)
        XCTAssertTrue(mid.r.isFinite && mid.g.isFinite && mid.b.isFinite)
        XCTAssertEqual(RGB.mix(red, blue, 0), red)
    }

    func testColorSpecCodable() throws {
        for spec in [ColorSpec.kelvin(4200), .rgb(RGB(hex: "#102030")!)] {
            let data = try JSONEncoder().encode(spec)
            XCTAssertEqual(try JSONDecoder().decode(ColorSpec.self, from: data), spec)
        }
        XCTAssertThrowsError(try JSONDecoder().decode(ColorSpec.self, from: Data("{}".utf8)))
    }

    func testEasing() {
        for e in [Easing.linear, .easeIn, .easeOut, .easeInOut] {
            XCTAssertEqual(e.apply(0), 0, accuracy: 1e-9)
            XCTAssertEqual(e.apply(1), 1, accuracy: 1e-9)
            XCTAssertEqual(e.apply(-3), 0, accuracy: 1e-9)
            XCTAssertEqual(e.apply(7), 1, accuracy: 1e-9)
        }
    }
}
