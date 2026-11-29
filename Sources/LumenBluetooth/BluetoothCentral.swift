import CoreBluetooth
import Foundation
import LumenCore
import LumenGovee

// CoreBluetooth transport for Govee lamps (macOS). NEVER RUN against a real lamp from the authoring sandbox:
// it is conventional CoreBluetooth, but treat the first run as a test. `lumenctl ble scan` / `ble probe`
// exist to check it quickly.

public enum BLEError: Error, CustomStringConvertible {
    case unauthorized, poweredOff, unsupported, notFound, timeout, notConnected, noCharacteristic
    public var description: String {
        switch self {
        case .unauthorized: return "Bluetooth access denied — allow Lumen in System Settings ▸ Privacy & Security ▸ Bluetooth"
        case .poweredOff: return "Bluetooth is turned off"
        case .unsupported: return "this Mac has no Bluetooth LE"
        case .notFound: return "lamp not found nearby (is it powered, in range, and not held by the Govee app on your phone?)"
        case .timeout: return "timed out"
        case .notConnected: return "not connected"
        case .noCharacteristic: return "the Govee control characteristic was not found (different model/firmware?)"
        }
    }
}

public final class BluetoothCentral: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    public static let shared = BluetoothCentral()

    private let queue = DispatchQueue(label: "lumen.bluetooth")
    private var manager: CBCentralManager?
    private let lock = NSLock()
    private var known: [UUID: CBPeripheral] = [:]
    private var found: [UUID: BLEDevice] = [:]
    private var links: [UUID: PeripheralLink] = [:]
    private var stateWaiters: [CheckedContinuation<Void, Error>] = []

    // MARK: Public API

    /// Link for one lamp (cached per peripheral). nil if `identifier` isn't a UUID.
    public func link(for identifier: String) -> BLELink? {
        guard let id = UUID(uuidString: identifier) else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let l = links[id] { return l }
        let l = PeripheralLink(central: self, id: id)
        links[id] = l
        return l
    }

    /// Scan for `seconds` and return everything seen (Govee-looking devices first, strongest signal first).
    public func scan(seconds: Double = 5) async throws -> [BLEDevice] {
        try await waitUntilPoweredOn()
        queue.async { [self] in
            lock.lock(); found = [:]; lock.unlock()
            manager?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        queue.async { [self] in manager?.stopScan() }
        lock.lock(); let all = Array(found.values); lock.unlock()
        return all.sorted { ($0.isGovee ? 0 : 1, -$0.rssi) < ($1.isGovee ? 0 : 1, -$1.rssi) }
    }

    // MARK: Used by PeripheralLink

    func waitUntilPoweredOn() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                if manager == nil {
                    // Creating the manager is what triggers the system Bluetooth permission prompt.
                    manager = CBCentralManager(delegate: self, queue: queue, options: [CBCentralManagerOptionShowPowerAlertKey: true])
                }
                switch manager!.state {
                case .poweredOn: cont.resume()
                case .unauthorized: cont.resume(throwing: BLEError.unauthorized)
                case .poweredOff: cont.resume(throwing: BLEError.poweredOff)
                case .unsupported: cont.resume(throwing: BLEError.unsupported)
                default: stateWaiters.append(cont)       // unknown / resetting: wait for centralManagerDidUpdateState
                }
            }
        }
    }

    /// Find a peripheral by identifier: known cache → system cache → short scan.
    func peripheral(for id: UUID, timeout: TimeInterval = 8) async throws -> CBPeripheral {
        try await waitUntilPoweredOn()
        let deadline = Date().addingTimeInterval(timeout)
        var scanning = false
        while Date() < deadline {
            if let p = lookup(id) {
                if scanning { queue.async { [self] in manager?.stopScan() } }
                return p
            }
            if !scanning {
                scanning = true
                queue.async { [self] in manager?.scanForPeripherals(withServices: nil, options: nil) }
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        if scanning { queue.async { [self] in manager?.stopScan() } }
        throw BLEError.notFound
    }

    private func lookup(_ id: UUID) -> CBPeripheral? {
        lock.lock(); let p = known[id]; lock.unlock()
        if let p { return p }
        let r = queue.sync { manager?.retrievePeripherals(withIdentifiers: [id]).first }
        if let r { lock.lock(); known[id] = r; lock.unlock() }
        return r
    }

    func connect(_ p: CBPeripheral) { queue.async { [self] in manager?.connect(p, options: nil) } }
    func cancel(_ p: CBPeripheral) { queue.async { [self] in manager?.cancelPeripheralConnection(p) } }

    // MARK: CBCentralManagerDelegate (all on `queue`)

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let waiters = stateWaiters
        stateWaiters = []
        for w in waiters {
            switch central.state {
            case .poweredOn: w.resume()
            case .unauthorized: w.resume(throwing: BLEError.unauthorized)
            case .poweredOff: w.resume(throwing: BLEError.poweredOff)
            case .unsupported: w.resume(throwing: BLEError.unsupported)
            default: stateWaiters.append(w)
            }
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
        lock.lock()
        known[peripheral.identifier] = peripheral
        found[peripheral.identifier] = BLEDevice(id: peripheral.identifier.uuidString, name: name, rssi: RSSI.intValue, services: services)
        lock.unlock()
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        link(for: peripheral)?.didConnect(peripheral)
    }
    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        link(for: peripheral)?.finishConnect(.failure(error ?? BLEError.notConnected))
    }
    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        link(for: peripheral)?.didDisconnect()
    }

    private func link(for p: CBPeripheral) -> PeripheralLink? {
        lock.lock(); defer { lock.unlock() }
        return links[p.identifier]
    }
}

