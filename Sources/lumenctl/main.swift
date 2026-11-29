import Foundation
import LumenCore
import LumenGovee
#if canImport(LumenBluetooth)
import LumenBluetooth
#endif

// lumenctl – developer/diagnostic CLI for Lumen.  `lumenctl help` for usage.

struct Args {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []

    init(_ raw: [String]) {
        var i = 0
        let valued: Set<String> = ["config", "time", "date", "focus", "idle", "app", "first-activity", "ip", "timeout",
                                   "brightness", "kelvin", "rgb", "lat", "lon", "profile", "seconds"]
        while i < raw.count {
            let a = raw[i]
            if a.hasPrefix("--") {
                let name = String(a.dropFirst(2))
                if valued.contains(name), i + 1 < raw.count { options[name] = raw[i + 1]; i += 1 } else { flags.insert(name) }
            } else { positional.append(a) }
            i += 1
        }
    }
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("error: \(msg)\n".utf8))
    exit(1)
}

func defaultConfigURL() -> URL {
    #if os(macOS)
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    #else
    let base = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config")
    #endif
    return base.appendingPathComponent("Lumen/config.json")
}

func loadConfig(_ args: Args) -> Config {
    if let path = args.options["config"] {
        guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
        do { return try ConfigStore.decoder().decode(Config.self, from: data) } catch { fail("bad config: \(error)") }
    }
    if let data = FileManager.default.contents(atPath: defaultConfigURL().path),
       let c = try? ConfigStore.decoder().decode(Config.self, from: data) { return c }
    return Defaults.starter()
}

func parseHM(_ s: String) -> (Int, Int)? {
    let p = s.split(separator: ":").compactMap { Int($0) }
    return p.count == 2 && (0..<24).contains(p[0]) && (0..<60).contains(p[1]) ? (p[0], p[1]) : nil
}

func fmt(_ d: Date, _ f: String = "EEE yyyy-MM-dd HH:mm:ss") -> String {
    let df = DateFormatter(); df.dateFormat = f; return df.string(from: d)
}

func describe(_ s: LampState) -> String {
    guard s.on else { return "off" }
    let c: String
    switch s.color { case .kelvin(let k): c = "\(k) K"; case .rgb(let r): c = r.hex }
    return "\(Int(s.brightness.rounded()))% \(c)"
}

func bar(_ s: LampState?, width: Int = 10) -> String {
    guard let s, s.on else { return "▕" + String(repeating: "░", count: width) + "▏" }
    let n = max(1, Int((s.brightness / 100 * Double(width)).rounded()))
    return "▕" + String(repeating: "█", count: n) + String(repeating: "░", count: width - n) + "▏"
}

// MARK: - commands

func cmdHelp() {
    print("""
    lumenctl – Lumen developer CLI

      scan   [--ip A.B.C.D] [--timeout S]          discover Govee lamps (LAN API)
      status <device-id|ip>                         read a lamp's state
      set    <device-id|ip> [--on|--off] [--brightness 1-100] [--kelvin 2000-9000 | --rgb #RRGGBB]
      eval   [--time HH:MM] [--date YYYY-MM-DD] [--camera] [--mic] [--focus NAME] [--locked] [--asleep]
             [--idle SECONDS] [--app BUNDLE_ID] [--first-activity HH:MM] [--config FILE]
                                                    dry-run the rules: who wins and why
      curve  [--config FILE] [--lat N --lon N]      print the daylight curve for a day
      check  [--config FILE]                        validate a config file
      init   [--config FILE]                        write the starter config
      demo   [--day]                                run the full pipeline against simulated lamps

      ble scan  [--seconds S]                       (macOS) list Bluetooth devices; Govee lamps are marked
      ble probe <peripheral-id>                     (macOS) 9 test commands to find your lamp's Bluetooth dialect
      ble set   <peripheral-id> [--on|--off] [--brightness 1-100] [--kelvin K | --rgb #RRGGBB]
                [--profile segmented|manual|manual-percent]

    Config default: \(defaultConfigURL().path)
    """)
}

