import Foundation
import LumenCore

/// A Govee device as announced in a `scan` response.
public struct GoveeDevice: Equatable, Sendable {
    /// Govee's device id ("1F:80:C5:32:32:36:72:4E") – used as `LampID`, never the IP.
    public var id: String
    public var ip: String
    public var sku: String
    public var wifiVersion: String?
    /// Real lamps always listen on 4003; the simulator announces an extra `controlPort` so several fake
    /// lamps can share 127.0.0.1.
    public var controlPort: UInt16

    public init(id: String, ip: String, sku: String, wifiVersion: String? = nil, controlPort: UInt16 = 4003) {
        self.id = id; self.ip = ip; self.sku = sku; self.wifiVersion = wifiVersion; self.controlPort = controlPort
    }
}

public struct GoveeStatus: Equatable, Sendable {
    public var on: Bool
    public var brightness: Int
    public var color: ColorSpec

    public var lampState: LampState {
        LampState(on: on, brightness: Double(brightness), color: color)
    }
}

public enum GoveeMessage: Equatable, Sendable {
    case scan(GoveeDevice)
    case status(GoveeStatus)
}

/// JSON shapes of Govee's LAN API (see docs/GOVEE.md). Pure functions, no I/O.
public enum GoveeCodec {
    static func encode(cmd: String, data: [String: Any]) -> Data {
        let obj: [String: Any] = ["msg": ["cmd": cmd, "data": data]]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
    }

    public static func scanRequest() -> Data { encode(cmd: "scan", data: ["account_topic": "reserve"]) }
    public static func statusRequest() -> Data { encode(cmd: "devStatus", data: [:]) }
    public static func turn(_ on: Bool) -> Data { encode(cmd: "turn", data: ["value": on ? 1 : 0]) }
    public static func brightness(_ value: Int) -> Data {
        encode(cmd: "brightness", data: ["value": min(100, max(1, value))])
    }

    /// `colorTemInKelvin == 0` selects RGB mode, > 0 selects white temperature (lamp range 2000–9000).
    public static func color(_ c: ColorSpec) -> Data {
        switch c {
        case .kelvin(let k):
            return encode(cmd: "colorwc", data: ["color": ["r": 255, "g": 255, "b": 255],
                                                 "colorTemInKelvin": Kelvin.clamp(k)])
        case .rgb(let v):
            return encode(cmd: "colorwc", data: ["color": ["r": v.r8, "g": v.g8, "b": v.b8],
                                                 "colorTemInKelvin": 0])
        }
    }

    public static func decode(_ data: Data) -> GoveeMessage? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = root["msg"] as? [String: Any],
              let cmd = msg["cmd"] as? String,
              let body = msg["data"] as? [String: Any] else { return nil }
        switch cmd {
        case "scan":
            guard let ip = body["ip"] as? String, let id = body["device"] as? String else { return nil }
            let port = (body["controlPort"] as? Int).flatMap { UInt16(exactly: $0) } ?? 4003
            return .scan(GoveeDevice(id: id, ip: ip, sku: body["sku"] as? String ?? "?",
                                     wifiVersion: body["wifiVersionSoft"] as? String, controlPort: port))
        case "devStatus":
            guard let onOff = number(body["onOff"]), let br = number(body["brightness"]) else { return nil }
            let kelvin = number(body["colorTemInKelvin"]) ?? 0
            let color: ColorSpec
            if kelvin > 0 {
                color = .kelvin(kelvin)
            } else if let c = body["color"] as? [String: Any] {
                color = .rgb(RGB(r8: number(c["r"]) ?? 0, g8: number(c["g"]) ?? 0, b8: number(c["b"]) ?? 0))
            } else { color = .kelvin(4000) }
            return .status(GoveeStatus(on: onOff != 0, brightness: br, color: color))
        default:
            return nil
        }
    }

    private static func number(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        return nil
    }
}