/// One lamp over BLE: connect → discover Govee service → write characteristic.
final class PeripheralLink: NSObject, BLELink, CBPeripheralDelegate, @unchecked Sendable {
    private unowned let central: BluetoothCentral
    private let id: UUID
    private let lock = NSLock()
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var connectCont: CheckedContinuation<Void, Error>?

    private let serviceUUID = CBUUID(string: GoveeBLE.serviceUUID)
    private let writeUUID = CBUUID(string: GoveeBLE.writeUUID)
    private let notifyUUID = CBUUID(string: GoveeBLE.notifyUUID)

    init(central: BluetoothCentral, id: UUID) { self.central = central; self.id = id }

    var isConnected: Bool {
        get async {
            lock.lock(); defer { lock.unlock() }
            return peripheral?.state == .connected && writeChar != nil
        }
    }

    func connect() async throws {
        if await isConnected { return }
        let p = try await central.peripheral(for: id)
        lock.lock(); peripheral = p; writeChar = nil; lock.unlock()
        p.delegate = self
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock(); connectCont = cont; lock.unlock()
            central.connect(p)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if self?.finishConnect(.failure(BLEError.timeout)) == true { self?.central.cancel(p) }
            }
        }
    }

    func write(_ frame: Data) async throws {
        lock.lock(); let p = peripheral; let c = writeChar; lock.unlock()
        guard let p, let c, p.state == .connected else { throw BLEError.notConnected }
        p.writeValue(frame, for: c, type: c.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse)
    }

    func disconnect() async {
        lock.lock(); let p = peripheral; writeChar = nil; lock.unlock()
        if let p { central.cancel(p) }
    }

    // MARK: callbacks (central's queue)

    func didConnect(_ p: CBPeripheral) { p.discoverServices([serviceUUID]) }

    func didDisconnect() {
        lock.lock(); writeChar = nil; lock.unlock()
        finishConnect(.failure(BLEError.notConnected))
    }

    @discardableResult
    func finishConnect(_ r: Result<Void, Error>) -> Bool {
        lock.lock(); let c = connectCont; connectCont = nil; lock.unlock()
        guard let c else { return false }
        switch r { case .success: c.resume(); case .failure(let e): c.resume(throwing: e) }
        return true
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { finishConnect(.failure(error)); return }
        guard let s = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else { finishConnect(.failure(BLEError.noCharacteristic)); return }
        peripheral.discoverCharacteristics([writeUUID, notifyUUID], for: s)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error { finishConnect(.failure(error)); return }
        for c in service.characteristics ?? [] {
            if c.uuid == notifyUUID { peripheral.setNotifyValue(true, for: c) }
            if c.uuid == writeUUID { lock.lock(); writeChar = c; lock.unlock() }
        }
        lock.lock(); let ok = writeChar != nil; lock.unlock()
        finishConnect(ok ? .success(()) : .failure(BLEError.noCharacteristic))
    }
}
