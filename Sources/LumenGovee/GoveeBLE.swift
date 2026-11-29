import Foundation
import LumenCore

// Govee Bluetooth LE control. IMPORTANT: none of this has been run against a real Govee lamp.
// The frame format below is what community projects (e.g. govee_ble_lights, govee2mqtt) report; details
// differ per model (brightness scale, how colour is addressed on segmented lamps), which is why a
// `GoveeBLEProfile` exists and why `lumenctl ble probe` lets you find out which dialect your lamp speaks.

public enum GoveeBLE {
    public static let serviceUUID = "00010203-0405-0607-0809-0A0B0C0D1910"
    public static let writeUUID = "00010203-0405-0607-0809-0A0B0C0D2B11"
    public static let notifyUUID = "00010203-0405-0607-0809-0A0B0C0D2B10"
    /// Advertised-name prefixes seen on Govee lamps ("ihoment_H6xxx_ABCD", "Govee_H6xxx_ABCD", …).
    public static let namePrefixes = ["ihoment_", "Govee_", "GBK_", "Minger_"]

    public static func looksLikeGovee(name: String?, services: [String]) -> Bool {
        if let n = name, namePrefixes.contains(where: { n.hasPrefix($0) }) { return true }
        return services.contains { $0.caseInsensitiveCompare(serviceUUID) == .orderedSame }
    }

    /// "ihoment_H6076_1A2B" → "H6076"
    public static func sku(fromName name: String?) -> String? {
        guard let name else { return nil }
        return name.split(separator: "_").first { $0.count == 5 && $0.hasPrefix("H") }.map(String.init)
    }
}

public struct BLEDevice: Equatable, Sendable, Identifiable {
    /// CoreBluetooth peripheral identifier (stable per Mac, not the lamp's MAC).
    public var id: String
    public var name: String?
    public var rssi: Int
    public var services: [String]
    public init(id: String, name: String?, rssi: Int, services: [String] = []) {
        self.id = id; self.name = name; self.rssi = rssi; self.services = services
    }
    public var isGovee: Bool { GoveeBLE.looksLikeGovee(name: name, services: services) }
}

/// Which command dialect a lamp speaks.
public struct GoveeBLEProfile: Codable, Equatable, Sendable {
    public enum BrightnessScale: String, Codable, Sendable { case percent, byte }   // 0…100 vs 0…255
    public enum ColorStyle: String, Codable, Sendable { case manual, segmented }
    public enum WhiteStyle: String, Codable, Sendable { case rgbApprox, whiteChannel }

    public var brightness: BrightnessScale
    public var color: ColorStyle
    public var white: WhiteStyle

    public init(brightness: BrightnessScale, color: ColorStyle, white: WhiteStyle) {
        self.brightness = brightness; self.color = color; self.white = white
    }

    /// RGBIC / LuminBlend-style lamps: colour addressed per segment ("all segments" mask).
    public static let segmented = GoveeBLEProfile(brightness: .percent, color: .segmented, white: .rgbApprox)
    /// Older single-zone lamps.
    public static let manual = GoveeBLEProfile(brightness: .byte, color: .manual, white: .whiteChannel)
    public static let manualPercent = GoveeBLEProfile(brightness: .percent, color: .manual, white: .whiteChannel)

    public static func preset(_ name: String?) -> GoveeBLEProfile {
        switch name {
        case "manual": return .manual
        case "manual-percent": return .manualPercent
        default: return .segmented   // best guess for a segmented RGBICWW floor lamp
        }
    }
    public static let presetNames = ["segmented", "manual", "manual-percent"]
}

/// 20-byte frames: 19 bytes of command + XOR checksum.
public enum GoveeBLECodec {
    public static func frame(_ payload: [UInt8]) -> Data {
        precondition(payload.count <= 19)
        var b = payload + [UInt8](repeating: 0, count: 19 - payload.count)
        b.append(b.reduce(0, ^))
        return Data(b)
    }

    public static func isValid(_ d: Data) -> Bool {
        d.count == 20 && d.dropLast().reduce(0, ^) == d.last
    }

    public static func power(_ on: Bool) -> Data { frame([0x33, 0x01, on ? 1 : 0]) }

