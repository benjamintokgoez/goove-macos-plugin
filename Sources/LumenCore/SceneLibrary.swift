import Foundation

/// How much the research review behind this library supports a look. Wording follows
/// `reports/Lighting effects on states of mind.md`; see docs/STUDIO.md before changing a note.
public enum EvidenceLevel: String, Sendable {
    /// Dim evenings and the body clock: the best-supported area.
    case bestSupported
    /// Small or mixed studies point this way.
    case some
    case weak
    /// Workplace standards or viewing conventions, not trials of homes or comfort.
    case guideline
    /// No claim at all.
    case taste

    public var label: String {
        switch self {
        case .bestSupported: return "Best-supported area"
        case .some: return "Some evidence"
        case .weak: return "Weak evidence"
        case .guideline: return "Guideline, not a trial"
        case .taste: return "Pure taste"
        }
    }
}

/// A ready-made starting point in the Studio. No lamp ids: the per-lamp values are handed out in lamp order.
public struct LibraryLook: Identifiable, Sendable {
    public enum Group: String, CaseIterable, Sendable { case moment, moving }

    public var id: String
    public var name: String
    public var symbol: String
    public var group: Group
    public var evidence: EvidenceLevel
    /// What to expect, honestly. Short: it is shown next to the controls.
    public var note: String
    /// One state per lamp, repeated if there are more lamps.
    public var states: [LampState]
    public var motion: Motion?

    /// Scene ids made from library looks carry this prefix, so the Studio recognises one again after a restart.
    public static let idPrefix = "look-"
    public var sceneID: String { LibraryLook.idPrefix + id }

    public func look(for lamps: [LampConfig]) -> StudioLook {
        var out = StudioLook(motion: motion)
        for (i, lamp) in lamps.enumerated() { out.lamps[lamp.id] = states[i % max(1, states.count)] }
        return out
    }

    public func scene(for lamps: [LampConfig]) -> LumenScene {
        look(for: lamps).scene(id: sceneID, name: name, symbol: symbol, lamps: lamps)
    }
}

public enum SceneLibrary {
    public static let all: [LibraryLook] = moments + moving

    public static func look(sceneID: String) -> LibraryLook? { all.first { $0.sceneID == sceneID } }

    private static func white(_ kelvin: Int, _ brightness: Double) -> LampState {
        LampState(on: true, brightness: brightness, color: .kelvin(kelvin))
    }
    private static func tint(_ r: Int, _ g: Int, _ b: Int, _ brightness: Double) -> LampState {
        LampState(on: true, brightness: brightness, color: .rgb(RGB(r8: r, g8: g, b8: b)))
    }
    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> ColorSpec { .rgb(RGB(r8: r, g8: g, b8: b)) }

    // MARK: Still looks

    public static let moments: [LibraryLook] = [
        LibraryLook(id: "focus", name: "Focus", symbol: "brain.head.profile", group: .moment, evidence: .weak,
                    note: "In studies brighter light made people a little less sleepy and a bit quicker, not more accurate. No colour temperature is proven best.",
                    states: [white(4800, 85)]),
        LibraryLook(id: "reading", name: "Reading", symbol: "book.fill", group: .moment, evidence: .guideline,
                    note: "Workplace standards ask for about 500 lux on the page. Move a lamp close, to the side. Pick the white you like.",
                    states: [white(4000, 90)]),
        LibraryLook(id: "screen", name: "Screen work", symbol: "display", group: .moment, evidence: .guideline,
                    note: "Keep the room softly lit around the screen, and the lamps out of its reflections.",
                    states: [white(4000, 45)]),
        LibraryLook(id: "video-call", name: "Video call", symbol: "video.fill", group: .moment, evidence: .weak,
                    note: "Placement matters most: lamps in front of you and a little to the side, never behind. The numbers are only a starting point.",
                    states: [white(4500, 75), white(4500, 55)]),
        LibraryLook(id: "relax", name: "Relax", symbol: "sofa.fill", group: .moment, evidence: .weak,
                    note: "Dim, warm light tends to look cosy. That it actually calms you has weak to moderate support.",
                    states: [white(2700, 35)]),
        LibraryLook(id: "chill", name: "Chill", symbol: "cup.and.saucer.fill", group: .moment, evidence: .taste,
                    note: "A warm accent next to a soft white. No colour has a proven calming effect.",
                    states: [tint(255, 140, 60, 35), white(2400, 28)]),
        LibraryLook(id: "gaming", name: "Gaming", symbol: "gamecontroller.fill", group: .moment, evidence: .taste,
                    note: "For atmosphere only. No study found that room colour changes how well you play.",
                    states: [tint(130, 50, 255, 45), tint(0, 140, 255, 45)]),
        LibraryLook(id: "film", name: "Film night", symbol: "film", group: .moment, evidence: .guideline,
                    note: "For true picture colours: a dim neutral glow behind the screen and no light on it. A viewing convention, not proven comfort.",
                    states: [white(6500, 8)]),
        LibraryLook(id: "evening", name: "Evening", symbol: "moon.haze.fill", group: .moment, evidence: .bestSupported,
                    note: "Dim first, warm second. In the last 3 hours before bed keep all light low. Your lamps' real output has not been measured.",
                    states: [white(2400, 18)]),
        LibraryLook(id: "night-light", name: "Night light", symbol: "moon.fill", group: .moment, evidence: .guideline,
                    note: "Off is best for sleep. If you need to see, keep it dim, low and out of view. Red is not proven sleep-safe.",
                    states: [tint(255, 70, 0, 3)]),
    ]

