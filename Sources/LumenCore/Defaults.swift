import Foundation

public enum Defaults {
    /// The starter configuration described in docs/SPEC.md §4. Lamps are filled in after discovery.
    public static func starter(lamps: [LampConfig] = [], location: GeoLocation? = nil) -> Config {
        let scenes: [LumenScene] = [
            LumenScene(id: "wake", name: "Wake-up Boost", symbol: "sunrise.fill",
                       entries: [SceneEntry(.all, .white(6800, 100))]),
            LumenScene(id: "call", name: "On a Call", symbol: "video.fill",
                       entries: [SceneEntry(.all, .white(5000, 90))]),
            LumenScene(id: "work", name: "Focus – Work", symbol: "briefcase.fill",
                       entries: [SceneEntry(.all, .white(5000, 70))]),
            LumenScene(id: "relax", name: "Relax", symbol: "sofa.fill",
                       entries: [SceneEntry(.all, .white(2700, 40))]),
            LumenScene(id: "night", name: "Night", symbol: "moon.fill",
                       entries: [SceneEntry(.all, .white(2000, 8))]),
            LumenScene(id: "away", name: "Away", symbol: "figure.walk",
                       entries: [SceneEntry(.all, .white(2700, 10))]),
            LumenScene(id: "off", name: "Off", symbol: "power",
                       entries: [SceneEntry(.all, .off)]),
        ]

        let rules: [Rule] = [
            Rule(id: "call", name: "On a call", priority: 90,
                 when: .camera(active: true), sceneID: "call",
                 transition: Fade(seconds: 1.5), releaseTransition: Fade(seconds: 4),
                 lingerSeconds: 8),
            Rule(id: "focus-sleep", name: "Sleep Focus", enabled: false, priority: 70,
                 when: .focus(match: .named(names: ["Sleep"])), sceneID: "night",
                 transition: Fade(seconds: 3)),
            Rule(id: "focus-work", name: "Work Focus", enabled: false, priority: 65,
                 when: .focus(match: .named(names: ["Work"])), sceneID: "work",
                 transition: Fade(seconds: 3)),
            Rule(id: "wake", name: "Wake-up boost", priority: 60,
                 when: .all(of: [
                    .timeWindow(from: .at(5), to: .at(11), weekdays: nil),
                    .sinceFirstActivityToday(lessThanMinutes: 45),
                 ]),
                 sceneID: "wake",
                 transition: Fade(seconds: 90, easing: .easeIn), releaseTransition: Fade(seconds: 60),
                 oncePerDay: true),
            Rule(id: "asleep", name: "Mac asleep", priority: 85,
                 when: .systemAsleep(true), sceneID: "off", transition: .instant),
            Rule(id: "away", name: "Away from desk", priority: 68,
                 when: .any(of: [.screenLocked(true), .idle(atLeastSeconds: 600)]),
                 sceneID: "away",
                 transition: Fade(seconds: 3), releaseTransition: Fade(seconds: 2)),
        ]

        return Config(lamps: lamps, scenes: scenes, rules: rules, curve: .standard, location: location,
                      startup: StartupSettings())
    }
}
