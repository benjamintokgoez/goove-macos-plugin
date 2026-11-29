import Foundation

/// A look that moves. The scene's lamp settings supply power and master brightness; `Motion` supplies the colours
/// and how things change over time. Every style is slow on purpose: periods are clamped here, so even a
/// hand-edited config.json can't make one fast. `FlashGuard` is the second, independent safety net.
public struct Motion: Codable, Equatable, Sendable {
    public enum Style: String, Codable, CaseIterable, Sendable {
        /// Glides through the colours, one after another.
        case drift
        /// Brightness rises and falls at a breathing pace.
        case breathe
        /// A soft swell of brightness that travels from lamp to lamp.
        case wave
        /// Slow, irregular glow.
        case fireside
        /// Runs once: from almost dark up to the master brightness.
        case sunrise
        /// Runs once: from the master brightness down to almost dark, then (usually) off.
        case windDown

        public var isOneShot: Bool { self == .sunrise || self == .windDown }

        /// Seconds for one cycle (loops) or for the whole ramp (one-shots).
        public var periodRange: ClosedRange<Double> {
            switch self {
            case .drift: return 8...600
            case .breathe: return 6...20          // 10 … 3 breaths a minute
            case .wave: return 5...60
            case .fireside: return 4...16
            case .sunrise, .windDown: return 60...3600
            }
        }

        public var defaultPeriod: Double {
            switch self {
            case .drift: return 36
            case .breathe: return 10              // 6 breaths a minute
            case .wave: return 12
            case .fireside: return 7
            case .sunrise, .windDown: return 1800
            }
        }

        public var title: String {
            switch self {
            case .drift: return "Drift"
            case .breathe: return "Breathe"
            case .wave: return "Wave"
            case .fireside: return "Fireside"
            case .sunrise: return "Sunrise"
            case .windDown: return "Wind down"
            }
        }
    }

    public static let maxColors = 5
    /// A drift never moves from one colour to the next faster than this.
    public static let minSecondsPerColor = 4.0

    public var style: Style
    public var colors: [ColorSpec]
    /// Loops: seconds for one cycle. Sunrise / wind down: how long the whole ramp takes. Read `effectivePeriod`.
    public var period: Double
    /// Offset between neighbouring lamps as a fraction of a cycle: 0 = together, 0.5 = opposite.
    public var spread: Double
    /// 0…1: how far brightness dips below the master brightness (breathe, wave, fireside).
    public var depth: Double
    /// Wind down only: switch the lamps off at the end.
    public var endsOff: Bool

    public init(style: Style, colors: [ColorSpec], period: Double? = nil, spread: Double = 0, depth: Double = 0.5,
                endsOff: Bool = true) {
        self.style = style
        self.colors = colors
        self.period = period ?? style.defaultPeriod
        self.spread = spread
        self.depth = depth
        self.endsOff = endsOff
    }