    public static func brightness(percent: Int, profile: GoveeBLEProfile) -> Data {
        let p = min(100, max(1, percent))
        let v = profile.brightness == .percent ? p : Int((Double(p) * 255 / 100).rounded())
        return frame([0x33, 0x04, UInt8(v)])
    }

    public static func rgb(_ c: RGB, profile: GoveeBLEProfile) -> Data {
        let (r, g, b) = (UInt8(c.r8), UInt8(c.g8), UInt8(c.b8))
        switch profile.color {
        case .manual: return frame([0x33, 0x05, 0x02, r, g, b])
        case .segmented: return frame([0x33, 0x05, 0x15, 0x01, r, g, b, 0, 0, 0, 0, 0, 0xFF, 0x7F])
        }
    }

    public static func kelvin(_ k: Int, profile: GoveeBLEProfile) -> Data {
        let tint = Kelvin.rgb(Double(Kelvin.clamp(k)))
        switch profile.white {
        case .rgbApprox: return rgb(tint, profile: profile)
        case .whiteChannel: return frame([0x33, 0x05, 0x02, 0xFF, 0xFF, 0xFF, 0x01, UInt8(tint.r8), UInt8(tint.g8), UInt8(tint.b8)])
        }
    }

    /// Frames for a change, ordered like the LAN driver: power-on first, power-off last.
    public static func frames(for c: LampChange, profile: GoveeBLEProfile) -> [Data] {
        var out: [Data] = []
        if c.power == true { out.append(power(true)) }
        if let b = c.brightness { out.append(brightness(percent: b, profile: profile)) }
        if let col = c.color {
            switch col {
            case .kelvin(let k): out.append(kelvin(k, profile: profile))
            case .rgb(let v): out.append(rgb(v, profile: profile))
            }
        }
        if c.power == false { out.append(power(false)) }
        return out
    }

    /// Decode a command frame (used by the simulator and tests; mirrors `frames(for:)`).
    public enum Command: Equatable, Sendable {
        case power(Bool)
        case brightness(raw: Int)
        case rgb(r: Int, g: Int, b: Int, segmented: Bool)
        case whiteTint(r: Int, g: Int, b: Int)
    }

    public static func decode(_ d: Data) -> Command? {
        guard isValid(d) else { return nil }
        let b = [UInt8](d)
        guard b[0] == 0x33 else { return nil }
        switch b[1] {
        case 0x01: return .power(b[2] != 0)
        case 0x04: return .brightness(raw: Int(b[2]))
        case 0x05:
            if b[2] == 0x15 { return .rgb(r: Int(b[4]), g: Int(b[5]), b: Int(b[6]), segmented: true) }
            if b[2] == 0x02 {
                if b[6] == 0x01 && b[3] == 0xFF && b[4] == 0xFF && b[5] == 0xFF { return .whiteTint(r: Int(b[7]), g: Int(b[8]), b: Int(b[9])) }
                return .rgb(r: Int(b[3]), g: Int(b[4]), b: Int(b[5]), segmented: false)
            }
            return nil
        default: return nil
        }
    }
}

// MARK: - Link abstraction (CoreBluetooth on macOS, simulator in tests)

public protocol BLELink: Sendable {
    func connect() async throws
    func write(_ frame: Data) async throws
    func disconnect() async
    var isConnected: Bool { get async }
}

