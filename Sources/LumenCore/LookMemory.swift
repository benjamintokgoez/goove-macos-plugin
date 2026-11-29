import Foundation

/// How long Lumen remembers a look you chose yourself.
public enum KeepMode: String, Codable, CaseIterable, Sendable {
    /// A manual look lasts until an automation takes over, then it is gone.
    case off
    /// It comes back after calls, breaks and restarts, until the next day starts (`dayStartHour`).
    case today
    /// It comes back until you change it or choose "Back to automatic".
    case always
}

public struct RememberedLook: Codable, Equatable, Sendable {
    public var name: String
    public var scene: LumenScene
    public var savedAt: Date
    /// The Lumen day it was chosen on (for `KeepMode.today`).
    public var dayKey: String
    /// Where a moving look's clock started, so a sunrise resumes where it should be instead of starting over.
    public var motionEpoch: Date?

    public init(name: String, scene: LumenScene, savedAt: Date, dayKey: String, motionEpoch: Date? = nil) {
        self.name = name; self.scene = scene; self.savedAt = savedAt
        self.dayKey = dayKey; self.motionEpoch = motionEpoch
    }
}

/// Persisted in looks.json.
public struct LookMemory: Codable, Equatable, Sendable {
    /// Stands in for the daylight curve while the keep mode allows it. Automations still take over.
    public var kept: RememberedLook?
    /// The most recent look chosen by hand, kept or not, so it can be brought back.
    public var last: RememberedLook?

    public init(kept: RememberedLook? = nil, last: RememberedLook? = nil) {
        self.kept = kept; self.last = last
    }
}

public extension Condition {
    /// true for automations tied to something you are in the middle of: a call, the microphone, a Focus, an app.
    /// A look you choose while one of them applies is meant for that moment, so it doesn't replace the remembered one.
    ///
    /// Clock automations don't count, and neither do lock / idle / sleep: if you are choosing a look you are
    /// evidently at your desk, even if "away" hasn't noticed yet.
    var isForTheMoment: Bool {
        switch self {
        case .camera(let active), .microphone(let active): return active
        case .focus(let match): return match != .none
        case .frontmostApp: return true
        case .all(let cs), .any(let cs): return cs.contains { $0.isForTheMoment }
        case .always, .timeWindow, .sinceFirstActivityToday, .userPresent, .screenLocked, .systemAsleep, .idle, .not:
            return false
        }
    }
}