func cmdScan(_ a: Args) async {
    var cfg = GoveeLANConfig()
    if let ip = a.options["ip"] { cfg.scanTargets = [Endpoint(ip, cfg.scanPort)] }
    let driver: GoveeLANDriver
    do { driver = try GoveeLANDriver(config: cfg) } catch { fail("cannot open UDP port \(cfg.listenPort): \(error)\n(is the Lumen app or another tool already running with exclusive access?)") }
    let timeout = Double(a.options["timeout"] ?? "") ?? 3
    print("Scanning for \(timeout)s …")
    let found = await driver.discover(timeout: timeout)
    if found.isEmpty {
        print("""
        No Govee devices answered. Checklist:
          • Govee Home app → lamp → ⚙ → LAN Control must be ON (and the model must support it)
          • macOS: System Settings → Privacy & Security → Local Network → allow your terminal/Lumen
          • Router/AP client isolation or multicast filtering → try: lumenctl scan --ip <lamp ip>
        """)
        exit(2)
    }
    print("Found \(found.count) device(s):")
    for d in found { print("  \(d.id)  \(d.ip)  \(d.sku)  wifi \(d.wifiVersion ?? "?")") }
    await driver.stop()
}

func resolveDevice(_ driver: GoveeLANDriver, _ key: String) async -> GoveeDevice? {
    let found = await driver.discover(timeout: 2.5, extraIPs: key.contains(":") ? [] : [key])
    return found.first { $0.id.lowercased() == key.lowercased() || $0.ip == key }
}

func cmdStatus(_ a: Args) async {
    guard let key = a.positional.dropFirst().first else { fail("usage: lumenctl status <device-id|ip>") }
    let driver = try! GoveeLANDriver()
    guard let dev = await resolveDevice(driver, key) else { fail("no device '\(key)' found (try `lumenctl scan`)") }
    do { print("\(dev.id) @ \(dev.ip): \(describe(try await driver.fetchState(of: dev.id)))") } catch { fail("\(error)") }
    await driver.stop()
}

func cmdSet(_ a: Args) async {
    guard let key = a.positional.dropFirst().first else { fail("usage: lumenctl set <device-id|ip> [options]") }
    let driver = try! GoveeLANDriver()
    guard let dev = await resolveDevice(driver, key) else { fail("no device '\(key)' found (try `lumenctl scan`)") }
    var change = LampChange()
    if a.flags.contains("on") { change.power = true }
    if a.flags.contains("off") { change.power = false }
    if let b = a.options["brightness"].flatMap(Int.init) { change.brightness = b }
    if let k = a.options["kelvin"].flatMap(Int.init) { change.color = .kelvin(k) }
    if let h = a.options["rgb"], let c = RGB(hex: h) { change.color = .rgb(c) }
    if change.isEmpty { fail("nothing to set") }
    do { try await driver.apply(change, to: dev.id); print("sent \(change) to \(dev.id)") } catch { fail("\(error)") }
    try? await Task.sleep(nanoseconds: 300_000_000)
    if let s = try? await driver.fetchState(of: dev.id) { print("lamp now: \(describe(s))") }
    await driver.stop()
}

func cmdEval(_ a: Args) {
    var cfg = loadConfig(a)
    if let lat = a.options["lat"].flatMap(Double.init), let lon = a.options["lon"].flatMap(Double.init) {
        cfg.location = GeoLocation(latitude: lat, longitude: lon)
    }
    if cfg.lamps.isEmpty { cfg.lamps = [LampConfig(id: "A", name: "Lamp A"), LampConfig(id: "B", name: "Lamp B")] }
    let cal = Calendar.current
    var day = Date()
    if let ds = a.options["date"] {
        let p = ds.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, let d = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { fail("--date YYYY-MM-DD") }
        day = d
    }
    func at(_ hm: (Int, Int)) -> Date { cal.date(bySettingHour: hm.0, minute: hm.1, second: 0, of: day)! }
    let now: Date
    if let t = a.options["time"] { guard let hm = parseHM(t) else { fail("--time HH:MM") }; now = at(hm) } else { now = Date() }

    var engine = Engine(config: cfg, env: TimeEnv(calendar: cal, location: cfg.location))
    func facts(_ when: Date) -> Facts {
        var f = Facts(now: when)
        f.cameraActive = a.flags.contains("camera")
        f.microphoneActive = a.flags.contains("mic")
        if let n = a.options["focus"] { f.focus = FocusStatus(isActive: true, name: n) }
        f.screenLocked = a.flags.contains("locked")
        f.systemAsleep = a.flags.contains("asleep")
        f.idleSeconds = Double(a.options["idle"] ?? "") ?? 0
        f.frontmostBundleID = a.options["app"]
        return f
    }
    if let fa = a.options["first-activity"] {
        guard let hm = parseHM(fa) else { fail("--first-activity HH:MM") }
        var f = Facts(now: at(hm)); f.idleSeconds = 0   // you sat down, unlocked, awake
        _ = engine.evaluate(f)
    }
    let d = engine.evaluate(facts(now))
    print("Time:        \(fmt(now, "EEE yyyy-MM-dd HH:mm"))")
    print("Winner:      \(d.reason)")
    print("Source:      \(d.source)")
    print("Active:      \(d.activeRuleIDs.isEmpty ? "(none)" : d.activeRuleIDs.joined(separator: ", "))")
    print("Daylight:    \(Int(d.daylight.kelvin.rounded())) K, \(Int(d.daylight.brightness.rounded()))%")
    if let s = d.scene {
        print("Scene:       \(s.name)   (fade \(d.transition.seconds)s)")
        for l in cfg.lamps {
            let st = s.resolve(for: l.id, current: LampState(on: true, brightness: 50, color: .kelvin(4000)), daylight: d.daylight)
            print("  \(l.name.padding(toLength: 10, withPad: " ", startingAt: 0)) \(st.map(describe) ?? "(unchanged)")")
        }
    } else { print("Scene:       (paused – lamps untouched)") }
}

