import Combine
import Foundation
import LumenCore

/// State of the Studio window. The rule it follows: what you see is what you edit. While "Live on lamps" is on,
/// the draft mirrors whatever the lamps are doing, and every edit is sent to them. With it off, the draft is yours
/// alone and nothing changes in the room.
@MainActor
final class StudioModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case white = "White", colour = "Colour", motion = "Motion"
        var id: String { rawValue }
    }

    @Published private(set) var look = StudioLook()
    @Published var target: LampTarget = .all
    @Published var tab: Tab = .white
    @Published private(set) var live = true
    /// The library look the draft came from, so its note stays visible while you tweak it.
    @Published private(set) var item: LibraryLook?
    @Published private(set) var adjusted = false
    /// Which colour of a motion's palette is being edited.
    @Published var paletteIndex = 0
    /// Motion clock while previewing.
    @Published private(set) var previewEpoch = Date()

    private weak var app: AppModel?
    private var savedName: String?
    private var loaded = false
    /// Something was chosen or changed while previewing, so going live has something to send.
    private var previewEdited = false

    // Sending: sliders fire far faster than lamps need, and our own change takes a moment to echo back.
    private var awaitingEcho: LumenScene?
    private var sentAt = Date.distantPast
    private var trailing: Task<Void, Never>?
    private static let sendGap: TimeInterval = 0.1

    /// Two stand-in lamps so the Studio also works before any lamp is set up.
    static let previewLamps = [LampConfig(id: "preview-left", name: "Left"), LampConfig(id: "preview-right", name: "Right")]

    var lamps: [LampConfig] {
        guard let configured = app?.config.lamps, !configured.isEmpty else { return Self.previewLamps }
        return configured
    }

    private static let adjustedSuffix = ", adjusted"

    var title: String {
        guard let base = item?.name ?? savedName else { return "Custom look" }
        return adjusted && !base.hasSuffix(Self.adjustedSuffix) ? base + Self.adjustedSuffix : base
    }

    var selected: LampState { look.state(for: target, order: lamps) }

    func attach(_ app: AppModel) {
        self.app = app
        if let s = app.snapshot { follow(s) }
    }

    // MARK: Following the lamps

    func follow(_ s: Snapshot) {
        guard live else { return }
        // an edit is still waiting to be sent: what the lamps report is older than what is in the editor
        guard trailing == nil else { return }
        if let sent = awaitingEcho {
            if s.scene == sent {
                awaitingEcho = nil
                return
            }
            if Date().timeIntervalSince(sentAt) < 1.5 { return } // an older state, still in flight
            awaitingEcho = nil
        }
        if loaded, s.scene == nil { return } // paused: keep what is in the editor
        var incoming = StudioLook(motion: s.motion)
        for lamp in lamps {
            let state = s.lamps.first { $0.id == lamp.id }
            if let setting = state?.base ?? state?.target ?? state?.shown { incoming.lamps[lamp.id] = setting }
        }
        // before the first real data, stand-in lamps start with a calm default
        if incoming.lamps.isEmpty {
            if loaded { return }
            incoming = SceneLibrary.moments[4].look(for: lamps)
        }
        let first = !loaded
        loaded = true
        guard incoming != look || first else { return }
        look = incoming
        adopt(sceneID: s.scene?.id, name: s.scene?.name)
        if first { tab = preferredTab(for: incoming) }
        if case .lamp(let id) = target, incoming.lamps[id] == nil { target = .all }
    }

    private func adopt(sceneID: String?, name: String?) {
        let found = sceneID.flatMap { SceneLibrary.look(sceneID: $0) }
        item = found
        adjusted = false
        savedName = found == nil ? (name == "Manual" ? nil : name) : nil
    }

    private func preferredTab(for look: StudioLook) -> Tab {
        if look.motion != nil { return .motion }
        if case .rgb = look.state(for: .all, order: lamps).color { return .colour }
        return .white
    }

    // MARK: Choosing

    func use(_ choice: LibraryLook) {
        look = choice.look(for: lamps)
        item = choice
        adjusted = false
        savedName = nil
        target = .all
        paletteIndex = 0
        tab = preferredTab(for: look)
        previewEpoch = Date()
        if !live { previewEdited = true }
        send(restartMotion: true, fade: 1.2)
    }

    /// One of your saved scenes. It is played as saved, so "follow daylight" settings keep following.
    func use(_ scene: LumenScene) {
        let daylight = app?.snapshot?.daylight ?? .neutral
        look = StudioLook(scene: scene, lamps: lamps, current: look.lamps, daylight: daylight)
        item = SceneLibrary.look(sceneID: scene.id)
        adjusted = false
        savedName = scene.name
        target = .all
        paletteIndex = 0
        tab = preferredTab(for: look)
        previewEpoch = Date()
        if !live { previewEdited = true }
        guard live, let app else { return }
        cancelTrailing()
        awaitingEcho = scene
        sentAt = Date()
        app.play(scene)
    }

    /// Saving only names what is in the editor. It must not change the lamps or the remembered look.
    func nowSavedAs(_ scene: LumenScene) {
        item = nil
        savedName = scene.name
        adjusted = false
    }

    // MARK: Editing

    func setBrightness(_ value: Double) {
        look.apply(brightness: value.rounded(), to: target)
        edited()
    }

    func setPower(_ on: Bool) {
        look.apply(power: on, to: target)
        edited(fade: 0.6)
    }

    func setColor(_ color: ColorSpec) {
        look.apply(color: color, to: target)
        edited()
    }

    func editMotion(_ change: (inout Motion) -> Void) {
        guard var motion = look.motion else { return }
        change(&motion)
        guard motion != look.motion else { return }
        look.motion = motion
        edited()
    }

    /// Start (or switch to) a moving style, or stop moving with nil.
    func choose(style: Motion.Style?) {
        guard let style else {
            guard look.motion != nil else { return }
            look.motion = nil
            edited(fade: 1)
            return
        }
        guard look.motion?.style != style else { return }
        let starter = SceneLibrary.moving.compactMap(\.motion).first { $0.style == style }
            ?? Motion(style: style, colors: [selected.color])
        var motion = starter
        // keep a palette you have built when switching between styles that loop
        if let old = look.motion, !old.style.isOneShot, !style.isOneShot { motion.colors = old.colors }
        look.motion = motion
        for lamp in lamps where look.lamps[lamp.id]?.on == false { look.lamps[lamp.id]?.on = true }
        target = .all
        paletteIndex = 0
        previewEpoch = Date()
        edited(restartMotion: true, fade: 1.2)
    }

    func addColor() {
        editMotion { m in
            guard m.colors.count < Motion.maxColors else { return }
            let hue = (m.colors.last?.approxRGB.hsv.hue ?? 0) + 0.17
            m.colors.append(.rgb(RGB(hue: hue, saturation: 0.8)))
        }
        paletteIndex = max(0, (look.motion?.colors.count ?? 1) - 1)
    }

    func removeColor() {
        let index = paletteIndex
        editMotion { m in
            guard m.colors.count > 1, m.colors.indices.contains(index) else { return }
            m.colors.remove(at: index)
        }
        paletteIndex = max(0, min(paletteIndex, (look.motion?.colors.count ?? 1) - 1))
    }

    func setPaletteColor(_ color: ColorSpec) {
        let index = paletteIndex
        editMotion { m in if m.colors.indices.contains(index) { m.colors[index] = color } }
    }

    private func edited(restartMotion: Bool = false, fade: Double = 0.3) {
        adjusted = true
        if !live { previewEdited = true }
        send(restartMotion: restartMotion, fade: fade)
    }

    // MARK: Live / preview

    func setLive(_ on: Bool) {
        guard on != live else { return }
        if on {
            // Only looking around must not send anything: it would replace the remembered look with a copy of
            // whatever happened to be showing.
            guard previewEdited else { return discardPreview() }
            live = true
            send(restartMotion: false, fade: 1.2)
        } else {
            live = false
            previewEdited = false
            previewEpoch = app?.snapshot?.motionEpoch ?? Date()
            cancelTrailing()
            awaitingEcho = nil
        }
    }

    /// Drop the draft and mirror the lamps again.
    func discardPreview() {
        previewEdited = false
        live = true
        loaded = false
        awaitingEcho = nil
        if let s = app?.snapshot { follow(s) }
    }

    // MARK: Sending

    private var sceneToSend: LumenScene {
        let id = (item != nil && !adjusted) ? item!.sceneID : "studio-custom"
        return look.scene(id: id, name: title, symbol: item?.symbol ?? "sparkles", lamps: lamps)
    }

    private func send(restartMotion: Bool, fade: Double) {
        guard live, app?.config.lamps.isEmpty == false else { return }
        cancelTrailing()
        let wait = Self.sendGap - Date().timeIntervalSince(sentAt)
        if wait <= 0 || restartMotion {
            transmit(restartMotion: restartMotion, fade: fade)
        } else {
            // too soon: send the newest value once the gap has passed, so the last one always arrives
            trailing = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.trailing = nil
                self.transmit(restartMotion: false, fade: fade)
            }
        }
    }

    private func transmit(restartMotion: Bool, fade: Double) {
        let scene = sceneToSend
        awaitingEcho = scene
        sentAt = Date()
        app?.play(scene, name: scene.name, fade: fade, restartMotion: restartMotion)
    }

    private func cancelTrailing() {
        trailing?.cancel()
        trailing = nil
    }
}
