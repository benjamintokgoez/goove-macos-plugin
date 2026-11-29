import LumenCore
import SwiftUI

/// Right column: fine-tune white, colour or motion, with an honest note about the look you started from.
struct InspectorColumn: View {
    @ObservedObject var studio: StudioModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $studio.tab) {
                ForEach(StudioModel.Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(12)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch studio.tab {
                    case .white: whiteControls
                    case .colour: colourControls
                    case .motion: MotionControls(studio: studio)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
            }
            if let item = studio.item {
                Divider()
                AboutLook(item: item).padding(12)
            }
        }
    }

    // MARK: White

    private static let whites: [(String, Int)] = [("Candle", 2000), ("Warm", 2700), ("Soft", 3200),
                                                  ("Neutral", 4000), ("Daylight", 5000), ("Cool", 6500)]

    private var kelvin: Int {
        if case .kelvin(let k) = studio.selected.color { return k }
        return 4000
    }
    private var isWhite: Bool {
        if case .kelvin = studio.selected.color { return true }
        return false
    }

    @ViewBuilder private var whiteControls: some View {
        TargetPicker(studio: studio)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                // verbatim: kelvin is written "4000 K" everywhere, never with a thousands separator
                Text(verbatim: isWhite ? "\(kelvin) K" : "Colour").font(.title2.weight(.semibold).monospacedDigit())
                Spacer()
                Text(isWhite ? (kelvin < 3300 ? "warm" : (kelvin < 5000 ? "neutral" : "cool")) : "drag to switch to white")
                    .font(.caption).foregroundStyle(.secondary)
            }
            GradientSlider(value: Binding(get: { Double(kelvin) },
                                          set: { studio.setColor(.kelvin(Int(($0 / 50).rounded()) * 50)) }),
                           range: 2000...9000, colors: Gradients.kelvin)
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(Self.whites, id: \.1) { name, k in
                Button { studio.setColor(.kelvin(k)) } label: {
                    VStack(spacing: 4) {
                        Circle().fill(Color(Kelvin.rgb(Double(k)))).frame(width: 26, height: 26)
                            .overlay(Circle().stroke(Color.primary.opacity(0.15)))
                        Text(name).font(.caption)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 9)
                        .fill(Color.primary.opacity(isWhite && kelvin == k ? 0.13 : 0.05)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Colour

    @ViewBuilder private var colourControls: some View {
        TargetPicker(studio: studio)
        HueWheel(color: studio.selected.color.approxRGB) { studio.setColor(.rgb($0)) }
            .frame(maxWidth: 210).frame(maxWidth: .infinity)
        SwatchGrid(selected: rgbValue) { studio.setColor(.rgb($0)) }
        HexField(color: studio.selected.color.approxRGB) { studio.setColor(.rgb($0)) }
        Text("Brightness is the slider under the lamps.").font(.caption).foregroundStyle(.secondary)
    }

    private var rgbValue: RGB? {
        if case .rgb(let v) = studio.selected.color { return v }
        return nil
    }
}

struct TargetPicker: View {
    @ObservedObject var studio: StudioModel

    var body: some View {
        Picker("Change", selection: $studio.target) {
            Text(studio.lamps.count == 2 ? "Both" : "All").tag(LampTarget.all)
            ForEach(studio.lamps) { Text($0.name).tag(LampTarget.lamp(id: $0.id)) }
        }
        .pickerStyle(.segmented).labelsHidden()
    }
}

private struct HexField: View {
    var color: RGB
    var onCommit: (RGB) -> Void
    @State private var text = ""

    var body: some View {
        HStack {
            Text("Hex").foregroundStyle(.secondary)
            TextField("#RRGGBB", text: $text)
                .textFieldStyle(.roundedBorder).font(.body.monospaced()).frame(width: 100)
                .onSubmit { if let v = RGB(hex: text) { onCommit(v) } else { text = color.hex } }
        }
        .font(.callout)
        .onAppear { text = color.hex }
        .onChange(of: color) { text = $0.hex }
    }
}

// MARK: - Motion

struct MotionControls: View {
    @ObservedObject var studio: StudioModel
    @State private var editingWhite = false

    private static let styles: [(Motion.Style, String, String)] = [
        (.drift, "paintpalette", "Colours glide one into the next"),
        (.breathe, "wind", "Rises and falls at a breathing pace"),
        (.wave, "wave.3.right", "A soft swell from lamp to lamp"),
        (.fireside, "flame", "A slow, irregular glow"),
        (.sunrise, "sunrise", "Once: from almost dark to bright"),
        (.windDown, "sunset", "Once: down to almost dark"),
    ]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            styleButton(nil, "Still", "pause.circle", "No movement")
            ForEach(Self.styles, id: \.0) { style, symbol, help in
                styleButton(style, style.title, symbol, help)
            }
        }
        if let motion = studio.look.motion {
            palette(motion)
            speed(motion)
            if !motion.style.isOneShot, studio.lamps.count > 1 { spread(motion) }
            if [.breathe, .wave, .fireside].contains(motion.style) { depth(motion) }
            if motion.style == .windDown {
                Toggle("Switch off at the end", isOn: Binding(get: { motion.endsOff },
                                                              set: { v in studio.editMotion { $0.endsOff = v } }))
            }
            Label("Kept slow on purpose, and Lumen slows down quick back-and-forth changes it sends. Visible movement draws the eye, so use a still look to concentrate.",
                  systemImage: "checkmark.shield")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Pick a style to make your look move. It starts from ready-made colours that you can change.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func styleButton(_ style: Motion.Style?, _ title: String, _ symbol: String, _ help: String) -> some View {
        let selected = studio.look.motion?.style == style
        return Button { studio.choose(style: style) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 15)).frame(height: 18)
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(selected ? 0.13 : 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func palette(_ motion: Motion) -> some View {
        let colors = motion.palette
        let index = min(studio.paletteIndex, colors.count - 1)
        let current = colors[index]
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel(motion.style.isOneShot ? "Colours, first to last" : "Colours")
            HStack(spacing: 8) {
                ForEach(Array(colors.enumerated()), id: \.offset) { i, color in
                    Button {
                        studio.paletteIndex = i
                        if case .kelvin = color { editingWhite = true } else { editingWhite = false }
                    } label: {
                        Circle().fill(Color(color.approxRGB)).frame(width: 28, height: 28)
                            .overlay(Circle().stroke(i == index ? Color.accentColor : Color.primary.opacity(0.2),
                                                     lineWidth: i == index ? 3 : 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Colour \(i + 1)")
                }
                Spacer(minLength: 0)
                Button { studio.addColor() } label: { Image(systemName: "plus") }
                    .disabled(colors.count >= Motion.maxColors).help("Add a colour")
                Button { studio.removeColor() } label: { Image(systemName: "minus") }
                    .disabled(colors.count <= 1).help("Remove the selected colour")
            }
            Picker("", selection: $editingWhite) {
                Text("Colour").tag(false); Text("White").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            if editingWhite {
                GradientSlider(value: Binding(
                    get: { if case .kelvin(let k) = current { return Double(k) }; return 3000 },
                    set: { studio.setPaletteColor(.kelvin(Int(($0 / 50).rounded()) * 50)) }),
                               range: 2000...9000, colors: Gradients.kelvin)
            } else {
                HueWheel(color: current.approxRGB) { studio.setPaletteColor(.rgb($0)) }
                    .frame(maxWidth: 130).frame(maxWidth: .infinity)
                SwatchGrid(selected: nil) { studio.setPaletteColor(.rgb($0)) }
            }
        }
        .onAppear { if case .kelvin = current { editingWhite = true } else { editingWhite = false } }
    }

    private func speed(_ motion: Motion) -> some View {
        let range = motion.style.periodRange
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionLabel(motion.style.isOneShot ? "Length" : "Speed")
                Spacer()
                Text(motion.speedLabel).font(.caption).foregroundStyle(.secondary)
            }
            switch motion.style {
            case .sunrise, .windDown:
                Slider(value: Binding(get: { motion.effectivePeriod / 60 },
                                      set: { v in studio.editMotion { $0.period = v.rounded() * 60 } }), in: 1...60)
            case .breathe:
                Slider(value: Binding(get: { 60 / motion.effectivePeriod },
                                      set: { v in studio.editMotion { $0.period = 60 / ((v * 2).rounded() / 2) } }),
                       in: 3...10)
            default:
                // right = faster; a logarithmic scale gives the slow end as much room as the fast end
                HStack(spacing: 6) {
                    Image(systemName: "tortoise").font(.caption).foregroundStyle(.secondary)
                    Slider(value: Binding(
                        get: { log(range.upperBound / motion.effectivePeriod) / log(range.upperBound / range.lowerBound) },
                        set: { t in studio.editMotion {
                            $0.period = (range.upperBound * pow(range.lowerBound / range.upperBound, t)).rounded()
                        } }), in: 0...1)
                    Image(systemName: "hare").font(.caption).foregroundStyle(.secondary)
                }
            }
            if motion.style.isOneShot { RampProgress(studio: studio, motion: motion) }
        }
    }

    private func spread(_ motion: Motion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel("The lamps move")
            Picker("", selection: Binding(
                get: { [0.0, 0.25, 0.5].min { abs($0 - motion.spread) < abs($1 - motion.spread) } ?? 0 },
                set: { v in studio.editMotion { $0.spread = v } })) {
                Text("Together").tag(0.0); Text("Staggered").tag(0.25); Text("Opposite").tag(0.5)
            }
            .pickerStyle(.segmented).labelsHidden()
        }
    }

    private func depth(_ motion: Motion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel("How much it dims")
            Slider(value: Binding(get: { min(motion.depth, motion.style == .fireside ? 0.4 : 0.9) },
                                  set: { v in studio.editMotion { $0.depth = (v * 20).rounded() / 20 } }),
                   in: 0.05...(motion.style == .fireside ? 0.4 : 0.9))
        }
    }
}

private struct RampProgress: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var studio: StudioModel
    var motion: Motion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let epoch = studio.live ? (model.snapshot?.motionEpoch ?? studio.previewEpoch) : studio.previewEpoch
            let done = motion.progress(elapsed: context.date.timeIntervalSince(epoch))
            VStack(alignment: .leading, spacing: 2) {
                ProgressView(value: done)
                Text(done >= 1 ? "Finished" : "\(Int((done * motion.effectivePeriod / 60).rounded(.down))) of \(Int((motion.effectivePeriod / 60).rounded())) min")
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

// MARK: - About

private struct AboutLook: View {
    var item: LibraryLook

    private var tint: Color {
        switch item.evidence {
        case .bestSupported: return .green
        case .some: return .teal
        case .weak: return .orange
        case .guideline: return .blue
        case .taste: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("About \(item.name)").font(.caption.weight(.semibold))
                Spacer()
                Text(item.evidence.label).font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(tint.opacity(0.18)))
            }
            Text(item.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
