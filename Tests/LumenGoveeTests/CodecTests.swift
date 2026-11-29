import XCTest
@testable import LumenCore
@testable import LumenGovee

final class CodecTests: XCTestCase {
    func json(_ d: Data) -> String { String(data: d, encoding: .utf8)! }

    func testRequestsMatchGoveeDocs() {
        XCTAssertEqual(json(GoveeCodec.scanRequest()), #"{"msg":{"cmd":"scan","data":{"account_topic":"reserve"}}}"#)
        XCTAssertEqual(json(GoveeCodec.statusRequest()), #"{"msg":{"cmd":"devStatus","data":{}}}"#)
        XCTAssertEqual(json(GoveeCodec.turn(true)), #"{"msg":{"cmd":"turn","data":{"value":1}}}"#)
        XCTAssertEqual(json(GoveeCodec.turn(false)), #"{"msg":{"cmd":"turn","data":{"value":0}}}"#)
        XCTAssertEqual(json(GoveeCodec.brightness(80)), #"{"msg":{"cmd":"brightness","data":{"value":80}}}"#)
    }

    func testBrightnessIsClamped() {
        XCTAssertTrue(json(GoveeCodec.brightness(0)).contains(#""value":1"#))
        XCTAssertTrue(json(GoveeCodec.brightness(250)).contains(#""value":100"#))
    }

    func testColorEncodings() {
        let k = json(GoveeCodec.color(.kelvin(6800)))
        XCTAssertTrue(k.contains(#""colorTemInKelvin":6800"#), k)
        XCTAssertTrue(k.contains(#""r":255"#))
        XCTAssertTrue(json(GoveeCodec.color(.kelvin(1000))).contains(#""colorTemInKelvin":2000"#), "clamped to lamp range")
        XCTAssertTrue(json(GoveeCodec.color(.kelvin(12000))).contains(#""colorTemInKelvin":9000"#))
        let rgb = json(GoveeCodec.color(.rgb(RGB(hex: "#FF8000")!)))
        XCTAssertTrue(rgb.contains(#""colorTemInKelvin":0"#)); XCTAssertTrue(rgb.contains(#""g":128"#), rgb)
    }

    func testDecodeScanResponseFromDocs() {
        let raw = #"{"msg":{"cmd":"scan","data":{"ip":"192.168.1.23","device":"1F:80:C5:32:32:36:72:4E","sku":"H6072","bleVersionHard":"3.01.01","bleVersionSoft":"1.03.01","wifiVersionHard":"1.00.10","wifiVersionSoft":"1.02.03"}}}"#
        guard case .scan(let d)? = GoveeCodec.decode(Data(raw.utf8)) else { return XCTFail("scan not decoded") }
        XCTAssertEqual(d.id, "1F:80:C5:32:32:36:72:4E"); XCTAssertEqual(d.ip, "192.168.1.23")
        XCTAssertEqual(d.sku, "H6072"); XCTAssertEqual(d.controlPort, 4003); XCTAssertEqual(d.wifiVersion, "1.02.03")
    }

    func testDecodeStatus() {
        let kelvin = #"{"msg":{"cmd":"devStatus","data":{"onOff":1,"brightness":100,"color":{"r":255,"g":0,"b":0},"colorTemInKelvin":7200}}}"#
        XCTAssertEqual(GoveeCodec.decode(Data(kelvin.utf8)), .status(GoveeStatus(on: true, brightness: 100, color: .kelvin(7200))))
        let rgb = #"{"msg":{"cmd":"devStatus","data":{"onOff":0,"brightness":35,"color":{"r":255,"g":0,"b":16},"colorTemInKelvin":0}}}"#
        XCTAssertEqual(GoveeCodec.decode(Data(rgb.utf8)),
                       .status(GoveeStatus(on: false, brightness: 35, color: .rgb(RGB(r8: 255, g8: 0, b8: 16)))))
    }

    func testGarbageIsIgnored() {
        XCTAssertNil(GoveeCodec.decode(Data("nope".utf8)))
        XCTAssertNil(GoveeCodec.decode(Data(#"{"msg":{"cmd":"unknown","data":{}}}"#.utf8)))
        XCTAssertNil(GoveeCodec.decode(Data(#"{"msg":{"cmd":"scan","data":{}}}"#.utf8)))
    }
}
