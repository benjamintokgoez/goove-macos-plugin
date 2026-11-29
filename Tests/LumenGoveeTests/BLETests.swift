import XCTest
@testable import LumenCore
@testable import LumenGovee

final class BLECodecTests: XCTestCase {
    func hex(_ d: Data) -> String { d.map { String(format: "%02X", $0) }.joined(separator: " ") }

    func testPowerFramesMatchTheKnownVectors() {
        // 33 01 01 00…00 33  (XOR of 33,01,01 = 33)  and  33 01 00 00…00 32
        XCTAssertEqual(hex(GoveeBLECodec.power(true)), "33 01 01 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 33")
        XCTAssertEqual(hex(GoveeBLECodec.power(false)), "33 01 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 32")
    }

    func testEveryFrameIs20BytesWithValidChecksum() {
        let p = GoveeBLEProfile.segmented
        for d in [GoveeBLECodec.power(true), GoveeBLECodec.brightness(percent: 55, profile: p),
                  GoveeBLECodec.rgb(RGB(r8: 255, g8: 128, b8: 7), profile: p),
                  GoveeBLECodec.kelvin(2700, profile: .manual), GoveeBLECodec.kelvin(6500, profile: p)] {
            XCTAssertEqual(d.count, 20); XCTAssertTrue(GoveeBLECodec.isValid(d), hex(d))
        }
        var bad = GoveeBLECodec.power(true); bad[19] ^= 0xFF
        XCTAssertFalse(GoveeBLECodec.isValid(bad))
    }

    func testBrightnessScalesPerProfile() {
        XCTAssertEqual(GoveeBLECodec.decode(GoveeBLECodec.brightness(percent: 50, profile: .segmented)), .brightness(raw: 50))
        XCTAssertEqual(GoveeBLECodec.decode(GoveeBLECodec.brightness(percent: 50, profile: .manual)), .brightness(raw: 128))
        XCTAssertEqual(GoveeBLECodec.decode(GoveeBLECodec.brightness(percent: 0, profile: .segmented)), .brightness(raw: 1), "clamped to ≥ 1 %")
        XCTAssertEqual(GoveeBLECodec.decode(GoveeBLECodec.brightness(percent: 400, profile: .manual)), .brightness(raw: 255))
    }

    func testColourDialects() {
        let c = RGB(r8: 10, g8: 20, b8: 30)
        XCTAssertEqual(GoveeBLECodec.decode(GoveeBLECodec.rgb(c, profile: .manual)), .rgb(r: 10, g: 20, b: 30, segmented: false))
        XCTAssertEqual(GoveeBLECodec.decode(GoveeBLECodec.rgb(c, profile: .segmented)), .rgb(r: 10, g: 20, b: 30, segmented: true))
        XCTAssertTrue(hex(GoveeBLECodec.rgb(c, profile: .segmented)).hasPrefix("33 05 15 01 0A 14 1E"))
        // white via the tint channel (manual) or approximated through RGB (segmented default)
        if case .whiteTint? = GoveeBLECodec.decode(GoveeBLECodec.kelvin(3000, profile: .manual)) {} else { XCTFail("expected tint frame") }
        if case .rgb? = GoveeBLECodec.decode(GoveeBLECodec.kelvin(3000, profile: .segmented)) {} else { XCTFail("expected rgb frame") }
    }

    func testFrameOrderingMatchesTheLANDriver() {
        let on = GoveeBLECodec.frames(for: LampChange(power: true, brightness: 80, color: .kelvin(5000)), profile: .segmented).map { GoveeBLECodec.decode($0) }
        XCTAssertEqual(on.first, .power(true)); XCTAssertEqual(on.count, 3)
        let off = GoveeBLECodec.frames(for: LampChange(power: false, brightness: 1), profile: .segmented).map { GoveeBLECodec.decode($0) }
        XCTAssertEqual(off, [.brightness(raw: 1), .power(false)], "park at 1 %, power off last")
    }

    func testNameParsing() {
        XCTAssertTrue(GoveeBLE.looksLikeGovee(name: "ihoment_H6076_1A2B", services: []))
        XCTAssertTrue(GoveeBLE.looksLikeGovee(name: nil, services: [GoveeBLE.serviceUUID.lowercased()]))
        XCTAssertFalse(GoveeBLE.looksLikeGovee(name: "AirPods", services: []))
        XCTAssertEqual(GoveeBLE.sku(fromName: "ihoment_H6076_1A2B"), "H6076")
        XCTAssertNil(GoveeBLE.sku(fromName: "Something"))
    }

    func testPresets() {
        XCTAssertEqual(GoveeBLEProfile.preset(nil), .segmented)
        XCTAssertEqual(GoveeBLEProfile.preset("manual"), .manual)
        XCTAssertEqual(GoveeBLEProfile.preset("nonsense"), .segmented)
    }
}

final class BLEDriverTests: XCTestCase {
    func make(_ lamps: [(String, SimulatedBLELamp)]) async -> GoveeBLEDriver {
        let byID = Dictionary(uniqueKeysWithValues: lamps.map { ($0.0, $0.1) })
        let d = GoveeBLEDriver(writeGap: 0.001) { cfg in byID[cfg.id] }
        await d.configure(lamps: lamps.map { LampConfig(id: $0.0, name: $0.0, transport: .bluetooth, bleID: "x") })
        return d
    }