    /// Only `style` is required, so a hand-written scene can stay short.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let style = try c.decode(Style.self, forKey: .style)
        self.init(style: style,
                  colors: try c.decodeIfPresent([ColorSpec].self, forKey: .colors) ?? [.kelvin(2700)],
                  period: try c.decodeIfPresent(Double.self, forKey: .period),
                  spread: try c.decodeIfPresent(Double.self, forKey: .spread) ?? 0,
                  depth: try c.decodeIfPresent(Double.self, forKey: .depth) ?? 0.5,
                  endsOff: try c.decodeIfPresent(Bool.self, forKey: .endsOff) ?? true)
    }

    public var palette: [ColorSpec] { colors.isEmpty ? [.kelvin(2700)] : Array(colors.prefix(Motion.maxColors)) }

    public var effectivePeriod: Double {
        let r = style.periodRange
        var p = min(r.upperBound, max(r.lowerBound, period.isFinite ? period : style.defaultPeriod))
        if style == .drift { p = max(p, Motion.minSecondsPerColor * Double(palette.count)) }
        return p
    }

    private var safeDepth: Double {
        let d = min(1, max(0, depth.isFinite ? depth : 0))
        return style == .fireside ? min(d, 0.4) : d // a deep, irregular flicker is neither calm nor needed
    }

    public func isFinished(elapsed: Double) -> Bool { style.isOneShot && elapsed >= effectivePeriod }

    /// 0…1 through a one-shot ramp.
    public func progress(elapsed: Double) -> Double { min(1, max(0, elapsed / effectivePeriod)) }

    /// What one lamp shows `elapsed` seconds after the motion's epoch. Pure, so the on-screen preview and the
    /// lamps can't disagree.
    public func frame(base: LampState, lampIndex: Int, elapsed: Double) -> LampState {
        guard base.on else { return base }
        let master = base.brightness
        let t = max(0, elapsed.isFinite ? elapsed : 0)
        let colors = palette
        let first = colors[0], last = colors[colors.count - 1]
        let cycle = Motion.fraction(t / effectivePeriod + Double(lampIndex) * spread)

        switch style {
        case .drift:
            let x = cycle * Double(colors.count)
            let i = Int(x) % colors.count
            let blend = Easing.easeInOut.apply(x - x.rounded(.down))
            return LampState(on: true, brightness: master,
                             color: ColorSpec.mix(colors[i], colors[(i + 1) % colors.count], blend))

        case .breathe:
            // 40 % of the cycle in, 60 % out: a longer exhale
            let inhale = 0.4
            let fill = cycle < inhale ? (1 - cos(.pi * cycle / inhale)) / 2
                                      : (1 + cos(.pi * (cycle - inhale) / (1 - inhale))) / 2
            return LampState(on: true, brightness: master * (1 - safeDepth * (1 - fill)),
                             color: colors.count > 1 ? ColorSpec.mix(last, first, fill) : first)

        case .wave:
            let swell = (1 + cos(2 * .pi * cycle)) / 2
            return LampState(on: true, brightness: master * (1 - safeDepth * (1 - swell)),
                             color: colors.count > 1 ? ColorSpec.mix(last, first, swell) : first)

        case .fireside:
            // Three slow sine waves that don't line up; the fastest is 2.6 / period ≤ 0.65 Hz.
            let seed = Double(lampIndex) * (1.7 + spread * 4)
            let x = 2 * .pi * t / effectivePeriod
            let noise = (sin(0.7 * x + seed) + 0.6 * sin(1.6 * x + 2.1 * seed + 1.3)
                         + 0.35 * sin(2.6 * x + 3.3 * seed + 4.2)) / 1.95
            let glow = (noise + 1) / 2
            return LampState(on: true, brightness: master * (1 - safeDepth * (1 - glow)),
                             color: colors.count > 1 ? ColorSpec.mix(last, first, glow) : first)

        case .sunrise:
            let p = progress(elapsed: t)
            return LampState(on: true, brightness: 1 + (master - 1) * pow(p, 1.8), color: Motion.along(colors, p))

        case .windDown:
            let p = progress(elapsed: t)
            return LampState(on: !(endsOff && p >= 1), brightness: master + (1 - master) * pow(p, 0.8),
                             color: Motion.along(colors, p))
        }
    }

    /// What a lamp is set to once a one-shot is over: where the ramp ended. If it ended off, the brightness it
    /// started from is kept, so that switching on again gives a visible light.
    public func resting(base: LampState, lampIndex: Int, elapsed: Double) -> LampState {
        var end = frame(base: base, lampIndex: lampIndex, elapsed: elapsed)
        if !end.on { end.brightness = base.brightness }
        return end
    }

    /// When a running motion is edited (speed, colours …), the epoch that keeps it at the same point of its cycle,
    /// so a slider doesn't make the lamps jump. nil = a different style, so start over.
    public func epoch(continuing old: Motion, since oldEpoch: Date, now: Date) -> Date? {
        guard old.style == style else { return nil }
        let raw = now.timeIntervalSince(oldEpoch) / old.effectivePeriod
        let done = style.isOneShot ? min(1, max(0, raw)) : Motion.fraction(raw)
        return now.addingTimeInterval(-done * effectivePeriod)
    }

    /// Plain words for the speed, e.g. "6 breaths a minute".
    public var speedLabel: String {
        let p = effectivePeriod
        switch style {
        case .breathe:
            let rate = 60 / p
            return abs(rate - rate.rounded()) < 0.05 ? "\(Int(rate.rounded())) breaths a minute"
                                                      : String(format: "%.1f breaths a minute", rate)
        case .drift: return "next colour every \(Int((p / Double(palette.count)).rounded())) s"
        case .wave: return "one wave every \(Int(p.rounded())) s"
        case .fireside: return p < 6 ? "lively" : (p < 10 ? "gentle" : "very slow")
        case .sunrise, .windDown: return "over \(Int((p / 60).rounded())) min"
        }
    }

    // MARK: helpers

    static func fraction(_ x: Double) -> Double {
        let f = x - x.rounded(.down)
        return f.isFinite ? f : 0
    }

    /// The colour a fraction `p` of the way along a list of stops.
    static func along(_ colors: [ColorSpec], _ p: Double) -> ColorSpec {
        guard colors.count > 1 else { return colors.first ?? .kelvin(2700) }
        let x = min(1, max(0, p)) * Double(colors.count - 1)
        let i = min(colors.count - 2, Int(x))
        return ColorSpec.mix(colors[i], colors[i + 1], x - Double(i))
    }
}

/// A motion running on one lamp.
struct MotionRun: Equatable, Sendable {
    var motion: Motion
    var base: LampState
    var lampIndex: Int
    var epoch: Date

    func frame(at now: Date) -> LampState {
        motion.frame(base: base, lampIndex: lampIndex, elapsed: now.timeIntervalSince(epoch))
    }
    func isFinished(at now: Date) -> Bool { motion.isFinished(elapsed: now.timeIntervalSince(epoch)) }
}
