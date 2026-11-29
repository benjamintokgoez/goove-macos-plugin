import LumenCore
import SwiftUI

struct DaylightTab: View {
    @EnvironmentObject var model: AppModel

    private var env: TimeEnv { TimeEnv(calendar: .current, location: model.config.location) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("This is what the lamps do when no automation applies: a smooth curve through your keyframes, repeating every day.")
                    .font(.callout).foregroundStyle(.secondary)

                CurvePlot(curve: model.config.curve, env: env, now: model.snapshot?.facts.now ?? Date())
                    .frame(height: 170)

                HStack {
                    Menu("Presets") {
                        Button("Standard") { model.updateConfig { $0.curve = .standard } }
                        Button("Dim evenings (for a 23:00 bedtime)") { model.updateConfig { $0.curve = .dimEvenings } }
                        Button("Early bird") { model.updateConfig { $0.curve = .earlyBird } }
                        Button("Night owl") { model.updateConfig { $0.curve = .nightOwl } }
                    }.fixedSize()
                    Button { model.updateConfig { $0.curve.keys.append(CurveKey(at: .at(12), kelvin: 5000, brightness: 80)) } } label: { Label("Add keyframe", systemImage: "plus") }
                    Spacer()
                    let sun = env.sun(on: Date())
                    Text("Sunrise \(formatMinutes(sun.sunrise)) · Sunset \(formatMinutes(sun.sunset))\(model.config.location == nil ? " (default; set location)" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }

                GroupBox("Location (for sunrise/sunset anchors)") {
                    HStack {
                        TextField("Latitude", value: Binding(get: { model.config.location?.latitude ?? 0 },
                                                             set: { v in model.updateConfig { $0.location = GeoLocation(latitude: v, longitude: $0.location?.longitude ?? 0) } }),
                                  format: .number).frame(width: 110)
                        TextField("Longitude", value: Binding(get: { model.config.location?.longitude ?? 0 },
                                                              set: { v in model.updateConfig { $0.location = GeoLocation(latitude: $0.location?.latitude ?? 0, longitude: v) } }),
                                  format: .number).frame(width: 110)
                        Button("Clear") { model.updateConfig { $0.location = nil } }.disabled(model.config.location == nil)
                    }.padding(4)
                }

                GroupBox("Keyframes") {
                    VStack(spacing: 10) {
                        ForEach(Array(model.config.curve.keys.enumerated()), id: \.offset) { i, key in
                            HStack(spacing: 10) {
                                AnchorEditor(anchor: keyBinding(i, \.at, key.at)).frame(width: 250, alignment: .leading)
                                GradientSlider(value: Binding(get: { Double(key.kelvin) }, set: { v in setKey(i) { $0.kelvin = Int(v / 50) * 50 } }),
                                               range: 2000...9000, colors: Gradients.kelvin).frame(width: 130)
                                Text("\(key.kelvin) K").font(.caption.monospacedDigit()).frame(width: 52)
                                GradientSlider(value: Binding(get: { key.brightness }, set: { v in setKey(i) { $0.brightness = v.rounded() } }),
                                               range: 0...100, colors: [.black, .white]).frame(width: 90)
                                Text(key.brightness < 1 ? "off" : "\(Int(key.brightness))%").font(.caption.monospacedDigit()).frame(width: 36)
                                Button(role: .destructive) { model.updateConfig { $0.curve.keys.remove(at: i) } } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless).disabled(model.config.curve.keys.count <= 1)
                            }
                        }
                    }.padding(6)
                }
                Text("Tip: two consecutive keyframes at “off” keep the lamps dark between them (that's how the night works).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding()
        }
    }

    private func keyBinding<T>(_ i: Int, _ kp: WritableKeyPath<CurveKey, T>, _ current: T) -> Binding<T> {
        Binding(get: { current }, set: { v in setKey(i) { $0[keyPath: kp] = v } })
    }

    private func setKey(_ i: Int, _ f: (inout CurveKey) -> Void) {
        model.updateConfig { c in if c.curve.keys.indices.contains(i) { f(&c.curve.keys[i]) } }
    }
}

/// 24 h plot: colour strip = Kelvin through the day, line = brightness, marker = now.
struct CurvePlot: View {
    var curve: CircadianCurve
    var env: TimeEnv
    var now: Date

    var body: some View {
        Canvas { ctx, size in
            let cal = env.calendar
            let day = cal.startOfDay(for: now)
            let stripH: CGFloat = 26
            let plotTop = stripH + 6
            let plotH = size.height - plotTop - 16
            let steps = 144
            let w = size.width / CGFloat(steps)

            var line = Path()
            for s in 0...steps {
                let minutes = Double(s) * 10
                let t = cal.date(byAdding: .minute, value: Int(minutes), to: day) ?? day
                let sample = curve.sample(at: t, env: env)
                if s < steps {
                    let c = sample.brightness < 0.5 ? Color.black.opacity(0.85) : Color(Kelvin.rgb(sample.kelvin))
                    ctx.fill(Path(CGRect(x: CGFloat(s) * w, y: 0, width: w + 0.5, height: stripH)), with: .color(c))
                }
                let p = CGPoint(x: CGFloat(s) * w, y: plotTop + plotH * (1 - CGFloat(sample.brightness / 100)))
                if s == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            ctx.stroke(line, with: .color(.accentColor), lineWidth: 2)

            for h in stride(from: 0, through: 24, by: 3) {
                let x = size.width * CGFloat(h) / 24
                ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: plotTop)); $0.addLine(to: CGPoint(x: x, y: plotTop + plotH)) },
                           with: .color(.secondary.opacity(0.25)), lineWidth: 0.5)
                ctx.draw(Text(String(format: "%02d", h % 24)).font(.system(size: 9)).foregroundColor(.secondary),
                         at: CGPoint(x: min(max(x, 8), size.width - 8), y: size.height - 6))
            }
            let nowX = size.width * CGFloat(env.minuteOfDay(now) / 1440)
            ctx.stroke(Path { $0.move(to: CGPoint(x: nowX, y: 0)); $0.addLine(to: CGPoint(x: nowX, y: plotTop + plotH)) },
                       with: .color(.primary), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
