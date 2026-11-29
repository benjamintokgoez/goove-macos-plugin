import Foundation

// MARK: - Location & sun

public struct GeoLocation: Codable, Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct SolarTimes: Equatable, Sendable {
    /// Minutes since local midnight, nil in polar day/night.
    public var sunrise: Double?
    public var sunset: Double?
}

public enum Solar {
    /// Sunrise/sunset using the classic "Almanac for Computers" algorithm (±2 min at mid latitudes).
    public static func times(on date: Date, at loc: GeoLocation, calendar: Calendar) -> SolarTimes {
        let day = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        let tzHours = Double(calendar.timeZone.secondsFromGMT(for: noon)) / 3600
        let rise = event(day: day, loc: loc, rising: true, tzHours: tzHours)
        let set = event(day: day, loc: loc, rising: false, tzHours: tzHours)
        return SolarTimes(sunrise: rise, sunset: set)
    }

    private static func event(day: Int, loc: GeoLocation, rising: Bool, tzHours: Double) -> Double? {
        let rad = Double.pi / 180
        let lngHour = loc.longitude / 15
        let t = Double(day) + ((rising ? 6 : 18) - lngHour) / 24
        let M = 0.9856 * t - 3.289
        var L = M + 1.916 * sin(M * rad) + 0.020 * sin(2 * M * rad) + 282.634
        L = L.truncatingRemainder(dividingBy: 360); if L < 0 { L += 360 }
        var RA = atan(0.91764 * tan(L * rad)) / rad
        RA = RA.truncatingRemainder(dividingBy: 360); if RA < 0 { RA += 360 }
        RA += (floor(L / 90) * 90) - (floor(RA / 90) * 90)
        RA /= 15
        let sinDec = 0.39782 * sin(L * rad)
        let cosDec = cos(asin(sinDec))
        let zenith = 90.833
        let cosH = (cos(zenith * rad) - sinDec * sin(loc.latitude * rad)) / (cosDec * cos(loc.latitude * rad))
        if cosH > 1 || cosH < -1 { return nil }
        var H = acos(cosH) / rad
        if rising { H = 360 - H }
        H /= 15
        let T = H + RA - 0.06571 * t - 6.622
        var UT = (T - lngHour).truncatingRemainder(dividingBy: 24); if UT < 0 { UT += 24 }
        var local = (UT + tzHours).truncatingRemainder(dividingBy: 24); if local < 0 { local += 24 }
        return local * 60
    }
}

// MARK: - Time environment

/// Everything needed to turn a `TimeAnchor` into a concrete minute of the day.
public struct TimeEnv: Sendable {
    public var calendar: Calendar
    public var location: GeoLocation?
    public var fallbackSunrise: Double
    public var fallbackSunset: Double

    public init(calendar: Calendar = .current,
                location: GeoLocation? = nil,
                fallbackSunrise: Double = 6.5 * 60,
                fallbackSunset: Double = 18 * 60) {
        self.calendar = calendar
        self.location = location
        self.fallbackSunrise = fallbackSunrise
        self.fallbackSunset = fallbackSunset
    }

    public func sun(on date: Date) -> (sunrise: Double, sunset: Double) {
        guard let loc = location else { return (fallbackSunrise, fallbackSunset) }
        let s = Solar.times(on: date, at: loc, calendar: calendar)
        return (s.sunrise ?? fallbackSunrise, s.sunset ?? fallbackSunset)
    }

    public func minuteOfDay(_ date: Date) -> Double {
        let c = calendar.dateComponents([.hour, .minute, .second], from: date)
        return Double(c.hour ?? 0) * 60 + Double(c.minute ?? 0) + Double(c.second ?? 0) / 60
    }

    /// 1 = Monday … 7 = Sunday.
    public func isoWeekday(_ date: Date) -> Int {
        let w = calendar.component(.weekday, from: date) // 1 = Sunday
        return w == 1 ? 7 : w - 1
    }
}

// MARK: - TimeAnchor

/// A point in the day: a clock time or relative to sunrise/sunset.
public enum TimeAnchor: Equatable, Sendable {
    case clock(minutes: Int)
    case sunrise(offset: Int)
    case sunset(offset: Int)

    public static func at(_ hour: Int, _ minute: Int = 0) -> TimeAnchor { .clock(minutes: hour * 60 + minute) }

    /// Minute of the day (may be outside 0..<1440 for large sun offsets; callers normalise).
    public func minutes(on date: Date, env: TimeEnv) -> Double {
        switch self {
        case .clock(let m): return Double(m)
        case .sunrise(let o): return env.sun(on: date).sunrise + Double(o)
        case .sunset(let o): return env.sun(on: date).sunset + Double(o)
        }
    }

    public var label: String {
        func hm(_ m: Int) -> String { String(format: "%02d:%02d", ((m % 1440) + 1440) % 1440 / 60, ((m % 1440) + 1440) % 1440 % 60) }
        switch self {
        case .clock(let m): return hm(m)
        case .sunrise(let o): return o == 0 ? "sunrise" : "sunrise \(o > 0 ? "+" : "−")\(abs(o)) min"
        case .sunset(let o): return o == 0 ? "sunset" : "sunset \(o > 0 ? "+" : "−")\(abs(o)) min"
        }
    }
}

// Config files read naturally: "05:00", "sunrise", "sunset-60", "sunrise+15".
extension TimeAnchor: Codable {
    /// Serialised form (ASCII; `label` is the human-facing one).
    public var spec: String {
        switch self {
        case .clock(let m): return String(format: "%02d:%02d", m / 60, m % 60)
        case .sunrise(let o): return o == 0 ? "sunrise" : "sunrise\(o > 0 ? "+" : "-")\(abs(o))"
        case .sunset(let o): return o == 0 ? "sunset" : "sunset\(o > 0 ? "+" : "-")\(abs(o))"
        }
    }

    public static func parse(_ text: String) -> TimeAnchor? {
        let s = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "−", with: "-")
        for (prefix, make) in [("sunrise", { TimeAnchor.sunrise(offset: $0) }), ("sunset", { TimeAnchor.sunset(offset: $0) })] {
            guard s.hasPrefix(prefix) else { continue }
            let rest = s.dropFirst(prefix.count).replacingOccurrences(of: " ", with: "")
            if rest.isEmpty { return make(0) }
            guard rest.first == "+" || rest.first == "-", let n = Int(rest.dropFirst()) else { return nil }
            return make(rest.first == "-" ? -n : n)
        }
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2, (0..<48).contains(p[0]), (0..<60).contains(p[1]) else { return nil }   // hours ≥ 24 = after midnight
        return .clock(minutes: p[0] * 60 + p[1])
    }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let a = TimeAnchor.parse(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Bad time '\(s)': use \"HH:MM\", \"sunrise\", \"sunset-60\", \"sunrise+15\""))
        }
        self = a
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(spec)
    }
}

public func formatMinutes(_ m: Double) -> String {
    let t = ((Int(m.rounded()) % 1440) + 1440) % 1440
    return String(format: "%02d:%02d", t / 60, t % 60)
}
