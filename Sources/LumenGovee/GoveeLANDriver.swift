import Foundation
import LumenCore

public struct Endpoint: Equatable, Sendable {
    public var host: String
    public var port: UInt16
    public init(_ host: String, _ port: UInt16) { self.host = host; self.port = port }
}

public struct GoveeLANConfig: Sendable {
    /// Port the lamps send their replies to (fixed by Govee's protocol).
    public var listenPort: UInt16 = 4002
    /// Port lamps listen on for scan requests.
    public var scanPort: UInt16 = 4001
    public var multicastGroup = "239.255.255.250"
    /// If non-empty, scan requests go to these unicast endpoints *instead of* multicast (VLANs, tests).
    public var scanTargets: [Endpoint] = []
    /// Minimum spacing between datagrams to one lamp (UDP bursts get dropped).
    public var minimumGap: TimeInterval = 0.06
    public var statusTimeout: TimeInterval = 1.0
    /// Periodic re-scan so a lamp that got a new DHCP address is found again (0 = off).
    public var rescanInterval: TimeInterval = 300
    public init() {}
}

/// Talks Govee's LAN API (UDP/JSON). Lamps are keyed by Govee device id, never by IP.
public actor GoveeLANDriver: LampDriver {
    private struct Waiter { var id: UUID; var cont: CheckedContinuation<GoveeStatus, Error> }

    public nonisolated let capabilities: DriverCapabilities
    private var config: GoveeLANConfig
    private let socket: UDPSocket
    private var devices: [String: GoveeDevice] = [:]
    private var pinnedIPs: [String: String] = [:]          // lamp id → configured IP
    private var waiters: [String: [Waiter]] = [:]          // lamp ip:port → pending status requests
    private var lastSend: [String: Date] = [:]
    private var listening = false
    private var stopped = false
    public private(set) var packetsSent = 0

    public init(config: GoveeLANConfig = GoveeLANConfig()) throws {
        self.config = config
        self.socket = try UDPSocket(bindPort: config.listenPort)
        self.capabilities = DriverCapabilities(minimumCommandInterval: config.minimumGap * 2, supportsFades: true)
    }

    /// The UDP port we actually listen on (differs from 4002 only in tests).
    public nonisolated var listenPort: UInt16 { socket.port }

    public func start() {
        guard !listening else { return }
        listening = true
        let stream = socket.datagrams()
        Task { [weak self] in
            for await d in stream { await self?.handle(d) }
        }
        let interval = config.rescanInterval
        if interval > 0 {
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    guard let self else { return }
                    if await self.stopped { return }
                    await self.rescan()
                }
            }
        }
    }

    public func stop() { stopped = true; socket.stop() }

    /// Fire-and-forget scan; replies update the device table (new IPs are picked up automatically).
    private func rescan() { sendScan(extraIPs: Array(pinnedIPs.values)) }

    /// Replace the unicast scan targets at runtime (Settings → Lamps → manual IP; also used by tests).
    public func setScanTargets(_ targets: [Endpoint]) { config.scanTargets = targets }

    /// Pin lamp ids to known IPs (from config) so unicast discovery works on networks that filter multicast.
    public func register(_ lamps: [LampConfig]) {
        for l in lamps { if let ip = l.ip { pinnedIPs[l.id] = ip } }
    }

    public func knownDevices() -> [GoveeDevice] { devices.values.sorted { $0.id < $1.id } }

    // MARK: Discovery

    /// Broadcast a scan and collect replies for `timeout` seconds.
    @discardableResult
    public func discover(timeout: TimeInterval = 2.0, extraIPs: [String] = []) async -> [GoveeDevice] {
        start()
        // Ask several times: a single multicast datagram over Wi-Fi is easily lost, and with one request per call
        // real lamps were sometimes missed.
        let rounds = 3
        for _ in 0..<rounds {
            sendScan(extraIPs: extraIPs + Array(pinnedIPs.values))
            try? await Task.sleep(nanoseconds: UInt64(timeout / Double(rounds) * 1_000_000_000))
        }
        return knownDevices()
    }

    private func sendScan(extraIPs: [String]) {
        let req = GoveeCodec.scanRequest()
        if config.scanTargets.isEmpty {
            // one multicast send per interface: "default route" multicast breaks with VPNs / several NICs
            let ifaces = NetworkInterfaces.multicastCapableIPv4()
            for iface in (ifaces.isEmpty ? [nil] : ifaces.map(Optional.some)) {
                if let iface { socket.setMulticastInterface(iface) }
                try? socket.send(req, to: config.multicastGroup, port: config.scanPort)
            }
        } else {
            for t in config.scanTargets { try? socket.send(req, to: t.host, port: t.port) }
        }
        for ip in Set(extraIPs) { try? socket.send(req, to: ip, port: config.scanPort) }
    }

    // MARK: LampDriver

    public func apply(_ change: LampChange, to lamp: LampID) async throws {
        let dev = try await device(for: lamp)
        var frames: [Data] = []
        if change.power == true { frames.append(GoveeCodec.turn(true)) }
        if let b = change.brightness { frames.append(GoveeCodec.brightness(b)) }
        if let c = change.color { frames.append(GoveeCodec.color(c)) }
        if change.power == false { frames.append(GoveeCodec.turn(false)) } // dark last: brightness/colour already parked
        for f in frames { try await send(f, to: dev) }
    }

    public func fetchState(of lamp: LampID) async throws -> LampState {
        let dev = try await device(for: lamp)
        var lastError: Error = DriverError.timeout
        for _ in 0..<2 {
            do { return try await queryStatus(dev).lampState } catch { lastError = error }
        }
        // a lamp that stopped answering may have a new IP: forget it so the next call rediscovers
        devices[lamp] = nil
        throw lastError
    }

    // MARK: Internals

    private func device(for lamp: LampID) async throws -> GoveeDevice {
        if let d = devices[lamp] { return d }
        _ = await discover(timeout: 1.2)
        if let d = devices[lamp] { return d }
        throw DriverError.unknownLamp(lamp)
    }

    private func key(_ d: GoveeDevice) -> String { "\(d.ip):\(d.controlPort)" }

    private func send(_ data: Data, to dev: GoveeDevice) async throws {
        let k = key(dev)
        if let last = lastSend[k] {
            let wait = config.minimumGap - Date().timeIntervalSince(last)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        }
        lastSend[k] = Date()
        do { try socket.send(data, to: dev.ip, port: dev.controlPort) }
        catch { throw DriverError.unreachable("\(dev.ip): \(error)") }
        packetsSent += 1
    }

    private func queryStatus(_ dev: GoveeDevice) async throws -> GoveeStatus {
        let id = UUID()
        let k = key(dev)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<GoveeStatus, Error>) in
            waiters[k, default: []].append(Waiter(id: id, cont: cont))
            do { try socket.send(GoveeCodec.statusRequest(), to: dev.ip, port: dev.controlPort); packetsSent += 1 }
            catch { expire(k, id, error: DriverError.unreachable("\(dev.ip)")) ; return }
            let timeout = config.statusTimeout
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                await self?.expire(k, id, error: DriverError.timeout)
            }
        }
    }

    private func expire(_ k: String, _ id: UUID, error: Error) {
        guard var list = waiters[k], let i = list.firstIndex(where: { $0.id == id }) else { return }
        let w = list.remove(at: i)
        waiters[k] = list.isEmpty ? nil : list
        w.cont.resume(throwing: error)
    }

    private func handle(_ d: Datagram) {
        guard let msg = GoveeCodec.decode(d.data) else { return }
        switch msg {
        case .scan(let dev):
            devices[dev.id] = dev
        case .status(let st):
            // replies come from the lamp's IP; match any waiter on that ip
            for (k, list) in waiters where k.hasPrefix(d.host + ":") {
                waiters[k] = nil
                for w in list { w.cont.resume(returning: st) }
            }
        }
    }
}
