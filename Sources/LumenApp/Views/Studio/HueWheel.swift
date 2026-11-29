import LumenCore
import SwiftUI

/// Drag anywhere on the disc: the angle is the hue, the distance from the middle the saturation.
/// (Inline, because the system colour panel is a separate window that gets in the way while playing.)
struct HueWheel: View {
    var color: RGB
    var onChange: (RGB) -> Void

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2
            let hsv = color.hsv
            let angle = hsv.hue * 2 * .pi
            ZStack {
                Circle().fill(AngularGradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 12)
                    .map { Color(RGB(hue: $0, saturation: 1)) }, center: .center))
                Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center,
                                             startRadius: 0, endRadius: radius))
                Circle().stroke(Color.primary.opacity(0.15), lineWidth: 1)
                Circle()
                    .fill(Color(RGB(hue: hsv.hue, saturation: hsv.saturation)))
                    .overlay(Circle().stroke(.white, lineWidth: 2.5))
                    .shadow(color: .black.opacity(0.45), radius: 2)
                    .frame(width: 18, height: 18)
                    .offset(x: cos(angle) * hsv.saturation * (radius - 9),
                            y: sin(angle) * hsv.saturation * (radius - 9))
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let dx = drag.location.x - radius, dy = drag.location.y - radius
                var hue = atan2(dy, dx) / (2 * .pi)
                if hue < 0 { hue += 1 }
                let saturation = min(1, (dx * dx + dy * dy).squareRoot() / (radius - 9))
                onChange(RGB(hue: hue, saturation: saturation))
            })
            .frame(maxWidth: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Colour wheel")
        .accessibilityValue(color.hex)
    }
}

/// A row or grid of colour dots to pick from.
struct SwatchGrid: View {
    static let favourites: [RGB] = [
        RGB(r8: 255, g8: 70, b8: 0), RGB(r8: 255, g8: 140, b8: 40), RGB(r8: 255, g8: 190, b8: 90),
        RGB(r8: 255, g8: 110, b8: 140), RGB(r8: 230, g8: 60, b8: 200), RGB(r8: 130, g8: 50, b8: 255),
        RGB(r8: 40, g8: 90, b8: 255), RGB(r8: 0, g8: 150, b8: 220), RGB(r8: 0, g8: 200, b8: 170),
        RGB(r8: 40, g8: 220, b8: 90), RGB(r8: 160, g8: 230, b8: 60), RGB(r8: 255, g8: 220, b8: 40),
    ]
    var selected: RGB?
    var onPick: (RGB) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
            ForEach(Self.favourites, id: \.self) { swatch in
                Button { onPick(swatch) } label: {
                    Circle().fill(Color(swatch))
                        .overlay(Circle().stroke(selected == swatch ? Color.primary : Color.primary.opacity(0.12),
                                                 lineWidth: selected == swatch ? 2.5 : 1))
                        .frame(height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Colour \(swatch.hex)")
            }
        }
    }
}
