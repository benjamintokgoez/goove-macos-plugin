import AppKit
import LumenCore
import SwiftUI

extension Color {
    init(_ c: RGB) { self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1) }
}

extension RGB {
    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        self.init(r: Double(ns.redComponent), g: Double(ns.greenComponent), b: Double(ns.blueComponent))
    }
}

extension LampState {
    var swatch: Color { Color(color.approxRGB) }
    var summary: String {
        guard on else { return "Off" }
        let c: String
        switch color { case .kelvin(let k): c = "\(k) K"; case .rgb(let v): c = v.hex }
        return "\(Int(brightness.rounded()))% · \(c)"
    }
}

enum Gradients {
    /// Warm → cool white across the Govee range.
    static let kelvin: [Color] = stride(from: 2000, through: 9000, by: 500).map { Color(Kelvin.rgb(Double($0))) }
}

/// A slider whose track is a gradient (Kelvin bar, brightness bar). Reports drag start/end so callers can
/// ignore incoming state while the user is dragging.
struct GradientSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var colors: [Color]
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 8)
                    .overlay(Capsule().stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                    .frame(width: 16, height: 16)
                    .offset(x: min(max(0, t), 1) * (w - 16))
            }
            .frame(height: 18)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if !dragging { dragging = true; onEditingChanged(true) }
                    let p = min(max(0, (g.location.x - 8) / (w - 16)), 1)
                    value = range.lowerBound + p * (range.upperBound - range.lowerBound)
                }
                .onEnded { _ in dragging = false; onEditingChanged(false) })
        }
        .frame(height: 18)
    }
}

/// Glowing lamp swatch used in the popover cards and the Scenes editor.
struct LampGlow: View {
    var state: LampState?
    var online = true
    var size: CGFloat = 54

    var body: some View {
        let color = (state?.on ?? false) ? (state?.swatch ?? .gray) : Color.gray.opacity(0.35)
        ZStack {
            Circle().fill(RadialGradient(colors: [color.opacity((state?.on ?? false) ? 0.55 : 0.0), .clear],
                                         center: .center, startRadius: size * 0.2, endRadius: size * 0.95))
                .frame(width: size * 1.7, height: size * 1.7)
            Circle().fill(color).frame(width: size, height: size)
                .overlay(Circle().stroke(Color.primary.opacity(0.2), lineWidth: 1))
            if !online {
                Image(systemName: "wifi.exclamationmark").font(.system(size: size * 0.4)).foregroundStyle(.orange)
            }
        }
        .frame(width: size * 1.7, height: size * 1.7)
        .animation(.easeInOut(duration: 0.3), value: state?.brightness)
    }
}

extension KeepMode {
    var title: String {
        switch self {
        case .off: return "Off"
        case .today: return "Today"
        case .always: return "Always"
        }
    }
    var explanation: String {
        switch self {
        case .off: return "A look you pick lasts until an automation takes over."
        case .today: return "Your look comes back after calls, breaks and restarts. A new day starts fresh."
        case .always: return "Your look comes back after calls, breaks and restarts, until you choose Back to automatic."
        }
    }
}

extension Condition {
    /// An SF Symbol that stands for what the automation waits for.
    var symbol: String {
        switch self {
        case .camera: return "video.fill"
        case .microphone: return "mic.fill"
        case .focus: return "moon.circle.fill"
        case .screenLocked: return "lock.fill"
        case .systemAsleep: return "powersleep"
        case .idle, .userPresent: return "figure.walk"
        case .frontmostApp: return "macwindow"
        case .sinceFirstActivityToday: return "sunrise.fill"
        case .timeWindow: return "clock"
        case .always: return "infinity"
        case .not(let c): return c.symbol
        case .all(let cs):
            return (cs.first { $0.isForTheMoment } ?? cs.last)?.symbol ?? "bolt"
        case .any(let cs): return cs.first?.symbol ?? "bolt"
        }
    }
}

struct SectionLabel: View {
    var text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
    }
}
