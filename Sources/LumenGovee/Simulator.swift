import Foundation
import LumenCore

/// A software Govee lamp speaking the same LAN protocol, for tests, demos and developing without hardware.
/// One `GoveeSimulator` hosts several lamps behind a single "scan" socket (like a LAN with several devices).
public final class GoveeSimulator: @unchecked Sendable {
    public final class Lamp: @unchecked Sendable {
        public let id: String
        public let sku: String
        let socket: UDPSocket
        private let lock = NSLock()
        private var _state = LampState(on: false, brightness: 100, color: .kelvin(4000))
        private var _log: [String] = []
        public var controlPort: UInt16 { socket.port }

        init(id: String, sku: String) throws { self.id = id; self.sku = sku; socket = try UDPSocket(bindPort: 0, reuse: false) }

        public var state: LampState { lock.lock(); defer { lock.unlock() }; return _state }
        public var commandLog: [String] { lock.lock(); defer { lock.unlock() }; return _log }
        func mutate(_ f: (inout LampState) -> Void) { lock.lock(); f(&_state); lock.unlock() }
        func record(_ cmd: String) { lock.lock(); _log.append(cmd); lock.unlock() }
        public func setState(_ s: LampState) { mutate { $0 = s } }   // "someone used the Govee app"
    }

    public let lamps: [Lamp]
    private let scanSocket: UDPSocket
    private let clientPort: UInt16
    private let rngLock = NSLock()
    private var _dropRate = 0.0
    private var _scanCount = 0
    public var scanPort: UInt16 { scanSocket.port }
    /// Number of discovery requests received (to test periodic re-scans).
    public var scanCount: Int { rngLock.lock(); defer { rngLock.unlock() }; return _scanCount }

    /// Fraction (0…1) of incoming control datagrams to silently drop — UDP is lossy on real Wi-Fi.
    public var dropRate: Double {
        get { rngLock.lock(); defer { rngLock.unlock() }; return _dropRate }
        set { rngLock.lock(); _dropRate = newValue; rngLock.unlock() }
    }

    /// - Parameter clientPort: the UDP port replies are sent to (4002 on real networks).
    public init(lamps: [(id: String, sku: String)], clientPort: UInt16 = 4002, scanPort: UInt16 = 0) throws {
        self.clientPort = clientPort
        self.scanSocket = try UDPSocket(bindPort: scanPort)
        self.lamps = try lamps.map { try Lamp(id: $0.id, sku: $0.sku) }
        let scans = scanSocket.datagrams()
        Task.detached { [self] in for await d in scans { handleScan(d) } }
        for lamp in self.lamps {
            let stream = lamp.socket.datagrams()
            Task.detached { [self] in for await d in stream { handleControl(d, lamp) } }
        }
    }

    public func stop() {
        scanSocket.stop()
        lamps.forEach { $0.socket.stop() }
    }

    private func shouldDrop() -> Bool {
        rngLock.lock(); defer { rngLock.unlock() }
        return Double.random(in: 0..<1) < _dropRate
    }

    private func handleScan(_ d: Datagram) {
        guard let root = try? JSONSerialization.jsonObject(with: d.data) as? [String: Any],
              let msg = root["msg"] as? [String: Any], msg["cmd"] as? String == "scan" else { return }
        rngLock.lock(); _scanCount += 1; rngLock.unlock()
        for lamp in lamps {
            let body: [String: Any] = ["ip": "127.0.0.1", "device": lamp.id, "sku": lamp.sku,
                                       "wifiVersionSoft": "1.00.00-sim", "controlPort": Int(lamp.controlPort)]
            let reply: [String: Any] = ["msg": ["cmd": "scan", "data": body]]
            if let data = try? JSONSerialization.data(withJSONObject: reply) {
                try? lamp.socket.send(data, to: d.host, port: clientPort)
            }
        }
    }

    private func handleControl(_ d: Datagram, _ lamp: Lamp) {
        guard let root = try? JSONSerialization.jsonObject(with: d.data) as? [String: Any],
              let msg = root["msg"] as? [String: Any], let cmd = msg["cmd"] as? String else { return }
        let data = msg["data"] as? [String: Any] ?? [:]
        if cmd != "devStatus", shouldDrop() { lamp.record("dropped \(cmd)"); return }
        lamp.record(cmd)
        switch cmd {
        case "turn":
            let v = (data["value"] as? Int) ?? 0
            lamp.mutate { $0.on = v != 0 }
        case "brightness":
            let v = min(100, max(1, (data["value"] as? Int) ?? 1))
            lamp.mutate { $0.brightness = Double(v) }
        case "colorwc":
            let k = (data["colorTemInKelvin"] as? Int) ?? 0
            if k > 0 { lamp.mutate { $0.color = .kelvin(k) } }
            else if let c = data["color"] as? [String: Any] {
                lamp.mutate { $0.color = .rgb(RGB(r8: c["r"] as? Int ?? 0, g8: c["g"] as? Int ?? 0, b8: c["b"] as? Int ?? 0)) }
            }
        case "devStatus":
            let s = lamp.state
            var body: [String: Any] = ["onOff": s.on ? 1 : 0, "brightness": Int(s.brightness.rounded())]
            switch s.color {
            case .kelvin(let k): body["colorTemInKelvin"] = k; body["color"] = ["r": 255, "g": 255, "b": 255]
            case .rgb(let c): body["colorTemInKelvin"] = 0; body["color"] = ["r": c.r8, "g": c.g8, "b": c.b8]
            }
            if let out = try? JSONSerialization.data(withJSONObject: ["msg": ["cmd": "devStatus", "data": body]]) {
                try? lamp.socket.send(out, to: d.host, port: clientPort)
            }
        default: break
        }
    }
}