func cmdCurve(_ a: Args) {
    var cfg = loadConfig(a)
    if let lat = a.options["lat"].flatMap(Double.init), let lon = a.options["lon"].flatMap(Double.init) {
        cfg.location = GeoLocation(latitude: lat, longitude: lon)
    }
    let env = TimeEnv(location: cfg.location)
    let cal = env.calendar
    let day = cal.startOfDay(for: Date())
    let sun = env.sun(on: day)
    print("Daylight curve (sunrise \(formatMinutes(sun.sunrise)), sunset \(formatMinutes(sun.sunset)))")
    for m in stride(from: 0, to: 1440, by: 30) {
        let t = cal.date(byAdding: .minute, value: m, to: day)!
        let s = cfg.curve.sample(at: t, env: env)
        let n = Int((s.brightness / 100 * 40).rounded())
        print("\(formatMinutes(Double(m)))  \(String(Int(s.kelvin.rounded())).padding(toLength: 5, withPad: " ", startingAt: 0))K \(String(Int(s.brightness.rounded())).padding(toLength: 3, withPad: " ", startingAt: 0))%  \(String(repeating: "█", count: n))")
    }
}

func cmdCheck(_ a: Args) {
    let cfg = loadConfig(a)
    let issues = cfg.validate()
    if issues.isEmpty { print("config OK: \(cfg.lamps.count) lamp(s), \(cfg.scenes.count) scene(s), \(cfg.rules.count) rule(s)") }
    else { issues.forEach { print("✗ \($0)") }; exit(1) }
}

func cmdInit(_ a: Args) {
    let url = a.options["config"].map { URL(fileURLWithPath: $0) } ?? defaultConfigURL()
    if FileManager.default.fileExists(atPath: url.path) { fail("\(url.path) already exists") }
    do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ConfigStore.encoder().encode(Defaults.starter()).write(to: url)
        print("wrote \(url.path)")
    } catch { fail("\(error)") }
}

// MARK: demo

final class SimClock: TimeSource, @unchecked Sendable {
    private let lock = NSLock(); private var t: Date
    init(_ d: Date) { t = d }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return t }
    func set(_ d: Date) { lock.lock(); t = d; lock.unlock() }
}
final class Latest<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }

