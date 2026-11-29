import Foundation

// MARK: - RGB

/// sRGB colour, components 0...1 (gamma-encoded). Serialises as "#RRGGBB" so config files stay readable.
public struct RGB: Codable, Equatable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = RGB.clamp(r)
        self.g = RGB.clamp(g)
        self.b = RGB.clamp(b)
    }

    public init(r8: Int, g8: Int, b8: Int) {
        self.init(r: Double(r8) / 255, g: Double(g8) / 255, b: Double(b8) / 255)
    }

    /// Accepts "#RRGGBB" or "RRGGBB".
    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        self.init(r8: (v >> 16) & 0xFF, g8: (v >> 8) & 0xFF, b8: v & 0xFF)
    }

    public var r8: Int { Int((r * 255).rounded()) }
    public var g8: Int { Int((g * 255).rounded()) }
    public var b8: Int { Int((b * 255).rounded()) }

    public var hex: String {
        String(format: "#%02X%02X%02X", r8, g8, b8)
    }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let v = RGB(hex: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad colour '\(s)'"))
        }
        self = v
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(hex)
    }

    static func clamp(_ v: Double) -> Double { min(1, max(0, v.isFinite ? v : 0)) }

    public static let white = RGB(r: 1, g: 1, b: 1)
    public static let black = RGB(r: 0, g: 0, b: 0)

    /// `hue` 0…1 around the wheel (0 = red), `saturation` and `value` 0…1.
    public init(hue: Double, saturation: Double, value: Double = 1) {
        let h = (hue - hue.rounded(.down)) * 6
        let s = RGB.clamp(saturation), v = RGB.clamp(value)
        let i = Int(h) % 6
        let f = h - h.rounded(.down)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: self.init(r: v, g: t, b: p)
        case 1: self.init(r: q, g: v, b: p)
        case 2: self.init(r: p, g: v, b: t)
        case 3: self.init(r: p, g: q, b: v)
        case 4: self.init(r: t, g: p, b: v)
        default: self.init(r: v, g: p, b: q)
        }
    }

    public var hsv: (hue: Double, saturation: Double, value: Double) {
        let high = max(r, g, b), low = min(r, g, b), range = high - low
        var hue = 0.0
        if range > 0 {
            if high == r { hue = ((g - b) / range).truncatingRemainder(dividingBy: 6) }
            else if high == g { hue = (b - r) / range + 2 }
            else { hue = (r - g) / range + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return (hue, high > 0 ? range / high : 0, high)
    }
}

// MARK: - OKLab (perceptual interpolation)

struct OKLab {
    var L: Double, a: Double, b: Double

    init(L: Double, a: Double, b: Double) { self.L = L; self.a = a; self.b = b }

    init(_ c: RGB) {
        let r = OKLab.toLinear(c.r), g = OKLab.toLinear(c.g), b = OKLab.toLinear(c.b)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        self.L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        self.a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        self.b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    }

    var rgb: RGB {
        let l_ = L + 0.3963377774 * a + 0.2158037573 * b
        let m_ = L - 0.1055613458 * a - 0.0638541728 * b
        let s_ = L - 0.0894841775 * a - 1.2914855480 * b
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let bb = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return RGB(r: OKLab.fromLinear(r), g: OKLab.fromLinear(g), b: OKLab.fromLinear(bb))
    }

    static func toLinear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func fromLinear(_ c: Double) -> Double {
        let v = min(1, max(0, c))
        return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    static func mix(_ x: OKLab, _ y: OKLab, _ t: Double) -> OKLab {
        OKLab(L: x.L + (y.L - x.L) * t, a: x.a + (y.a - x.a) * t, b: x.b + (y.b - x.b) * t)
    }
}

public extension RGB {
    /// Perceptually even blend (OKLab).
    static func mix(_ x: RGB, _ y: RGB, _ t: Double) -> RGB {
        if t <= 0 { return x }   // exact endpoints: no float round-trip error in what we send to the lamp
        if t >= 1 { return y }
        return OKLab.mix(OKLab(x), OKLab(y), t).rgb
    }
}

// MARK: - Colour temperature

public enum Kelvin {
    /// Range the Govee lamps accept for white temperature.
    public static let range: ClosedRange<Int> = 2000...9000

    public static func clamp(_ k: Int) -> Int { min(range.upperBound, max(range.lowerBound, k)) }

    /// Mired (micro reciprocal degrees) — interpolating in mired looks even to the eye.
    public static func mired(_ k: Double) -> Double { 1_000_000 / max(1, k) }
    public static func kelvin(fromMired m: Double) -> Double { 1_000_000 / max(1, m) }

    public static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double {
        let ma = mired(a), mb = mired(b)
        return kelvin(fromMired: ma + (mb - ma) * t)
    }

    /// Black-body approximation (Tanner Helland) — good enough for on-screen swatches and for
    /// blending Kelvin looks with RGB looks.
    public static func rgb(_ kelvin: Double) -> RGB {
        let t = min(40000, max(1000, kelvin)) / 100
        let r: Double, g: Double, b: Double
        if t <= 66 {
            r = 255
            g = 99.4708025861 * log(t) - 161.1195681661
        } else {
            r = 329.698727446 * pow(t - 60, -0.1332047592)
            g = 288.1221695283 * pow(t - 60, -0.0755148492)
        }
        if t >= 66 { b = 255 }
        else if t <= 19 { b = 0 }
        else { b = 138.5177312231 * log(t - 10) - 305.0447927307 }
        func c(_ v: Double) -> Double { min(255, max(0, v)) / 255 }
        return RGB(r: c(r), g: c(g), b: c(b))
    }
}

// MARK: - ColorSpec

/// What colour a lamp should show: a white temperature or an explicit RGB.
public enum ColorSpec: Equatable, Sendable {
    case kelvin(Int)
    case rgb(RGB)

    /// Approximate on-screen colour (for swatches, and mixing Kelvin with RGB).
    public var approxRGB: RGB {
        switch self {
        case .kelvin(let k): return Kelvin.rgb(Double(k))
        case .rgb(let c): return c
        }
    }

    /// Blend two specs. Same kind → natural space (mired / OKLab). Mixed → through RGB,
    /// snapping to `b`'s kind at t == 1 so the final command is exact.
    public static func mix(_ a: ColorSpec, _ b: ColorSpec, _ t: Double) -> ColorSpec {
        if t <= 0 { return a }
        if t >= 1 { return b }
        switch (a, b) {
        case let (.kelvin(x), .kelvin(y)):
            return .kelvin(Int(Kelvin.mix(Double(x), Double(y), t).rounded()))
        case let (.rgb(x), .rgb(y)):
            return .rgb(RGB.mix(x, y, t))
        default:
            return .rgb(RGB.mix(a.approxRGB, b.approxRGB, t))
        }
    }
}

extension ColorSpec: Codable {
    private enum Keys: String, CodingKey { case kelvin, rgb }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let k = try c.decodeIfPresent(Int.self, forKey: .kelvin) {
            self = .kelvin(k)
        } else if let rgb = try c.decodeIfPresent(RGB.self, forKey: .rgb) {
            self = .rgb(rgb)
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "colour needs 'kelvin' or 'rgb'"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .kelvin(let k): try c.encode(k, forKey: .kelvin)
        case .rgb(let v): try c.encode(v, forKey: .rgb)
        }
    }
}

// MARK: - Easing

public enum Easing: String, Codable, Sendable {
    case linear, easeIn, easeOut, easeInOut

    public func apply(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        switch self {
        case .linear: return x
        case .easeIn: return x * x
        case .easeOut: return 1 - (1 - x) * (1 - x)
        case .easeInOut: return x * x * (3 - 2 * x) // smoothstep
        }
    }
}
