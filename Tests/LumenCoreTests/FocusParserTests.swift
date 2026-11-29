import XCTest
@testable import LumenCore

/// Fixtures are hand-written from community descriptions of the file layout, NOT captured from a real Mac.
final class FocusParserTests: XCTestCase {
    let active = """
    {"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsIdentifier":"x",
      "assertionDetailsModeIdentifier":"com.apple.focus.work"},"assertionStartDateTimestamp":770000000}]}],"header":{"version":1}}
    """
    let none = #"{"data":[{"storeAssertionRecords":[]}],"header":{}}"#
    let configs = """
    {"data":[{"modeConfigurations":{
      "com.apple.focus.work":{"mode":{"modeIdentifier":"com.apple.focus.work","name":"Work","symbolImageName":"briefcase.fill"}},
      "com.apple.sleep.sleep-mode":{"mode":{"modeIdentifier":"com.apple.sleep.sleep-mode","name":"Sleep"}},
      "com.apple.focus.custom.123":{"mode":{"modeIdentifier":"com.apple.focus.custom.123","name":"Deep Coding"}}}}]}
    """

    func testActiveModeWithConfigNames() {
        let s = FocusParser.state(assertions: Data(active.utf8), configurations: Data(configs.utf8))
        XCTAssertTrue(s.isActive); XCTAssertEqual(s.name, "Work"); XCTAssertEqual(s.identifier, "com.apple.focus.work")
    }

    func testCustomModeName() {
        let a = active.replacingOccurrences(of: "com.apple.focus.work", with: "com.apple.focus.custom.123")
        XCTAssertEqual(FocusParser.state(assertions: Data(a.utf8), configurations: Data(configs.utf8)).name, "Deep Coding")
    }

    func testNoActiveMode() {
        XCTAssertEqual(FocusParser.state(assertions: Data(none.utf8), configurations: Data(configs.utf8)), .off)
        XCTAssertEqual(FocusParser.state(assertions: nil, configurations: nil), .off)
        XCTAssertEqual(FocusParser.state(assertions: Data("garbage".utf8), configurations: nil), .off)
    }

    func testFallsBackToBuiltInAndPrettifiedNames() {
        XCTAssertEqual(FocusParser.state(assertions: Data(active.utf8), configurations: nil).name, "Work")
        let a = active.replacingOccurrences(of: "com.apple.focus.work", with: "com.apple.focus.some-new-mode")
        XCTAssertEqual(FocusParser.state(assertions: Data(a.utf8), configurations: nil).name, "Some New Mode")
    }

    func testModeNameTable() {
        let n = FocusParser.modeNames(configurations: Data(configs.utf8))
        XCTAssertEqual(n.count, 3); XCTAssertEqual(n["com.apple.sleep.sleep-mode"], "Sleep")
    }
}
