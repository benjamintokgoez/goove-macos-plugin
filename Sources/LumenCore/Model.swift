import Foundation

public typealias LampID = String

// MARK: - Lamp state

/// What a lamp is (or should be) showing right now.
public struct LampState: Equatable, Sendable {
    public var on: Bool
    /// 1...100
    public var brightness: Double
    public var color: ColorSpec

    public init(on: Bool, brightness: Double, color: ColorSpec) {
        self.on = on
        self.brightness = min(100, max(1, brightness))
        self.color = color
    }

    public static let off = LampState(on: false, brightness: 1, color: .kelvin(2700))

    /// Colour as it would appear on screen, scaled by brightness (for swatches / menu-bar icon).
    public var displayRGB: RGB {
        guard on else { return .black }
        let c = color.approxRGB
        let k = brightness / 100
        return RGB(r: c.r * k, g: c.g * k, b: c.b * k)
    }
}

// MARK: - Scene model

public enum PowerSetting: String, Codable, Sendable { case on, off, keep }

public enum BrightnessSetting: Codable, Equatable, Sendable {
    case keep
    case fixed(value: Double)
    /// Follow the daylight curve, multiplied by `scale` (1.0 = as curve).
    case daylight(scale: Double)
}

public enum ColorSetting: Codable, Equatable, Sendable {
    case keep
    case fixed(color: ColorSpec)
    /// Follow the daylight curve's Kelvin, shifted by `shift` Kelvin (e.g. −300 = warmer).
    case daylight(shift: Int)
}

public struct LampSetting: Codable, Equatable, Sendable {
    public var power: PowerSetting
    public var brightness: BrightnessSetting
    public var color: ColorSetting

    public init(power: PowerSetting = .on,
                brightness: BrightnessSetting = .keep,
                color: ColorSetting = .keep) {
        self.power = power
        self.brightness = brightness
        self.color = color
    }

    public static func white(_ kelvin: Int, _ brightness: Double) -> LampSetting {
        LampSetting(power: .on, brightness: .fixed(value: brightness), color: .fixed(color: .kelvin(kelvin)))
    }
    public static let off = LampSetting(power: .off)
    public static let daylight = LampSetting(power: .on, brightness: .daylight(scale: 1), color: .daylight(shift: 0))
}

public enum LampTarget: Codable, Equatable, Hashable, Sendable {
    case all
    case lamp(id: LampID)
}

public struct SceneEntry: Codable, Equatable, Sendable {
    public var target: LampTarget
    public var setting: LampSetting
    public init(_ target: LampTarget = .all, _ setting: LampSetting) {
        self.target = target
        self.setting = setting
    }
}

public struct LumenScene: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// SF Symbol name used by the UI.
    public var symbol: String
    /// Later entries override earlier ones; `.all` first, per-lamp refinements after.
    public var entries: [SceneEntry]
    /// nil = a still scene. Otherwise the entries give power and master brightness and `motion` does the rest.
    public var motion: Motion?

    public init(id: String, name: String, symbol: String = "lightbulb", entries: [SceneEntry], motion: Motion? = nil) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.entries = entries
        self.motion = motion
    }

    public func setting(for lamp: LampID) -> LampSetting? {
        var found: LampSetting?
        for e in entries {
            switch e.target {
            case .all: found = e.setting
            case .lamp(let id): if id == lamp { found = e.setting }
            }
        }
        return found
    }

    /// Resolve this scene for one lamp into a concrete state, given the lamp's current state
    /// (for `keep`) and the daylight sample (for `daylight`).
    public func resolve(for lamp: LampID, current: LampState, daylight: CircadianSample) -> LampState? {
        guard let s = setting(for: lamp) else { return nil } // scene doesn't mention this lamp → leave alone
        var on: Bool
        switch s.power {
        case .on: on = true
        case .off: on = false
        case .keep: on = current.on
        }
        var brightness = current.brightness
        switch s.brightness {
        case .keep: break
        case .fixed(let v): brightness = v
        case .daylight(let scale):
            brightness = daylight.brightness * scale
            if brightness < 0.5 { on = false } // curve says "dark" → lamp off
        }
        var color = current.color
        switch s.color {
        case .keep: break
        case .fixed(let c): color = c
        case .daylight(let shift): color = .kelvin(Kelvin.clamp(Int((daylight.kelvin + Double(shift)).rounded())))
        }
        if case .kelvin(let k) = color { color = .kelvin(Kelvin.clamp(k)) }
        return LampState(on: on, brightness: brightness, color: color)
    }
}

// MARK: - Conditions

public enum FocusMatch: Codable, Equatable, Sendable {
    case any
    case none
    case named(names: [String])
}

