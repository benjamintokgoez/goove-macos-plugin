import XCTest
@testable import LumenCore
@testable import LumenGovee

/// Drives the real UDP stack (sockets, JSON, rate gate, waiters) against software lamps on loopback.
final class SimulatorTests: XCTestCase {
    var sim: GoveeSimulator!
    var driver: GoveeLANDriver!
    let ids = ["AA:BB:CC:00:00:00:00:01", "AA:BB:CC:00:00:00:00:02"]

    override func setUp() async throws {
        var cfg = GoveeLANConfig()
        cfg.listenPort = 0
        cfg.minimumGap = 0.005
        cfg.statusTimeout = 0.4
        driver = try GoveeLANDriver(config: cfg)
        sim = try GoveeSimulator(lamps: ids.map { ($0, "H6xxx") }, clientPort: driver.listenPort)
        await driver.setScanTargets([Endpoint("127.0.0.1", sim.scanPort)])
        await driver.start()
    }

    override func tearDown() async throws {
        sim.stop()
        await driver.stop()
    }

    func eventually(_ timeout: TimeInterval = 2, _ what: String = "", file: StaticString = #filePath, line: UInt = #line,
                    _ cond: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return }; try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
    }

    func testDiscoveryFindsBothLamps() async {
        let found = await driver.discover(timeout: 0.5)
        XCTAssertEqual(found.map(\.id), ids)
        XCTAssertEqual(found.first?.sku, "H6xxx")
        XCTAssertEqual(found.first?.controlPort, sim.lamps[0].controlPort)
    }

    func testPeriodicRescanRuns() async throws {
        var cfg = GoveeLANConfig()
        cfg.listenPort = 0; cfg.rescanInterval = 0.15
        let drv = try GoveeLANDriver(config: cfg)
        let sim2 = try GoveeSimulator(lamps: [("AA:00", "H6xxx")], clientPort: drv.listenPort)
        defer { sim2.stop() }
        await drv.setScanTargets([Endpoint("127.0.0.1", sim2.scanPort)])
        await drv.start()
        try await Task.sleep(nanoseconds: 800_000_000)
        await drv.stop()
        XCTAssertGreaterThanOrEqual(sim2.scanCount, 3, "re-scans must keep happening in the background")
        let known = await drv.knownDevices()
        XCTAssertEqual(known.map(\.id), ["AA:00"], "and their replies populate the device table")
    }

    func testPowerOnOrderingAndValues() async throws {
        _ = await driver.discover(timeout: 0.4)
        try await driver.apply(LampChange(power: true, brightness: 80, color: .kelvin(5000)), to: ids[0])
        let lamp = sim.lamps[0]
        await eventually(2, "lamp 1 to be on") { lamp.state.on && lamp.state.brightness == 80 && lamp.state.color == .kelvin(5000) }
        XCTAssertEqual(lamp.commandLog, ["turn", "brightness", "colorwc"], "turn first, then brightness, then colour")
        XCTAssertFalse(sim.lamps[1].state.on, "other lamp untouched")
    }

    func testPowerOffIsSentLast() async throws {
        _ = await driver.discover(timeout: 0.4)
        sim.lamps[1].setState(LampState(on: true, brightness: 70, color: .kelvin(3000)))
        try await driver.apply(LampChange(power: false, brightness: 1), to: ids[1])
        await eventually(2, "lamp 2 off") { !self.sim.lamps[1].state.on }
        XCTAssertEqual(sim.lamps[1].commandLog, ["brightness", "turn"])
        XCTAssertEqual(sim.lamps[1].state.brightness, 1)
    }

    func testRGBColour() async throws {
        _ = await driver.discover(timeout: 0.4)
        let orange = RGB(hex: "#FF8000")!
        try await driver.apply(LampChange(power: true, brightness: 50, color: .rgb(orange)), to: ids[0])
        await eventually(2, "rgb colour") { self.sim.lamps[0].state.color == .rgb(orange) }
    }

    func testFetchStateRoundTrip() async throws {
        _ = await driver.discover(timeout: 0.4)
        sim.lamps[0].setState(LampState(on: true, brightness: 42, color: .kelvin(6100)))
        let s = try await driver.fetchState(of: ids[0])
        XCTAssertEqual(s, LampState(on: true, brightness: 42, color: .kelvin(6100)))
        sim.lamps[1].setState(LampState(on: false, brightness: 7, color: .rgb(RGB(r8: 1, g8: 2, b8: 3))))
        let s2 = try await driver.fetchState(of: ids[1])
        XCTAssertEqual(s2, LampState(on: false, brightness: 7, color: .rgb(RGB(r8: 1, g8: 2, b8: 3))))
    }

    func testUnknownLampThrows() async {
        do { try await driver.apply(LampChange(power: true), to: "nope"); XCTFail("should throw") }
        catch { XCTAssertEqual(error as? DriverError, .unknownLamp("nope")) }
    }

    func testSilentLampTimesOut() async throws {
        _ = await driver.discover(timeout: 0.4)
        sim.lamps[0].socket.stop()   // lamp stops answering
        try? await Task.sleep(nanoseconds: 250_000_000)
        do { _ = try await driver.fetchState(of: ids[0]); XCTFail("should time out") }
        catch { XCTAssertTrue(error is DriverError, "\(error)") }
    }

    // MARK: whole pipeline

    func testConductorDrivesSimulatedLampsThroughACall() async throws {
        let lampCfgs = ids.enumerated().map { LampConfig(id: $0.element, name: "L\($0.offset)") }
        let time = ManualTime(mon(14))
        let c = Conductor(config: Defaults.starter(lamps: lampCfgs), driver: driver, time: time, env: testEnv())
        _ = await driver.discover(timeout: 0.4)
        await c.syncFromLamps()
        func tick(_ from: Date, _ seconds: Double) async {
            var t = 0.0
            while t <= seconds { let n = from.addingTimeInterval(t); time.set(n); await c.step(now: n); t += 0.25
                try? await Task.sleep(nanoseconds: 15_000_000) }
        }
        await tick(mon(14), 6)                                  // settle on daylight
        let day = CircadianCurve.standard.sample(at: mon(14, 0, 6), env: testEnv())
        XCTAssertEqual(sim.lamps[0].state.brightness, day.brightness, accuracy: 1.5)
        XCTAssertTrue(sim.lamps[1].state.on)

        time.set(mon(14, 5))
        await c.update { $0.cameraActive = true }
        await tick(mon(14, 5), 3)
        for l in sim.lamps {
            XCTAssertEqual(l.state.brightness, 90, accuracy: 1.01)
            XCTAssertEqual(l.state.color, .kelvin(5000))
        }
    }

    func testConvergesDespiteLossyNetwork() async throws {
        let lampCfgs = ids.enumerated().map { LampConfig(id: $0.element, name: "L\($0.offset)") }
        let time = ManualTime(mon(14))
        var tuning = Conductor.Tuning(); tuning.reconcileInterval = 1
        let c = Conductor(config: Defaults.starter(lamps: lampCfgs), driver: driver, time: time, env: testEnv(), tuning: tuning)
        _ = await driver.discover(timeout: 0.4)
        let want = LampState(on: true, brightness: 90, color: .kelvin(5000))
        sim.dropRate = 0.4
        time.set(mon(14)); await c.step(now: mon(14))
        await c.update { $0.cameraActive = true }
        var now = mon(14)
        for _ in 0..<80 {                                        // one tick per simulated second
            now = now.addingTimeInterval(1); time.set(now); await c.step(now: now)
            try? await Task.sleep(nanoseconds: 20_000_000)
            if sim.lamps.allSatisfy({ !Conductor.drifted($0.state, want) }) { break }
        }
        sim.dropRate = 0
        // converged *within the reconcile tolerance* (±3 % brightness, ±150 K): a lost final fade frame can leave
        // a lamp a hair off target by design — lamps round values, so a tighter bound would cause false "drift".
        for l in sim.lamps {
            XCTAssertFalse(Conductor.drifted(l.state, want), "\(l.state)")
        }
        let dropped = sim.lamps.flatMap(\.commandLog).filter { $0.hasPrefix("dropped") }.count
        XCTAssertGreaterThan(dropped, 0, "test must actually exercise packet loss")
    }
}

// Shared helpers (the LumenCore test target's copies aren't visible here).
final class ManualTime: TimeSource, @unchecked Sendable {
    private let lock = NSLock(); private var t: Date
    init(_ d: Date) { t = d }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return t }
    func set(_ d: Date) { lock.lock(); t = d; lock.unlock() }
}
let testCal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 7200)!; return c }()
func testEnv() -> TimeEnv { TimeEnv(calendar: testCal) }
func mon(_ h: Int, _ m: Int = 0, _ s: Int = 0) -> Date {
    testCal.date(from: DateComponents(year: 2026, month: 6, day: 22, hour: h, minute: m, second: s))!
}
