import Foundation

public struct CurveKey: Codable, Equatable, Sendable {
    public var at: TimeAnchor
    public var kelvin: Int
    /// 0 means "lamp off" at this point.
    public var brightness: Double

    public init(at: TimeAnchor, kelvin: Int, brightness: Double) {
        self.at = at
        self.kelvin = kelvin
        self.brightness = brightness
    }
}

public struct CircadianSample: Equatable, Sendable {
    public var kelvin: Double
    public var brightness: Double
    public static let neutral = CircadianSample(kelvin: 4000, brightness: 100)
}

/// The "daylight curve": the base layer used when no rule/override applies. Cyclic over 24 h.
public struct CircadianCurve: Codable, Equatable, Sendable {
    public var keys: [CurveKey]
    public init(keys: [CurveKey]) { self.keys = keys }

    /// Resolve keys to minutes for `date` and sort. Minutes are normalised to 0..<1440.
    func resolved(on date: Date, env: TimeEnv) -> [(minute: Double, key: CurveKey)] {
        keys.map { k -> (Double, CurveKey) in
            var m = k.at.minutes(on: date, env: env).truncatingRemainder(dividingBy: 1440)
            if m < 0 { m += 1440 }
            return (m, k)
        }
        .sorted { $0.0 < $1.0 }
        .map { (minute: $0.0, key: $0.1) }
    }

    public func sample(at date: Date, env: TimeEnv) -> CircadianSample {
        let pts = resolved(on: date, env: env)
        guard let first = pts.first, let last = pts.last else { return .neutral }
        if pts.count == 1 { return CircadianSample(kelvin: Double(first.key.kelvin), brightness: first.key.brightness) }

        let now = env.minuteOfDay(date)
        let prev: (minute: Double, key: CurveKey)
        let next: (minute: Double, key: CurveKey)
        var prevMinute: Double
        var nextMinute: Double

        if let idx = pts.lastIndex(where: { $0.minute <= now }) {
            prev = pts[idx]
            prevMinute = prev.minute
            if idx + 1 < pts.count {
                next = pts[idx + 1]; nextMinute = next.minute
            } else {
                next = first; nextMinute = first.minute + 1440
            }
        } else {
            // before the first key of the day: interpolate from yesterday's last key
            prev = last; prevMinute = last.minute - 1440
            next = first; nextMinute = first.minute
        }

        let span = max(0.0001, nextMinute - prevMinute)
        let t = Easing.easeInOut.apply((now - prevMinute) / span)
        let k = Kelvin.mix(Double(prev.key.kelvin), Double(next.key.kelvin), t)
        let b = prev.key.brightness + (next.key.brightness - prev.key.brightness) * t
        return CircadianSample(kelvin: k, brightness: b)
    }

    // MARK: Presets

    /// Balanced default: cool & bright by day, warm & dim by evening, off at night.
    /// Note: two consecutive keys with brightness 0 keep the lamps off between them — without the
    /// 06:00 key the curve would ramp up from 23:45 and the lamps would glow all night.
    public static let standard = CircadianCurve(keys: [
        CurveKey(at: .at(6, 0), kelvin: 2000, brightness: 0),   // still dark; a 30-min "sunrise" ramp follows
        CurveKey(at: .at(6, 30), kelvin: 6500, brightness: 70),
        CurveKey(at: .at(9, 0), kelvin: 5600, brightness: 100),
        CurveKey(at: .at(13, 0), kelvin: 5000, brightness: 100),
        CurveKey(at: .sunset(offset: -60), kelvin: 4000, brightness: 85),
        CurveKey(at: .at(20, 0), kelvin: 3000, brightness: 60),
        CurveKey(at: .at(21, 30), kelvin: 2400, brightness: 35),
        CurveKey(at: .at(23, 0), kelvin: 2000, brightness: 15),
        CurveKey(at: .at(23, 45), kelvin: 2000, brightness: 0),
    ])

    /// The standard morning and day with much dimmer evenings, for a bedtime around 23:00. Research favours dim light
    /// in the last three hours before bed; how much light your lamps really give has not been measured, so these
    /// levels are a judgement. Evening keys use clock times only, so a late summer sunset can't brighten the evening.
    public static let dimEvenings = CircadianCurve(keys: [
        CurveKey(at: .at(6, 0), kelvin: 2000, brightness: 0),
        CurveKey(at: .at(6, 30), kelvin: 6500, brightness: 70),
        CurveKey(at: .at(9, 0), kelvin: 5600, brightness: 100),
        CurveKey(at: .at(13, 0), kelvin: 5000, brightness: 100),
        CurveKey(at: .at(17, 0), kelvin: 4000, brightness: 75),
        CurveKey(at: .at(19, 0), kelvin: 3000, brightness: 40),
        CurveKey(at: .at(20, 0), kelvin: 2700, brightness: 22),
        CurveKey(at: .at(21, 30), kelvin: 2200, brightness: 12),
        CurveKey(at: .at(23, 0), kelvin: 2000, brightness: 5),
        CurveKey(at: .at(23, 30), kelvin: 2000, brightness: 0),
    ])

    /// Early riser: day starts and winds down ~1.5 h earlier.
    public static let earlyBird = CircadianCurve(keys: [
        CurveKey(at: .at(4, 30), kelvin: 2000, brightness: 0),
        CurveKey(at: .at(5, 0), kelvin: 6500, brightness: 70),
        CurveKey(at: .at(7, 0), kelvin: 5600, brightness: 100),
        CurveKey(at: .at(12, 0), kelvin: 5000, brightness: 100),
        CurveKey(at: .at(17, 0), kelvin: 3800, brightness: 75),
        CurveKey(at: .at(19, 30), kelvin: 2600, brightness: 35),
        CurveKey(at: .at(21, 30), kelvin: 2000, brightness: 12),
        CurveKey(at: .at(22, 15), kelvin: 2000, brightness: 0),
    ])

    /// Night owl: stays bright until late, wind-down after midnight.
    public static let nightOwl = CircadianCurve(keys: [
        CurveKey(at: .at(8, 30), kelvin: 2000, brightness: 0),
        CurveKey(at: .at(9, 0), kelvin: 6000, brightness: 70),
        CurveKey(at: .at(11, 30), kelvin: 5400, brightness: 100),
        CurveKey(at: .at(17, 0), kelvin: 4500, brightness: 100),
        CurveKey(at: .at(22, 0), kelvin: 3400, brightness: 75),
        CurveKey(at: .at(24, 30), kelvin: 2500, brightness: 35),
        CurveKey(at: .at(26, 0), kelvin: 2000, brightness: 0),
    ])
}