public indirect enum Condition: Codable, Equatable, Sendable {
    case always
    case all(of: [Condition])
    case any(of: [Condition])
    case not(of: Condition)
    /// `weekdays`: ISO numbers 1 = Mon … 7 = Sun; nil = every day. Window may wrap past midnight.
    case timeWindow(from: TimeAnchor, to: TimeAnchor, weekdays: [Int]?)
    case camera(active: Bool)
    case microphone(active: Bool)
    case focus(match: FocusMatch)
    case userPresent(Bool)
    case screenLocked(Bool)
    case systemAsleep(Bool)
    case idle(atLeastSeconds: Double)
    case frontmostApp(bundleIDs: [String])
    case sinceFirstActivityToday(lessThanMinutes: Double)

    /// One-line human summary for the rule list & diagnostics.
    public var summary: String {
        switch self {
        case .always: return "always"
        case .all(let c): return c.map { $0.summary }.joined(separator: " and ")
        case .any(let c): return "(" + c.map { $0.summary }.joined(separator: " or ") + ")"
        case .not(let c): return "not " + c.summary
        case .timeWindow(let a, let b, let days):
            let d = days.map { " on " + $0.sorted().map { ["", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][max(1, min(7, $0))] }.joined(separator: ",") } ?? ""
            return "between \(a.label) and \(b.label)\(d)"
        case .camera(let a): return a ? "camera is in use" : "camera is idle"
        case .microphone(let a): return a ? "microphone is in use" : "microphone is idle"
        case .focus(let m):
            switch m {
            case .any: return "any Focus is on"
            case .none: return "no Focus is on"
            case .named(let n): return "Focus is " + n.joined(separator: " or ")
            }
        case .userPresent(let p): return p ? "you are present" : "you are away"
        case .screenLocked(let l): return l ? "screen is locked" : "screen is unlocked"
        case .systemAsleep(let s): return s ? "Mac is asleep" : "Mac is awake"
        case .idle(let s): return "idle for \(Int(s / 60)) min"
        case .frontmostApp(let ids): return "front app is " + ids.joined(separator: " or ")
        case .sinceFirstActivityToday(let m): return "within \(Int(m)) min of first activity today"
        }
    }
}

// MARK: - Rules & overrides

public struct Fade: Codable, Equatable, Sendable {
    public var seconds: Double
    public var easing: Easing
    public init(seconds: Double = 2, easing: Easing = .easeInOut) {
        self.seconds = max(0, seconds)
        self.easing = easing
    }
    public static let instant = Fade(seconds: 0)
}

public struct Rule: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var enabled: Bool
    /// Higher wins.
    public var priority: Int
    public var when: Condition
    public var sceneID: String
    /// Fade used when this rule *becomes* the winner.
    public var transition: Fade
    /// Fade used when this rule stops being the winner (nil → engine default).
    public var releaseTransition: Fade?
    public var oncePerDay: Bool
    public var maxDurationSeconds: Double?
    public var lingerSeconds: Double

    public init(id: String, name: String, enabled: Bool = true, priority: Int,
                when: Condition, sceneID: String,
                transition: Fade = Fade(), releaseTransition: Fade? = nil,
                oncePerDay: Bool = false, maxDurationSeconds: Double? = nil, lingerSeconds: Double = 0) {
        self.id = id; self.name = name; self.enabled = enabled; self.priority = priority
        self.when = when; self.sceneID = sceneID; self.transition = transition
        self.releaseTransition = releaseTransition; self.oncePerDay = oncePerDay
        self.maxDurationSeconds = maxDurationSeconds; self.lingerSeconds = lingerSeconds
    }
}

public enum EndCue: String, Codable, Sendable { case none, pulse }

/// A manual choice or countdown timer. Outranks rules by default.
public struct Override: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var scene: LumenScene
    public var priority: Int
    public var transition: Fade
    public var createdAt: Date
    public var expiresAt: Date?
    /// Drop this override as soon as the set of active rules changes.
    public var clearOnContextChange: Bool
    public var endCue: EndCue
    /// Clock start of a moving scene; nil = `createdAt`.
    public var motionEpoch: Date?
    /// false for previews and timers: they must never turn into the remembered look.
    public var rememberable: Bool

    public init(id: String = UUID().uuidString, name: String, scene: LumenScene, priority: Int = 1000,
                transition: Fade = Fade(seconds: 1.5), createdAt: Date,
                expiresAt: Date? = nil, clearOnContextChange: Bool = true, endCue: EndCue = .none,
                motionEpoch: Date? = nil, rememberable: Bool = true) {
        self.id = id; self.name = name; self.scene = scene; self.priority = priority
        self.transition = transition; self.createdAt = createdAt; self.expiresAt = expiresAt
        self.clearOnContextChange = clearOnContextChange; self.endCue = endCue; self.motionEpoch = motionEpoch
        self.rememberable = rememberable
    }
}

// MARK: - Lamps & config

public enum LampTransport: String, Codable, Sendable { case lan, bluetooth }

public struct LampConfig: Codable, Identifiable, Equatable, Sendable {
    public var id: LampID
    public var name: String
    public var sku: String?
    /// Optional pinned IP (used for unicast discovery when multicast is filtered).
    public var ip: String?
    /// nil = Wi-Fi/LAN (the default). `.bluetooth` talks BLE directly to the lamp: no Wi-Fi, no cloud.
    public var transport: LampTransport?
    /// CoreBluetooth peripheral identifier (UUID string) of the lamp, for `.bluetooth`.
    public var bleID: String?
    /// BLE command dialect preset ("segmented", "manual", …); nil = automatic.
    public var bleProfile: String?
    public init(id: LampID, name: String, sku: String? = nil, ip: String? = nil,
                transport: LampTransport? = nil, bleID: String? = nil, bleProfile: String? = nil) {
        self.id = id; self.name = name; self.sku = sku; self.ip = ip
        self.transport = transport; self.bleID = bleID; self.bleProfile = bleProfile
    }
    public var usesBluetooth: Bool { transport == .bluetooth }
}