func cmdDemo(_ a: Args) async {
    var gcfg = GoveeLANConfig(); gcfg.listenPort = 0; gcfg.minimumGap = 0.004
    let driver = try! GoveeLANDriver(config: gcfg)
    let sim = try! GoveeSimulator(lamps: [("DEMO:LEFT", "H6xxx"), ("DEMO:RIGHT", "H6xxx")], clientPort: driver.listenPort)
    await driver.setScanTargets([Endpoint("127.0.0.1", sim.scanPort)])
    _ = await driver.discover(timeout: 0.5)

    var cfg = Defaults.starter(lamps: [LampConfig(id: "DEMO:LEFT", name: "Left"), LampConfig(id: "DEMO:RIGHT", name: "Right")])
    for i in cfg.rules.indices where cfg.rules[i].id == "focus-work" || cfg.rules[i].id == "focus-sleep" { cfg.rules[i].enabled = true }
    let cal = Calendar.current
    let day = cal.startOfDay(for: Date())
    func t(_ h: Int, _ m: Int = 0, _ s: Int = 0) -> Date { cal.date(bySettingHour: h, minute: m, second: s, of: day)! }
    let clock = SimClock(t(6, 50))
    var tuning = Conductor.Tuning(); tuning.reconcileInterval = 600
    let c = Conductor(config: cfg, driver: driver, time: clock, env: TimeEnv(calendar: cal), tuning: tuning)
    let latest = Latest<Snapshot?>(nil)
    await c.setObserver { latest.value = $0 }

    // (time, label, mutation)
    typealias Mut = @Sendable (inout Facts) -> Void
    let events: [(Date, String, Mut)] = [
        (t(6, 50), "Mac boots, login screen is locked", { $0.screenLocked = true }),
        (t(7, 0), "You unlock the Mac  → first activity of the day", { $0.screenLocked = false }),
        (t(10, 0), "Camera turns on (a call starts)", { $0.cameraActive = true }),
        (t(10, 40), "Call ends", { $0.cameraActive = false }),
        (t(13, 0), "Focus “Work” switches on", { $0.focus = FocusStatus(isActive: true, name: "Work") }),
        (t(15, 0), "Focus off", { $0.focus = .off }),
        (t(17, 0), "You walk away: screen locks", { $0.screenLocked = true }),
        (t(17, 20), "Back at the desk", { $0.screenLocked = false }),
        (t(21, 30), "Evening: daylight curve is warm and dim by now", { _ in }),
        (t(23, 55), "Mac goes to sleep", { $0.systemAsleep = true }),
    ]
    let full = a.flags.contains("day")
    let end = t(23, 59)
    var now = t(6, 50)
    var nextEvent = 0
    var lastPrint = Date.distantPast
    var burstUntil = Date.distantPast      // after an event, print every second for a few seconds so short fades are visible
    print("Simulated Govee lamps on loopback; real UDP/JSON through the real driver.\n")
    while now <= end {
        clock.set(now)
        while nextEvent < events.count, events[nextEvent].0 <= now {
            let e = events[nextEvent]; nextEvent += 1
            print("\n── \(fmt(e.0, "HH:mm"))  \(e.1)")
            await c.update { e.2(&$0) }
            lastPrint = .distantPast
            burstUntil = now.addingTimeInterval(4)
        }
        await c.step(now: now)
        try? await Task.sleep(nanoseconds: 8_000_000)
        let fading = latest.value?.lamps.contains { $0.fading } ?? false
        let bursting = now < burstUntil
        let interval: TimeInterval = bursting ? 1 : (fading ? 10 : (full ? 900 : 1800))
        try? await Task.sleep(nanoseconds: bursting ? 25_000_000 : 0)   // give the simulated lamp time to process packets
        if now.timeIntervalSince(lastPrint) >= interval {
            let l = sim.lamps[0].state, r = sim.lamps[1].state
            print("\(fmt(now, "HH:mm:ss"))  Left \(bar(l)) \(describe(l).padding(toLength: 12, withPad: " ", startingAt: 0))  Right \(bar(r)) \(describe(r).padding(toLength: 12, withPad: " ", startingAt: 0))  \(latest.value?.reason ?? "")")
            lastPrint = now
        }
        now = now.addingTimeInterval(bursting || fading ? 0.5 : 30)
    }
    sim.stop(); await driver.stop()
    print("\nPackets sent to lamps: \(await driver.packetsSent)")
}

// MARK: bluetooth (macOS only: CoreBluetooth)

