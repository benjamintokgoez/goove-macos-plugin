import XCTest
@testable import LumenCore

final class EditingTests: XCTestCase {
    func testEveryStarterRuleIsRepresentableInTheForm() throws {
        for r in Defaults.starter().rules {
            let d = try XCTUnwrap(ConditionDraft(r.when), "rule \(r.id) can't be shown in the editor")
            XCTAssertEqual(d.build(), r.when, "rule \(r.id) must round-trip exactly")
        }
    }

    func testBuildOrderAndShapes() {
        var d = ConditionDraft()
        XCTAssertEqual(d.build(), .always)
        d.camera = true
        XCTAssertEqual(d.build(), .camera(active: true))
        d.screenLocked = false
        XCTAssertEqual(d.build(), .all(of: [.camera(active: true), .screenLocked(false)]))
        d.matchAny = true
        XCTAssertEqual(d.build(), .any(of: [.camera(active: true), .screenLocked(false)]))
        d.idleMinutes = 5
        XCTAssertTrue(d.build().summary.contains("idle for 5 min"))
    }

    func testRowCount() {
        var d = ConditionDraft()
        XCTAssertEqual(d.rowCount, 0)
        d.camera = true; d.focus = .any
        XCTAssertEqual(d.rowCount, 2)
        XCTAssertEqual(ConditionDraft(Defaults.starter().rules.first { $0.id == "wake" }!.when)?.rowCount, 2)
    }

    func testUnrepresentableShapesAreRejected() {
        XCTAssertNil(ConditionDraft(.not(of: .camera(active: true))))
        XCTAssertNil(ConditionDraft(.all(of: [.any(of: [.camera(active: true), .microphone(active: true)]), .screenLocked(true)])))
        XCTAssertNil(ConditionDraft(.all(of: [.camera(active: true), .camera(active: false)])), "duplicate signal")
    }

    func testFocusDraftRoundTrip() {
        for m in [FocusMatch.any, .none, .named(names: ["Work", "Sleep"])] {
            let c = Condition.focus(match: m)
            XCTAssertEqual(ConditionDraft(c)?.build(), c)
        }
    }

    func testSceneSetKeepsAllFirstAndReplaces() {
        var s = LumenScene(id: "s", name: "S", entries: [])
        s.set(.white(5000, 80), for: .lamp(id: "B"))
        s.set(.white(4000, 50), for: .all)
        XCTAssertEqual(s.entries.map(\.target), [.all, .lamp(id: "B")])
        s.set(.white(3000, 20), for: .all)
        XCTAssertEqual(s.entries.count, 2)
        XCTAssertEqual(s.setting(exactly: .all), .white(3000, 20))
        s.set(nil, for: .lamp(id: "B"))
        XCTAssertEqual(s.entries.map(\.target), [.all])
        XCTAssertNil(s.setting(exactly: .lamp(id: "B")))
    }

    func testReprioritizeFollowsOrder() {
        let rules = Defaults.starter().rules
        let moved = Array(rules.reversed()).reprioritized()
        XCTAssertEqual(moved.map(\.priority), (1...rules.count).reversed().map { $0 * 10 })
        XCTAssertEqual(moved.first?.id, rules.last?.id)
    }

    func testUniqueIDAndFocusNames() {
        var c = Defaults.starter()
        XCTAssertEqual(c.uniqueID("Night"), "night-2", "'night' is taken by the starter scene")
        XCTAssertEqual(c.uniqueID("Deep Work!"), "deep-work")
        XCTAssertEqual(c.referencedFocusNames, ["Sleep", "Work"])
        c.scenes.append(LumenScene(id: "deep-work", name: "x", entries: []))
        XCTAssertEqual(c.uniqueID("Deep Work!"), "deep-work-2")
    }
}

final class TimeAnchorCodingTests: XCTestCase {
    func testSerialisedFormsAreHumanReadable() throws {
        let cases: [(TimeAnchor, String)] = [
            (.at(5), "05:00"), (.at(6, 30), "06:30"), (.clock(minutes: 24 * 60 + 30), "24:30"),
            (.sunrise(offset: 0), "sunrise"), (.sunrise(offset: 15), "sunrise+15"),
            (.sunset(offset: -60), "sunset-60"), (.sunset(offset: 0), "sunset"),
        ]
        for (anchor, text) in cases {
            XCTAssertEqual(anchor.spec, text)
            let data = try JSONEncoder().encode([anchor])
            XCTAssertEqual(String(data: data, encoding: .utf8), "[\"\(text)\"]")
            XCTAssertEqual(try JSONDecoder().decode([TimeAnchor].self, from: data), [anchor])
        }
    }

    func testParsingIsForgiving() {
        XCTAssertEqual(TimeAnchor.parse(" Sunset − 30 "), .sunset(offset: -30))
        XCTAssertEqual(TimeAnchor.parse("7:05"), .clock(minutes: 425))
        XCTAssertNil(TimeAnchor.parse("25:61")); XCTAssertNil(TimeAnchor.parse("noon")); XCTAssertNil(TimeAnchor.parse("sunset*2"))
    }

    func testBadValueGivesHelpfulError() {
        XCTAssertThrowsError(try JSONDecoder().decode([TimeAnchor].self, from: Data(#"["tea time"]"#.utf8))) {
            XCTAssertTrue("\($0)".contains("HH:MM"), "\($0)")
        }
    }
}
