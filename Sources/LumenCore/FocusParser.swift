import Foundation

/// Parses the Do-Not-Disturb/Focus database files macOS keeps in `~/Library/DoNotDisturb/DB/`.
///
/// These files are undocumented and not API; the parser is deliberately tolerant (recursive key search)
/// so small format changes between macOS releases don't break it. Layout as seen in macOS 12–15 community
/// reports (NOT verified on macOS 26):
///
///   Assertions.json      → data[].storeAssertionRecords[].assertionDetails.assertionDetailsModeIdentifier
///   ModeConfigurations.json → data[].modeConfigurations["<id>"].mode.{modeIdentifier,name}
public enum FocusParser {
    /// Names for built-in modes, used when ModeConfigurations.json is unreadable.
    public static let builtInNames: [String: String] = [
        "com.apple.donotdisturb.mode.default": "Do Not Disturb",
        "com.apple.sleep.sleep-mode": "Sleep",
        "com.apple.focus.sleep-mode": "Sleep",
        "com.apple.focus.work": "Work",
        "com.apple.focus.personal-time": "Personal",
        "com.apple.focus.gaming": "Gaming",
        "com.apple.focus.reading": "Reading",
        "com.apple.focus.mindfulness": "Mindfulness",
        "com.apple.donotdisturb.mode.driving": "Driving",
        "com.apple.focus.driving": "Driving",
        "com.apple.focus.fitness": "Fitness",
    ]

    /// identifier → display name from ModeConfigurations.json.
    public static func modeNames(configurations data: Data) -> [String: String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        var out: [String: String] = [:]
        walk(root) { dict in
            if let id = dict["modeIdentifier"] as? String, let name = dict["name"] as? String {
                out[id] = name
            }
        }
        return out
    }

    /// Identifier of the active Focus from Assertions.json; nil when none is active.
    public static func activeModeIdentifier(assertions data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var found: String?
        walk(root) { dict in
            if found == nil, let id = dict["assertionDetailsModeIdentifier"] as? String, !id.isEmpty {
                found = id
            }
        }
        return found
    }

    public static func state(assertions: Data?, configurations: Data?) -> FocusStatus {
        guard let assertions, let id = activeModeIdentifier(assertions: assertions) else { return .off }
        let names = configurations.map { modeNames(configurations: $0) } ?? [:]
        let name = names[id] ?? builtInNames[id] ?? prettify(id)
        return FocusStatus(isActive: true, name: name, identifier: id)
    }

    static func prettify(_ id: String) -> String {
        let last = id.split(separator: ".").last.map(String.init) ?? id
        return last.replacingOccurrences(of: "-", with: " ").capitalized
    }

    private static func walk(_ node: Any, _ visit: ([String: Any]) -> Void) {
        if let d = node as? [String: Any] {
            visit(d)
            for v in d.values { walk(v, visit) }
        } else if let a = node as? [Any] {
            for v in a { walk(v, visit) }
        }
    }
}