#if canImport(LumenBluetooth)
func cmdBLE(_ a: Args) async {
    switch a.positional.dropFirst().first ?? "" {
    case "scan":
        let secs = Double(a.options["seconds"] ?? "") ?? 6
        print("Scanning Bluetooth for \(Int(secs))s … (macOS may ask to allow Bluetooth for your terminal)")
        do {
            let devices = try await BluetoothCentral.shared.scan(seconds: secs)
            let govee = devices.filter { $0.isGovee }
            if govee.isEmpty { print("No Govee device seen (\(devices.count) other Bluetooth devices around). Power-cycle the lamp, move closer, and close the Govee app on your phone.") }
            for d in govee { print("★ \(d.id)  \(d.name ?? "?")  \(d.rssi) dBm  sku \(GoveeBLE.sku(fromName: d.name) ?? "?")") }
            if a.flags.contains("all") { for d in devices where !d.isGovee { print("  \(d.id)  \(d.name ?? "(no name)")  \(d.rssi) dBm") } }
            if !govee.isEmpty { print("\nNext: ./scripts/lumenctl-ble.sh probe <id>") }
        } catch { fail("\(error)") }
    case "probe":
        guard let id = a.positional.dropFirst(2).first else { fail("usage: lumenctl ble probe <peripheral-id>") }
        guard let link = BluetoothCentral.shared.link(for: id) else { fail("'\(id)' is not a peripheral id; copy it from `lumenctl ble scan`") }
        print("Connecting …")
        do { try await link.connect() } catch { fail("connect failed: \(error)") }
        print("Connected. Watch the lamp — each step waits 3 s.\n")
        let red = RGB(r8: 255, g8: 0, b8: 0), blue = RGB(r8: 0, g8: 0, b8: 255)
        let steps: [(String, Data)] = [
            ("power ON", GoveeBLECodec.power(true)),
            ("brightness: raw value 100", GoveeBLECodec.frame([0x33, 0x04, 100])),
            ("brightness: raw value 255", GoveeBLECodec.frame([0x33, 0x04, 255])),
            ("brightness: raw value 100 again", GoveeBLECodec.frame([0x33, 0x04, 100])),
            ("RED via the 'manual' dialect (33 05 02 …)", GoveeBLECodec.rgb(red, profile: .manual)),
            ("BLUE via the 'segmented' dialect (33 05 15 01 …)", GoveeBLECodec.rgb(blue, profile: .segmented)),
            ("warm white 2700 K via the tint channel", GoveeBLECodec.kelvin(2700, profile: .manual)),
            ("cool white 6500 K approximated with RGB", GoveeBLECodec.kelvin(6500, profile: .segmented)),
            ("power OFF", GoveeBLECodec.power(false)),
        ]
        for (i, s) in steps.enumerated() {
            print("[\(i + 1)/\(steps.count)] \(s.0)")
            do { try await link.write(s.1) } catch { print("   write failed: \(error)") }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        print("""

        How to read it:
          • Steps 2–4: if step 3 (255) is clearly BRIGHTER than step 2 (100) → byte scale → profile "manual".
            If they look the same → percent scale (255 is clamped) → "segmented" or "manual-percent".
          • Step 5 red → the 'manual' colour dialect works.  Step 6 blue → the 'segmented' dialect works.
          • Steps 7/8: did the white change colour temperature?
        Send me which steps did something and I'll set the right profile (or try --profile on `ble set`).
        """)
        await link.disconnect()
    case "set":
        guard let id = a.positional.dropFirst(2).first else { fail("usage: lumenctl ble set <peripheral-id> [options]") }
        var change = LampChange()
        if a.flags.contains("on") { change.power = true }
        if a.flags.contains("off") { change.power = false }
        if let b = a.options["brightness"].flatMap(Int.init) { change.brightness = b }
        if let k = a.options["kelvin"].flatMap(Int.init) { change.color = .kelvin(k) }
        if let h = a.options["rgb"], let c = RGB(hex: h) { change.color = .rgb(c) }
        if change.isEmpty { fail("nothing to set") }
        let profile = a.options["profile"]
        let link = BluetoothCentral.shared.link(for: id)
        let driver = GoveeBLEDriver { _ in link }
        await driver.configure(lamps: [LampConfig(id: "x", name: "x", transport: .bluetooth, bleID: id, bleProfile: profile)])
        do { try await driver.apply(change, to: "x"); print("sent \(change) (profile \(profile ?? "segmented"))") } catch { fail("\(error)") }
        try? await Task.sleep(nanoseconds: 400_000_000)
        await link?.disconnect()
    default:
        print("usage: lumenctl ble scan | probe <id> | set <id> …")
    }
}
#else
func cmdBLE(_ a: Args) async { fail("Bluetooth control is only available when built on macOS (CoreBluetooth).") }
#endif

// MARK: entry

// Flush per line even when stdout is a file or pipe, so `ble probe` steps show up while you watch the lamp.
setvbuf(stdout, nil, _IOLBF, 0)

let args = Args(Array(CommandLine.arguments.dropFirst()))
switch args.positional.first ?? "help" {
case "scan": await cmdScan(args)
case "status": await cmdStatus(args)
case "set": await cmdSet(args)
case "eval": cmdEval(args)
case "curve": cmdCurve(args)
case "check": cmdCheck(args)
case "init": cmdInit(args)
case "demo": await cmdDemo(args)
case "ble": await cmdBLE(args)
default: cmdHelp()
}