    func testLazyConnectAndApply() async throws {
        let lamp = SimulatedBLELamp()
        let d = await make([("A", lamp)])
        XCTAssertEqual(lamp.connectCount, 0, "nothing connects until needed")
        try await d.apply(LampChange(power: true, brightness: 70, color: .rgb(RGB(r8: 255, g8: 0, b8: 0))), to: "A")
        XCTAssertEqual(lamp.connectCount, 1)
        XCTAssertTrue(lamp.state.on); XCTAssertEqual(lamp.state.brightness, 70)
        XCTAssertEqual(lamp.state.color, .rgb(RGB(r8: 255, g8: 0, b8: 0)))
        try await d.apply(LampChange(brightness: 20), to: "A")
        XCTAssertEqual(lamp.connectCount, 1, "connection is reused")
    }

    func testReconnectsAfterWriteFailure() async throws {
        let lamp = SimulatedBLELamp()
        let d = await make([("A", lamp)])
        try await d.apply(LampChange(power: true), to: "A")
        lamp.failNextWrites(1)
        do { try await d.apply(LampChange(brightness: 30), to: "A"); XCTFail("should throw") }
        catch { XCTAssertTrue(error is DriverError) }
        try await d.apply(LampChange(brightness: 30), to: "A")      // reconnects transparently
        XCTAssertEqual(lamp.state.brightness, 30)
        XCTAssertEqual(lamp.connectCount, 2)
    }

    func testStateUnknownUntilFirstCommandThenLastCommanded() async throws {
        let lamp = SimulatedBLELamp()
        let d = await make([("A", lamp)])
        do { _ = try await d.fetchState(of: "A"); XCTFail("state is unknown at first") }
        catch { XCTAssertEqual(error as? DriverError, .stateUnknown) }
        try await d.apply(LampChange(power: true, brightness: 40, color: .kelvin(3000)), to: "A")
        let s = try await d.fetchState(of: "A")
        XCTAssertEqual(s.brightness, 40); XCTAssertTrue(s.on); XCTAssertEqual(s.color, .kelvin(3000))
    }

    func testUnreachableLamp() async {
        let lamp = SimulatedBLELamp(); lamp.setConnectFails(true)
        let d = await make([("A", lamp)])
        do { try await d.apply(LampChange(power: true), to: "A"); XCTFail() }
        catch { if case .unreachable? = error as? DriverError {} else { XCTFail("\(error)") } }
        do { _ = try await d.fetchState(of: "A"); XCTFail() }
        catch { if case .unreachable? = error as? DriverError {} else { XCTFail("\(error)") } }
    }

    func testOnlyBluetoothLampsAreHandled() async {
        let d = GoveeBLEDriver { _ in SimulatedBLELamp() }
        await d.configure(lamps: [LampConfig(id: "wifi-lamp", name: "x")])
        do { try await d.apply(LampChange(power: true), to: "wifi-lamp"); XCTFail() }
        catch { XCTAssertEqual(error as? DriverError, .unknownLamp("wifi-lamp")) }
    }

    // MARK: through the Conductor and the router (one Wi-Fi lamp + one Bluetooth lamp)

    func testConductorDrivesMixedWifiAndBluetoothLamps() async throws {
        var gcfg = GoveeLANConfig(); gcfg.listenPort = 0; gcfg.minimumGap = 0.005; gcfg.statusTimeout = 0.3; gcfg.rescanInterval = 0
        let lan = try GoveeLANDriver(config: gcfg)
        let sim = try GoveeSimulator(lamps: [("WIFI:1", "H6xxx")], clientPort: lan.listenPort)
        defer { sim.stop() }
        await lan.setScanTargets([Endpoint("127.0.0.1", sim.scanPort)])
        _ = await lan.discover(timeout: 0.4)

        let bleLamp = SimulatedBLELamp()
        let ble = GoveeBLEDriver(writeGap: 0.001) { _ in bleLamp }
        let lamps = [LampConfig(id: "WIFI:1", name: "Left"),
                     LampConfig(id: "ble:1", name: "Right", transport: .bluetooth, bleID: "uuid-1")]
        await ble.configure(lamps: lamps)
        let router = RoutingDriver(fallback: lan, all: [lan, ble])
        await router.setRoutes(["ble:1": ble])
        XCTAssertEqual(router.capabilities.minimumCommandInterval, 0.1, accuracy: 0.001)

        let time = ManualTime(mon(14))
        let c = Conductor(config: Defaults.starter(lamps: lamps), driver: router, time: time, env: testEnv())
        await c.syncFromLamps()        // BLE reports stateUnknown → must not be treated as offline
        await c.step(now: mon(14))
        time.set(mon(14, 1)); await c.update { $0.cameraActive = true }
        var t = mon(14, 1)
        for _ in 0..<14 { t = t.addingTimeInterval(0.25); time.set(t); await c.step(now: t); try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(sim.lamps[0].state.brightness, 90, accuracy: 1.01)
        XCTAssertEqual(sim.lamps[0].state.color, .kelvin(5000))
        XCTAssertEqual(bleLamp.state.brightness, 90, accuracy: 1.01, "the Bluetooth lamp follows the same scene")
        XCTAssertTrue(bleLamp.state.on)
    }
}

final class LampConfigCompatTests: XCTestCase {
    func testOldConfigWithoutTransportFieldsStillDecodes() throws {
        let json = #"{"id":"AA:BB","name":"Left","sku":"H6xxx"}"#
        let l = try JSONDecoder().decode(LampConfig.self, from: Data(json.utf8))
        XCTAssertNil(l.transport); XCTAssertFalse(l.usesBluetooth); XCTAssertNil(l.bleID)
    }
    func testBluetoothLampRoundTrips() throws {
        let l = LampConfig(id: "ble:1", name: "Desk", sku: "H6076", transport: .bluetooth, bleID: "UUID", bleProfile: "segmented")
        XCTAssertEqual(try JSONDecoder().decode(LampConfig.self, from: JSONEncoder().encode(l)), l)
    }
}