/// Govee lamps over Bluetooth LE: no Wi-Fi, no cloud. Lazy-connects, spaces writes, and can't read state back,
/// so `fetchState` reports "reachable, state unknown" (`DriverError.stateUnknown`) until something was sent.
public actor GoveeBLEDriver: LampDriver {
    private struct Entry { var link: BLELink; var profile: GoveeBLEProfile; var last: LampState? }

    public nonisolated let capabilities = DriverCapabilities(minimumCommandInterval: 0.1, supportsFades: true)
    private let linkProvider: @Sendable (LampConfig) -> BLELink?
    private var entries: [LampID: Entry] = [:]
    private var lastWrite: [LampID: Date] = [:]
    private let writeGap: TimeInterval

    public init(writeGap: TimeInterval = 0.03, linkProvider: @escaping @Sendable (LampConfig) -> BLELink?) {
        self.linkProvider = linkProvider
        self.writeGap = writeGap
    }

    /// (Re)build entries for the lamps configured with `.bluetooth`; keeps existing links for unchanged lamps.
    public func configure(lamps: [LampConfig]) {
        var next: [LampID: Entry] = [:]
        for l in lamps where l.usesBluetooth {
            if let old = entries[l.id] { next[l.id] = Entry(link: old.link, profile: GoveeBLEProfile.preset(l.bleProfile), last: old.last); continue }
            if let link = linkProvider(l) { next[l.id] = Entry(link: link, profile: GoveeBLEProfile.preset(l.bleProfile), last: nil) }
        }
        entries = next
    }

    public func apply(_ change: LampChange, to lamp: LampID) async throws {
        guard let e = entries[lamp] else { throw DriverError.unknownLamp(lamp) }
        do {
            if !(await e.link.isConnected) { try await e.link.connect() }
            for f in GoveeBLECodec.frames(for: change, profile: e.profile) {
                if let last = lastWrite[lamp] {
                    let wait = writeGap - Date().timeIntervalSince(last)
                    if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                }
                lastWrite[lamp] = Date()
                try await e.link.write(f)
            }
        } catch {
            await e.link.disconnect()          // next apply reconnects from scratch
            throw DriverError.unreachable("\(lamp): \(error)")
        }
        var s = e.last ?? LampState(on: change.power ?? true, brightness: 100, color: change.color ?? .kelvin(4000))
        if let p = change.power { s.on = p }
        if let b = change.brightness { s.brightness = Double(b) }
        if let c = change.color { s.color = c }
        entries[lamp]?.last = s
    }

    public func fetchState(of lamp: LampID) async throws -> LampState {
        guard let e = entries[lamp] else { throw DriverError.unknownLamp(lamp) }
        do {
            if !(await e.link.isConnected) { try await e.link.connect() }
        } catch { throw DriverError.unreachable("\(lamp): \(error)") }
        if let s = e.last { return s }
        throw DriverError.stateUnknown
    }
}

// MARK: - Simulated Bluetooth lamp (tests, demos)

/// Parses the frames it receives like a real lamp would and records what it was told to do.
public final class SimulatedBLELamp: BLELink, @unchecked Sendable {
    private let lock = NSLock()
    private var connected = false
    private var _state = LampState(on: false, brightness: 100, color: .kelvin(4000))
    private var _frames: [Data] = []
    private var _connects = 0
    private var _failNextWrites = 0
    private var _failConnect = false
    public let profile: GoveeBLEProfile

    public init(profile: GoveeBLEProfile = .segmented) { self.profile = profile }

    public var state: LampState { lock.lock(); defer { lock.unlock() }; return _state }
    public var frames: [Data] { lock.lock(); defer { lock.unlock() }; return _frames }
    public var connectCount: Int { lock.lock(); defer { lock.unlock() }; return _connects }
    public func failNextWrites(_ n: Int) { lock.lock(); _failNextWrites = n; lock.unlock() }
    public func setConnectFails(_ v: Bool) { lock.lock(); _failConnect = v; lock.unlock() }

    public var isConnected: Bool { get async { lock.lock(); defer { lock.unlock() }; return connected } }

    public func connect() async throws {
        lock.lock(); defer { lock.unlock() }
        if _failConnect { throw DriverError.unreachable("simulated connect failure") }
        connected = true; _connects += 1
    }
    public func disconnect() async { lock.lock(); connected = false; lock.unlock() }

    public func write(_ frame: Data) async throws {
        lock.lock(); defer { lock.unlock() }
        guard connected else { throw DriverError.unreachable("not connected") }
        if _failNextWrites > 0 { _failNextWrites -= 1; connected = false; throw DriverError.unreachable("simulated write failure") }
        _frames.append(frame)
        switch GoveeBLECodec.decode(frame) {
        case .power(let on)?: _state.on = on
        case .brightness(let raw)?:
            _state.brightness = Double(profile.brightness == .percent ? raw : Int((Double(raw) * 100 / 255).rounded()))
        case .rgb(let r, let g, let b, _)?: _state.color = .rgb(RGB(r8: r, g8: g, b8: b))
        case .whiteTint(let r, let g, let b)?: _state.color = .rgb(RGB(r8: r, g8: g, b8: b))   // lamp shows the tint; we can't read "kelvin" back
        case nil: break
        }
    }
}
