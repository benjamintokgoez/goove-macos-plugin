import Foundation

/// The last check before a frame goes to a lamp, whatever produced it: a motion, a fade, a dragged slider,
/// a blink, or several rules fighting.
///
/// Flashing light and colour changes at 3–60 Hz can trigger seizures in people with photosensitive epilepsy
/// (see `reports/` and docs/STUDIO.md). A flash needs the light to change one way and then back, so this limits
/// *reversals*, measured in two independent ways:
/// * **brightness**: relative luminance turning round by at least `swing` (which also catches a loop of colours
///   whose brightness goes up and down), and
/// * **colour**: the mix of red, green and blue light heading back the way it came by at least `swing` (which
///   catches swaps between colours of equal brightness).
///
/// For each measure:
/// * one lamp turns round at most once every `spacing`, and
/// * **all lamps together** turn round at most `roomTurns` times in any `spacing * roomTurns` (one second), so lamps
///   taking turns can't add up to something much faster. Lamps turning in the same send pass, within `together`
///   of each other, count once.
///
/// That is at most one full flash a second per lamp, and with two lamps the room stays under the limit of three.
/// Fades in one direction are never slowed.
///
/// Give it the time each command is really sent (and, to `record`, the time it arrived): a slow command must not
/// make the next change look old. A held frame is delayed, never lost. Switching off is never delayed.
/// Not covered: effects the lamp produces by itself (Govee app scenes) and flicker from the LED dimming.
public struct FlashGuard: Sendable {
    public struct Limits: Equatable, Sendable {
        /// Change that counts, in linear light (1 = full scale).
        public var swing = 0.1
        public var spacing: TimeInterval = 0.5
        /// Changes to or from saturated red get more room.
        public var redSpacing: TimeInterval = 1.0
        public var roomTurns = 2
        /// How far apart lamps in one send pass may turn and still count as one turn of the room.
        public var together: TimeInterval = 0.15
        public init() {}
    }

    private struct Light: Equatable, Sendable {
        var r = 0.0, g = 0.0, b = 0.0

        init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
        init(_ s: LampState) {
            guard s.on else { return }
            let c = s.color.approxRGB, k = s.brightness / 100
            r = OKLab.toLinear(c.r) * k
            g = OKLab.toLinear(c.g) * k
            b = OKLab.toLinear(c.b) * k
        }

        static func - (a: Light, b: Light) -> Light { Light(r: a.r - b.r, g: a.g - b.g, b: a.b - b.b) }
        func dot(_ o: Light) -> Double { r * o.r + g * o.g + b * o.b }
        var size: Double { max(abs(r), abs(g), abs(b)) }
        var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
        var isSaturatedRed: Bool { r > 0.05 && r / (r + g + b) >= 0.8 }
    }

    private enum Measure: CaseIterable { case brightness, colour }

    /// Per lamp: for both measures, the furthest point reached in the current direction.
    private struct Trail: Sendable {
        var luminancePeak: Double
        var luminanceHeading = 0.0          // +1 up, -1 down, 0 none yet
        var colourPeak: Light
        var colourHeading: Light?
        var shown: Light
        var turnedAt: [Measure: Date] = [:]

        init(_ light: Light) {
            luminancePeak = light.luminance
            colourPeak = light
            shown = light
        }
    }

    private struct RoomTurn: Sendable {
        var pass: Date
        var first: Date
        var latest: Date
    }

    public var limits: Limits
    private var trails: [LampID: Trail] = [:]
    private var roomTurnLog: [Measure: [RoomTurn]] = [:]

    public init(limits: Limits = Limits()) { self.limits = limits }

    /// The trail after showing `light`, and which measures turned round to get there.
    private func advance(_ trail: Trail, to light: Light) -> (trail: Trail, reversed: [Measure]) {
        var next = trail
        var reversed: [Measure] = []

        let level = light.luminance
        let step = level - next.luminancePeak
        if next.luminanceHeading * step > 0 {
            next.luminancePeak = level
        } else if abs(step) >= limits.swing {
            if next.luminanceHeading != 0 { reversed.append(.brightness) }
            next.luminanceHeading = step > 0 ? 1 : -1
            next.luminancePeak = level
        }

        let delta = light - next.colourPeak
        if let heading = next.colourHeading, delta.dot(heading) > 0 {
            if delta.size > 0.005 { next.colourHeading = delta }
            next.colourPeak = light
        } else if delta.size >= limits.swing {
            if next.colourHeading != nil { reversed.append(.colour) }
            next.colourHeading = delta
            next.colourPeak = light
        }

        next.shown = light
        return (next, reversed)
    }

    /// Less than `span` ago. A time in the "future" means the clock was set back: that must not hold frames for
    /// as long as the clock needs to catch up.
    private static func within(_ span: TimeInterval, of then: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(then)
        return age >= 0 && age < span - 0.001
    }

    private func joins(_ turn: RoomTurn, pass: Date, at now: Date) -> Bool {
        let age = now.timeIntervalSince(turn.first)
        return turn.pass == pass && age >= 0 && age <= limits.together
    }

    /// May this frame be sent now?
    /// - Parameter pass: the same value for all lamps served in one send pass; defaults to `now`.
    public func permits(_ state: LampState, lamp: LampID, at now: Date, pass: Date? = nil) -> Bool {
        guard state.on, let trail = trails[lamp] else { return true }
        let light = Light(state)
        let reversed = advance(trail, to: light).reversed
        if reversed.isEmpty { return true }
        let red = light.isSaturatedRed || trail.shown.isSaturatedRed
        let spacing = red ? limits.redSpacing : limits.spacing
        let window = spacing * Double(limits.roomTurns)
        return reversed.allSatisfy { measure in
            if let last = trail.turnedAt[measure], Self.within(spacing, of: last, now: now) { return false }
            let log = roomTurnLog[measure] ?? []
            if log.contains(where: { joins($0, pass: pass ?? now, at: now) }) { return true }
            return log.filter { Self.within(window, of: $0.latest, now: now) }.count < limits.roomTurns
        }
    }

    /// Call with what was actually sent, and the time it arrived.
    public mutating func record(_ state: LampState, lamp: LampID, at now: Date, pass: Date? = nil) {
        let light = Light(state)
        guard let trail = trails[lamp] else {
            trails[lamp] = Trail(light)
            return
        }
        var (next, reversed) = advance(trail, to: light)
        let key = pass ?? now
        let memory = max(limits.spacing, limits.redSpacing) * Double(limits.roomTurns) + 1
        for measure in reversed {
            next.turnedAt[measure] = now
            var log = roomTurnLog[measure] ?? []
            if let i = log.firstIndex(where: { joins($0, pass: key, at: now) }) {
                log[i].latest = now
            } else {
                log.append(RoomTurn(pass: key, first: now, latest: now))
            }
            log.removeAll { !Self.within(memory, of: $0.latest, now: now) }
            roomTurnLog[measure] = log
        }
        trails[lamp] = next
    }
}