    // MARK: Moving looks

    public static let moving: [LibraryLook] = [
        LibraryLook(id: "sunrise", name: "Sunrise", symbol: "sunrise.fill", group: .moving, evidence: .some,
                    note: "About 30 minutes of growing light made waking feel easier in small studies. Your Mac has to stay awake to play it.",
                    states: [white(4500, 100)],
                    motion: Motion(style: .sunrise, colors: [.kelvin(2000), .kelvin(2400), .kelvin(3200), .kelvin(4500)])),
        LibraryLook(id: "wind-down", name: "Wind down", symbol: "sunset.fill", group: .moving, evidence: .bestSupported,
                    note: "Fades to off. Dim evenings are well supported; this particular ramp was not tested.",
                    states: [white(3000, 35)],
                    motion: Motion(style: .windDown, colors: [.kelvin(3000), .kelvin(2400), .kelvin(2000)])),
        LibraryLook(id: "breathing", name: "Breathing", symbol: "wind", group: .moving, evidence: .weak,
                    note: "Breathe in as it brightens, out as it dims. A relaxing effect is not proven. Stop if it feels uncomfortable.",
                    states: [white(2700, 45)],
                    motion: Motion(style: .breathe, colors: [.kelvin(2700), .kelvin(2200)], depth: 0.7)),
        LibraryLook(id: "aurora", name: "Aurora", symbol: "sparkles", group: .moving, evidence: .taste,
                    note: "A slow drift of colour. Movement can pull your eye, so leave it off when you need to concentrate.",
                    states: [white(4000, 40)],
                    motion: Motion(style: .drift, colors: [rgb(0, 220, 140), rgb(0, 150, 200), rgb(120, 80, 230)],
                                   period: 45, spread: 0.33)),
        LibraryLook(id: "ocean", name: "Ocean", symbol: "water.waves", group: .moving, evidence: .taste,
                    note: "Slow blues and teals. Nature-like light is not shown to calm anyone.",
                    states: [white(4000, 38)],
                    motion: Motion(style: .drift, colors: [rgb(0, 80, 220), rgb(0, 160, 190), rgb(30, 120, 255)],
                                   period: 54, spread: 0.5)),
        LibraryLook(id: "sunset-glow", name: "Sunset glow", symbol: "sun.horizon.fill", group: .moving, evidence: .taste,
                    note: "Amber, peach and rose, changing slowly.",
                    states: [white(2700, 35)],
                    motion: Motion(style: .drift, colors: [rgb(255, 150, 50), rgb(255, 120, 80), rgb(230, 100, 140),
                                                           rgb(255, 160, 90)], period: 64, spread: 0.25)),
        LibraryLook(id: "fireside", name: "Fireside", symbol: "flame.fill", group: .moving, evidence: .taste,
                    note: "A gentle, unhurried glow. Whether fire-like lamp light relaxes people has not been tested.",
                    states: [white(2200, 40)],
                    motion: Motion(style: .fireside, colors: [.kelvin(2200), rgb(255, 130, 40)], depth: 0.28)),
        LibraryLook(id: "slow-wave", name: "Slow wave", symbol: "wave.3.right", group: .moving, evidence: .taste,
                    note: "A soft swell that travels from one lamp to the other.",
                    states: [white(3000, 45)],
                    motion: Motion(style: .wave, colors: [.kelvin(3000), .kelvin(2400)], spread: 0.5, depth: 0.55)),
    ]
}
