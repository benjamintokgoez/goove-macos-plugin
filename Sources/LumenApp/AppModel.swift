import AppKit
import Combine
import LumenBluetooth
import LumenCore
import LumenGovee
import ServiceManagement
import SwiftUI

// AppKit drags in QuickDraw's C struct `ColorSpec`; a module-level alias makes ours win everywhere in the app.
typealias ColorSpec = LumenCore.ColorSpec

/// Owns the Conductor, the Govee driver, persistence and the signal providers; publishes state for SwiftUI.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var config: Config = Defaults.starter()
    @Published private(set) var discovered: [GoveeDevice] = []
    @Published private(set) var bleDevices: [BLEDevice] = []
    @Published private(set) var bleScanning = false
    @Published private(set) var focusInfo = FocusMonitor.Info()
    @Published private(set) var menuBarIcon: NSImage = MenuBarIcon.make(colors: [], paused: false, warning: false)
    @Published var message: String?
    @Published private(set) var launchAtLogin = false
    /// Remembered looks (looks.json).
    @Published private(set) var memory = LookMemory()

    /// `LUMEN_DEMO=1`: pretend lamps and a throw-away config, to try things out without touching anything real.
    let isDemo: Bool

    private let store: ConfigStore
    private var conductor: Conductor?
    private var lan: GoveeLANDriver?
    private var ble: GoveeBLEDriver?
    private var router: RoutingDriver?
    private var signals: SystemSignals?
    private var focus: FocusMonitor?
    private var lastDayStateSave = Date.distantPast
    private var lastSavedDayState: Engine.DayState?
    private var configWatcher: DispatchSourceFileSystemObject?
    private var lastSelfWrite = Date.distantPast
    private var savedMemory = LookMemory()
    private var memorySave: Task<Void, Never>?
    private var quitObserver: NSObjectProtocol?
    private var iconKey = ""
    private var demoWindow: NSWindow?

    init() {
        let environment = ProcessInfo.processInfo.environment
        isDemo = environment["LUMEN_DEMO"] == "1" || environment["LUMEN_SNAPSHOT"] != nil
        let base = isDemo
            ? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("LumenDemo-\(ProcessInfo.processInfo.processIdentifier)")
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lumen", isDirectory: true)
        store = ConfigStore(directory: base)
        launchAtLogin = !isDemo && SMAppService.mainApp.status == .enabled
        // a change made just before quitting must not be lost to the save delay
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushMemory() }
        }
        Task { await bootstrap() }
    }

    // MARK: Start-up

    private func bootstrap() async {
        if isDemo {
            await bootstrapDemo()
            return
        }
        do { config = try store.loadOrCreate() } catch { message = "Could not read config: \(error.localizedDescription)" }
        memory = store.loadLookMemory() ?? LookMemory()
        savedMemory = memory

        // Wi-Fi (LAN) is the default transport; lamps configured as `.bluetooth` are routed to the BLE driver.
        let wifi: LampDriver
        do {
            let d = try GoveeLANDriver()
            lan = d
            wifi = d
            await d.register(config.lamps)
            await d.start()
        } catch {
            wifi = NullDriver()
            message = "Could not open the Govee LAN port (UDP 4002): \(error). Is another instance running?"
        }
        let bluetooth = GoveeBLEDriver { lamp in lamp.bleID.flatMap { BluetoothCentral.shared.link(for: $0) } }
        ble = bluetooth
        let r = RoutingDriver(fallback: wifi, all: [wifi, bluetooth])
        router = r
        await syncRoutes(config)

        let c = Conductor(config: config, driver: r, dayState: store.loadDayState() ?? .init(), memory: memory)
        conductor = c
        await c.beginStartup()
        let sig = SystemSignals(conductor: c)
        sig.watchForQuit()
        signals = sig
        await c.setObserver { [weak self] snap in
            Task { @MainActor in self?.receive(snap) }
        }

        if let lan { await scan(using: lan, firstRun: config.lamps.isEmpty) }

        sig.start()
        let fm = FocusMonitor { [weak self] info in
            Task { @MainActor in self?.receiveFocus(info) }
        }
        fm.start()
        focus = fm

        watchConfigFile()
        Task { await c.run() }
    }

    /// Pretend lamps. Signals (camera, lock …) are real, so you can watch an automation take over.
    private func bootstrapDemo() async {
        let lamps = [LampConfig(id: "DEMO:LEFT", name: "Left"), LampConfig(id: "DEMO:RIGHT", name: "Right")]
        config = Defaults.starter(lamps: lamps)
        try? store.save(config)
        let c = Conductor(config: config, driver: DemoDriver())
        conductor = c
        await c.setObserver { [weak self] snap in
            Task { @MainActor in self?.receive(snap) }
        }
        #if DEBUG
        if let folder = ProcessInfo.processInfo.environment["LUMEN_SNAPSHOT"] {
            // scripted run: no real signals, so only the script decides what happens
            Task { await c.run() }
            await DevSnapshots.run(model: self, conductor: c, into: URL(fileURLWithPath: folder))
            return
        }
        #endif
        let sig = SystemSignals(conductor: c)
        sig.watchForQuit()
        sig.start()
        signals = sig
        Task { await c.run() }
        showDemoWindow()
    }

    private func showDemoWindow() {
        let window = NSWindow(contentViewController: NSHostingController(rootView: StudioRoot().environmentObject(self)))
        window.title = "Lumen Studio (demo)"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.setContentSize(NSSize(width: 1080, height: 800))
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        demoWindow = window
    }

    private func receive(_ snap: Snapshot) {
        snapshot = snap
        if snap.memory != memory {
            memory = snap.memory
            scheduleMemorySave()
        }
        let colors = snap.lamps.compactMap { $0.shown?.displayRGB }
        let warning = snap.lamps.contains { !$0.online }
        // while a look moves, snapshots arrive several times a second: redraw the icon only for visible changes
        let key = colors.map { "\($0.r8 / 12).\($0.g8 / 12).\($0.b8 / 12)" }.joined() + "\(snap.paused)\(warning)"
        if key != iconKey {
            iconKey = key
            menuBarIcon = MenuBarIcon.make(colors: colors, paused: snap.paused, warning: warning)
        }
        if Date().timeIntervalSince(lastDayStateSave) > 30, let c = conductor {
            lastDayStateSave = Date()
            Task { let ds = await c.dayState(); if ds != lastSavedDayState { lastSavedDayState = ds; store.save(dayState: ds) } }
        }
    }

    private func receiveFocus(_ info: FocusMonitor.Info) {
        focusInfo = info
        let state = info.state
        Task { await conductor?.update { $0.focus = state } }
    }

    // MARK: Lamps

    func scan(extraIP: String? = nil) async {
        guard let lan else { return }
        await scan(using: lan, firstRun: false, extraIP: extraIP)
    }

    private func scan(using lan: GoveeLANDriver, firstRun: Bool, extraIP: String? = nil) async {
        discovered = await lan.discover(timeout: 2.5, extraIPs: extraIP.map { [$0] } ?? [])
        if firstRun, !discovered.isEmpty, config.lamps.isEmpty {
            updateConfig { cfg in
                cfg.lamps = discovered.enumerated().map { LampConfig(id: $0.element.id, name: "Lamp \($0.offset + 1)", sku: $0.element.sku, ip: nil) }
            }
        }
        if discovered.isEmpty, config.lamps.isEmpty {
            message = "No Govee lamps found over Wi-Fi. Enable LAN Control in the Govee Home app, or use Bluetooth: Settings → Lamps → Scan Bluetooth."
        } else if message?.hasPrefix("No Govee lamps") == true { message = nil }
    }

    func addLamp(_ d: GoveeDevice) {
        guard !config.lamps.contains(where: { $0.id == d.id }) else { return }
        updateConfig { $0.lamps.append(LampConfig(id: d.id, name: "Lamp \($0.lamps.count + 1)", sku: d.sku)) }
    }

    // MARK: Bluetooth

    /// Tell the router which lamps use Bluetooth (everything else stays on Wi-Fi).
    private func syncRoutes(_ cfg: Config) async {
        guard let ble, let router else { return }
        await ble.configure(lamps: cfg.lamps)
        var routes: [LampID: LampDriver] = [:]
        for l in cfg.lamps where l.usesBluetooth { routes[l.id] = ble }
        await router.setRoutes(routes)
    }

    func scanBluetooth() async {
        if isDemo { message = "Bluetooth is off in the demo."; return }
        bleScanning = true
        defer { bleScanning = false }
        do {
            bleDevices = try await BluetoothCentral.shared.scan(seconds: 5)
            if !bleDevices.contains(where: { $0.isGovee }) {
                message = "No Govee lamp seen over Bluetooth. Is it powered and close by? (The Govee app on a phone can hold the connection.)"
            }
        } catch { message = "Bluetooth: \(error)" }
    }

    func addBluetoothLamp(_ d: BLEDevice) {
        let id = "ble:\(d.id)"
        guard !config.lamps.contains(where: { $0.id == id }) else { return }
        updateConfig {
            $0.lamps.append(LampConfig(id: id, name: "Lamp \($0.lamps.count + 1)", sku: GoveeBLE.sku(fromName: d.name),
                                       transport: .bluetooth, bleID: d.id))
        }
    }

    func identify(_ id: LampID? = nil) { Task { await conductor?.identify(id.map { [$0] }) } }

    // MARK: Remembered looks

    private func scheduleMemorySave() {
        memorySave?.cancel()
        memorySave = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !Task.isCancelled { self?.flushMemory() }
        }
    }

    private func flushMemory() {
        guard memory != savedMemory else { return }
        savedMemory = memory
        store.save(lookMemory: memory)
    }

    func setKeepMode(_ mode: KeepMode) { updateConfig { $0.keepMode = mode } }

    func keepCurrentLook() {
        // "keep" needs somewhere to keep it: switch remembering on first
        let saved = config.keepMode == .off ? updateConfig { $0.keepMode = .today } : nil
        Task { await saved?.value; await conductor?.keepCurrentLook() }
    }

    func restoreLastLook() { Task { await conductor?.restoreLastLook() } }
    func backToAutomatic() { Task { await conductor?.backToAutomatic() } }

    // MARK: Saved scenes

    /// Add a look to your scenes, optionally as the scene an automation uses.
    @discardableResult
    func saveScene(_ look: StudioLook, name: String, symbol: String, useFor ruleID: String?) -> LumenScene {
        let id = config.uniqueID(name)
        let scene = look.scene(id: id, name: name, symbol: symbol, lamps: config.lamps)
        updateConfig { c in
            c.scenes.append(scene)
            if let ruleID, let i = c.rules.firstIndex(where: { $0.id == ruleID }) {
                c.rules[i].sceneID = id
                c.rules[i].enabled = true
            }
        }
        return scene
    }

    func replaceScene(_ id: String, with look: StudioLook) {
        updateConfig { c in
            guard let i = c.scenes.firstIndex(where: { $0.id == id }) else { return }
            c.scenes[i] = look.scene(id: id, name: c.scenes[i].name, symbol: c.scenes[i].symbol, lamps: c.lamps)
        }
    }

    func sceneIsInUse(_ id: String) -> Bool {
        config.rules.contains { $0.sceneID == id } || config.startup?.sceneID == id
    }

    func deleteScene(_ id: String) {
        guard !sceneIsInUse(id) else { return }
        updateConfig { $0.scenes.removeAll { $0.id == id } }
    }

    // MARK: Manual control

    /// Show a scene because you asked for it.
    /// - Parameter remember: false for "try on lamps", which must not replace the remembered look.
    func play(_ scene: LumenScene, name: String? = nil, fade: Double = 1.2, restartMotion: Bool = true,
              remember: Bool = true) {
        Task {
            await conductor?.activate(scene: scene, name: name, transition: Fade(seconds: fade),
                                      remember: remember, restartMotion: restartMotion)
        }
    }

    func unpause() { Task { await conductor?.resume() } }

    func startTimer(scene sceneID: String, minutes: Double, name: String) {
        guard let s = config.scene(sceneID) else { return }
        Task { await conductor?.activate(scene: s, name: name, forSeconds: minutes * 60, clearOnContextChange: false, endCue: .pulse) }
    }

    func adjust(lamp: LampID?, power: Bool? = nil, brightness: Double? = nil, color: ColorSpec? = nil) {
        Task { await conductor?.adjustManual(lamp: lamp, power: power.map { $0 ? .on : .off }, brightness: brightness, color: color) }
    }

    func setAllPower(_ on: Bool) { Task { await conductor?.setAllPower(on) } }

    func pause(minutes: Double?) { Task { await conductor?.pause(forSeconds: minutes.map { $0 * 60 }) } }
    func resume() { Task { await conductor?.resume(); await conductor?.clearOverrides() } }
    func clearOverrides() { Task { await conductor?.clearOverrides() } }

    // MARK: Config editing

    @discardableResult
    func updateConfig(_ mutate: (inout Config) -> Void) -> Task<Void, Never>? {
        var c = config
        mutate(&c)
        guard c != config else { return nil }
        config = c
        lastSelfWrite = Date()
        do { try store.save(c) } catch { message = "Could not save config: \(error.localizedDescription)" }
        let newConfig = c   // a `var` can't be captured by the concurrent Task below
        return Task {
            await lan?.register(newConfig.lamps)
            await syncRoutes(newConfig)
            await conductor?.reload(config: newConfig)
        }
    }

    func binding<T>(_ keyPath: WritableKeyPath<Config, T>) -> Binding<T> {
        Binding(get: { self.config[keyPath: keyPath] }, set: { v in self.updateConfig { $0[keyPath: keyPath] = v } })
    }

    func sceneBinding(_ id: String) -> Binding<LumenScene> {
        Binding(get: { self.config.scene(id) ?? LumenScene(id: id, name: "?", entries: []) },
                set: { new in self.updateConfig { c in if let i = c.scenes.firstIndex(where: { $0.id == id }) { c.scenes[i] = new } } })
    }

    func ruleBinding(_ id: String) -> Binding<Rule> {
        Binding(get: { self.config.rules.first { $0.id == id } ?? Rule(id: id, name: "?", priority: 0, when: .always, sceneID: "off") },
                set: { new in self.updateConfig { c in if let i = c.rules.firstIndex(where: { $0.id == id }) { c.rules[i] = new } } })
    }

    /// Reload when the JSON file is edited in a text editor.
    private func watchConfigFile() {
        let fd = open(store.directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in
            Task { @MainActor in self?.configFileChanged() }   // hop explicitly: the handler itself is not main-actor isolated
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        configWatcher = src
    }

    private func configFileChanged() {
        guard Date().timeIntervalSince(lastSelfWrite) > 1.5,
              let data = try? Data(contentsOf: store.configURL),
              let c = try? ConfigStore.decoder().decode(Config.self, from: data), c != config else { return }
        config = c
        Task { await conductor?.reload(config: c) }
        flash("Reloaded config.json")
    }

    /// Show a short-lived message in the popover.
    private func flash(_ text: String, seconds: Double = 5) {
        message = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if message == text { message = nil }
        }
    }

    // MARK: Misc

    func setLaunchAtLogin(_ on: Bool) {
        if isDemo { message = "Launch at login can't be changed from the demo."; return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { message = "Launch at login failed: \(error.localizedDescription)" }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func revealConfig() { NSWorkspace.shared.activateFileViewerSelecting([store.configURL]) }

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}

// MARK: - Menu-bar icon

enum MenuBarIcon {
    /// Two lamp heads filled with the lamps' current colours (so state is visible without opening the menu).
    static func make(colors: [RGB], paused: Bool, warning: Bool) -> NSImage {
        let size = NSSize(width: 26, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let outline = NSColor.labelColor.withAlphaComponent(paused ? 0.35 : 0.8)
            let heads = colors.isEmpty ? [RGB(r: 0.5, g: 0.5, b: 0.5), RGB(r: 0.5, g: 0.5, b: 0.5)] : Array(colors.prefix(2))
            for (i, c) in heads.enumerated() {
                let x = 2 + CGFloat(i) * 12
                let head = NSBezierPath(ovalIn: NSRect(x: x, y: 7, width: 10, height: 10))
                NSColor(srgbRed: max(0.12, c.r), green: max(0.12, c.g), blue: max(0.12, c.b), alpha: 1).setFill()
                head.fill()
                outline.setStroke(); head.lineWidth = 1; head.stroke()
                let stem = NSBezierPath()
                stem.move(to: NSPoint(x: x + 5, y: 7)); stem.line(to: NSPoint(x: x + 5, y: 2))
                stem.move(to: NSPoint(x: x + 2, y: 1.5)); stem.line(to: NSPoint(x: x + 8, y: 1.5))
                stem.lineWidth = 1.2; stem.stroke()
            }
            if warning {
                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - 6, y: 0, width: 6, height: 6)).fill()
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
