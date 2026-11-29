import LumenCore
import SwiftUI

/// A little dark room with your lamps in it. Click a lamp to edit only that one; click the wall for all of them.
struct StageView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var studio: StudioModel

    var body: some View {
        let motion = studio.look.motion
        let playing = motion != nil && !(studio.live && model.snapshot?.paused == true && model.snapshot?.scene == nil)
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !playing)) { context in
            ZStack {
                LinearGradient(colors: [Color(white: 0.09), Color(white: 0.045)], startPoint: .top, endPoint: .bottom)
                    .onTapGesture { studio.target = .all }
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Array(studio.lamps.enumerated()), id: \.element.id) { index, lamp in
                        FloorLamp(name: lamp.name,
                                  state: state(of: lamp, index: index, at: context.date, playing: playing),
                                  selected: studio.target == .lamp(id: lamp.id),
                                  offline: offline(lamp))
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                studio.target = studio.target == .lamp(id: lamp.id) ? .all : .lamp(id: lamp.id)
                            }
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .environment(\.colorScheme, .dark)
    }

    private func offline(_ lamp: LampConfig) -> Bool {
        guard studio.live, let state = model.snapshot?.lamps.first(where: { $0.id == lamp.id }) else { return false }
        return !state.online
    }

    /// Live: what the lamps are told (motions computed here too, so they glide on screen).
    /// Preview: the draft.
    private func state(of lamp: LampConfig, index: Int, at date: Date, playing: Bool) -> LampState {
        let draft = studio.look.lamps[lamp.id] ?? .off
        let real = model.snapshot?.lamps.first { $0.id == lamp.id }
        if let motion = studio.look.motion, playing {
            let epoch = studio.live ? (model.snapshot?.motionEpoch ?? studio.previewEpoch) : studio.previewEpoch
            return motion.frame(base: draft, lampIndex: index, elapsed: date.timeIntervalSince(epoch))
        }
        if studio.live, let shown = real?.shown { return shown }
        return draft
    }
}

/// A slim vertical light bar washing the wall behind it.
private struct FloorLamp: View {
    var name: String
    var state: LampState
    var selected: Bool
    var offline: Bool

    var body: some View {
        // the eye is far more sensitive than linear: lift dim levels so 5 % is still visible on screen
        let level = state.on ? pow(state.brightness / 100, 0.55) : 0
        let tone = Color(state.color.approxRGB)
        VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                Ellipse()
                    .fill(RadialGradient(colors: [tone.opacity(0.62 * level), tone.opacity(0.2 * level), .clear],
                                         center: .center, startRadius: 4, endRadius: 128))
                    .frame(width: 256, height: 250)
                    .scaleEffect(x: 0.92, y: 1.0)
                VStack(spacing: 0) {
                    ZStack {
                        Capsule().fill(tone.opacity(0.28 * level)).frame(width: 26, height: 168)
                        Capsule().fill(Color(white: 0.16)).frame(width: 11, height: 162)
                        Capsule().fill(tone.opacity(state.on ? 0.25 + 0.75 * level : 0)).frame(width: 7, height: 156)
                    }
                    Rectangle().fill(Color(white: 0.22)).frame(width: 3, height: 26)
                    Capsule().fill(Color(white: 0.22)).frame(width: 52, height: 6)
                }
                .padding(.bottom, 8)
            }
            .frame(height: 228)
            HStack(spacing: 5) {
                if offline { Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange) }
                Text(name).fontWeight(.semibold)
                Text(offline ? "offline" : state.summary).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.caption)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(selected ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.07)))
            .overlay(Capsule().stroke(selected ? Color.accentColor : .clear, lineWidth: 1.5))
        }
        .help("Click to edit only \(name)")
    }
}
