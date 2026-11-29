import Foundation

/// A look being edited: what each lamp is set to, plus an optional motion. It lives in the portable core so the
/// Studio's editing rules are unit-tested.
public struct StudioLook: Equatable, Sendable {
    /// Power, brightness and colour per lamp. With a motion, brightness is the master brightness.
    public var lamps: [LampID: LampState]
    public var motion: Motion?

    public init(lamps: [LampID: LampState] = [:], motion: Motion? = nil) {
        self.lamps = lamps
        self.motion = motion
    }

    /// What `scene` would set on these lamps.
    public init(scene: LumenScene, lamps: [LampConfig], current: [LampID: LampState], daylight: CircadianSample) {
        var states: [LampID: LampState] = [:]
        for lamp in lamps {
            let before = current[lamp.id] ?? LampState(on: false, brightness: 50, color: .kelvin(3000))
            states[lamp.id] = scene.resolve(for: lamp.id, current: before, daylight: daylight) ?? before
        }
        self.init(lamps: states, motion: scene.motion)
    }

    /// The state to show in controls for `target`: that lamp, or the first lamp for "all".
    public func state(for target: LampTarget, order: [LampConfig]) -> LampState {
        let fallback = LampState(on: true, brightness: 50, color: .kelvin(3000))
        switch target {
        case .lamp(let id): return lamps[id] ?? fallback
        case .all: return order.lazy.compactMap { self.lamps[$0.id] }.first { $0.on }
                       ?? order.first.flatMap { lamps[$0.id] } ?? fallback
        }
    }

    public var isOn: Bool { lamps.values.contains { $0.on } }

    /// Turn a finished one-shot into the still light it ended on, so it can be edited like any other.
    public mutating func settle(lamps order: [LampConfig], elapsed: Double) {
        guard let motion else { return }
        for (index, lamp) in order.enumerated() {
            if let state = lamps[lamp.id] {
                lamps[lamp.id] = motion.resting(base: state, lampIndex: index, elapsed: elapsed)
            }
        }
        self.motion = nil
    }

    /// A hand edit. Changing brightness or colour switches the lamp on; choosing a colour ends a motion.
    public mutating func apply(power: Bool? = nil, brightness: Double? = nil, color: ColorSpec? = nil,
                               to target: LampTarget) {
        if color != nil { motion = nil }
        for id in Array(lamps.keys) {
            if case .lamp(let only) = target, only != id { continue }
            guard var s = lamps[id] else { continue }
            if let power { s.on = power }
            if let brightness { s.brightness = min(100, max(1, brightness)); if power == nil { s.on = true } }
            if let color { s.color = color; if power == nil { s.on = true } }
            lamps[id] = s
        }
    }

    /// Everything written out per lamp, collapsed to one "all lamps" entry when they match.
    public func scene(id: String, name: String, symbol: String = "sparkles", lamps order: [LampConfig]) -> LumenScene {
        func setting(_ s: LampState) -> LampSetting {
            LampSetting(power: s.on ? .on : .off, brightness: .fixed(value: s.brightness), color: .fixed(color: s.color))
        }
        let present = order.compactMap { lamp in lamps[lamp.id].map { (lamp.id, $0) } }
        let entries: [SceneEntry]
        if let first = present.first, present.allSatisfy({ $0.1 == first.1 }) {
            entries = [SceneEntry(.all, setting(first.1))]
        } else {
            entries = present.map { SceneEntry(.lamp(id: $0.0), setting($0.1)) }
        }
        return LumenScene(id: id, name: name, symbol: symbol, entries: entries, motion: motion)
    }
}