/// What happens when Lumen starts, which with "launch at login" on is when you start your Mac.
public struct StartupSettings: Codable, Equatable, Sendable {
    /// false → lamps just follow the automations from the start (the daylight curve keeps them dark at night).
    public var turnOn: Bool
    /// Scene to show; nil = the daylight look (`Config.base`).
    public var sceneID: String?
    /// How long it stands in for the base layer. 0 = no time limit. Sleep, a manual choice or quitting always ends it.
    public var minutes: Double
    /// Meanwhile, whatever follows the daylight curve is at least this bright (the curve is 0 % at night).
    public var minimumBrightness: Double

    public init(turnOn: Bool = true, sceneID: String? = nil, minutes: Double = 60, minimumBrightness: Double = 30) {
        self.turnOn = turnOn; self.sceneID = sceneID; self.minutes = minutes; self.minimumBrightness = minimumBrightness
    }

    /// Missing keys take the defaults, so writing just `"startup": { "turnOn": false }` by hand is enough.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StartupSettings()
        turnOn = try c.decodeIfPresent(Bool.self, forKey: .turnOn) ?? d.turnOn
        sceneID = try c.decodeIfPresent(String.self, forKey: .sceneID)
        minutes = try c.decodeIfPresent(Double.self, forKey: .minutes) ?? d.minutes
        minimumBrightness = try c.decodeIfPresent(Double.self, forKey: .minimumBrightness) ?? d.minimumBrightness
    }
}

public struct Config: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var lamps: [LampConfig]
    public var scenes: [LumenScene]
    public var rules: [Rule]
    public var curve: CircadianCurve
    /// Base layer: used when no rule/override wins. Usually "follow daylight" for all lamps.
    public var base: LumenScene
    public var location: GeoLocation?
    /// Hour of day at which a new "day" starts for once-per-day rules.
    public var dayStartHour: Int
    /// Idle time after which you no longer count as present.
    public var presenceIdleSeconds: Double
    /// Fade used when a rule ends and nothing specific is configured.
    public var defaultReleaseTransition: Fade
    /// nil = the defaults (config files from before this setting don't have the key). Read `startupSettings`.
    public var startup: StartupSettings?
    /// "Remember my look". nil = the default, `.today`. Read `keepMode`.
    public var keepLook: KeepMode?

    public var startupSettings: StartupSettings {
        get { startup ?? StartupSettings() }
        set { startup = newValue }
    }

    public var keepMode: KeepMode {
        get { keepLook ?? .today }
        set { keepLook = newValue }
    }

    public init(schemaVersion: Int = 1, lamps: [LampConfig] = [], scenes: [LumenScene], rules: [Rule],
                curve: CircadianCurve = .standard,
                base: LumenScene = LumenScene(id: "base", name: "Daylight", symbol: "sun.max", entries: [SceneEntry(.all, .daylight)]),
                location: GeoLocation? = nil, dayStartHour: Int = 4, presenceIdleSeconds: Double = 600,
                defaultReleaseTransition: Fade = Fade(seconds: 4), startup: StartupSettings? = nil,
                keepLook: KeepMode? = nil) {
        self.schemaVersion = schemaVersion; self.lamps = lamps; self.scenes = scenes; self.rules = rules
        self.curve = curve; self.base = base; self.location = location; self.dayStartHour = dayStartHour
        self.presenceIdleSeconds = presenceIdleSeconds; self.defaultReleaseTransition = defaultReleaseTransition
        self.startup = startup; self.keepLook = keepLook
    }

    public func scene(_ id: String) -> LumenScene? { scenes.first { $0.id == id } }

    /// Problems that make the config unusable/confusing (shown in Settings, `lumenctl check`).
    public func validate() -> [String] {
        var issues: [String] = []
        var seen = Set<String>()
        for s in scenes { if !seen.insert(s.id).inserted { issues.append("duplicate scene id '\(s.id)'") } }
        seen.removeAll()
        for r in rules {
            if !seen.insert(r.id).inserted { issues.append("duplicate rule id '\(r.id)'") }
            if scene(r.sceneID) == nil { issues.append("rule '\(r.name)' uses unknown scene '\(r.sceneID)'") }
        }
        if let id = startup?.sceneID, scene(id) == nil { issues.append("start-up uses unknown scene '\(id)'") }
        if curve.keys.isEmpty { issues.append("daylight curve has no keys") }
        let ids = Set(lamps.map(\.id))
        for s in scenes + [base] {
            for e in s.entries {
                if case .lamp(let id) = e.target, !ids.contains(id) {
                    issues.append("scene '\(s.name)' targets unknown lamp '\(id)'")
                }
            }
        }
        return issues
    }
}
