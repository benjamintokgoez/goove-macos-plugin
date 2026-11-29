import Foundation
import Intents
import LumenCore
import Security

/// Reads the active Focus mode.
///
/// macOS has no public API that names the active Focus. Strategy, best first:
///  1. **Database**: `~/Library/DoNotDisturb/DB/Assertions.json` (+ `ModeConfigurations.json`) — gives the mode's
///     *name*. Needs Full Disk Access; undocumented format, parsed tolerantly by `FocusParser` (unit-tested).
///  2. **INFocusStatusCenter**: official, but only "a Focus is on" (no name) → rules that say "any Focus" still work.
///  3. Planned: a Focus Filter App Intent (see docs/SIGNALS.md) — official *and* named, needs an Xcode-built bundle.
final class FocusMonitor: @unchecked Sendable {
    enum Source: String, Sendable { case database, intents, unavailable }

    struct Info: Sendable, Equatable {
        var state: FocusStatus = .off
        var source: Source = .unavailable
        /// true when the database exists but macOS refused to let us read it (grant Full Disk Access).
        var accessDenied = false
        var knownModes: [String] = []
        var detail: String = ""
    }

    private let dbDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/DoNotDisturb/DB", isDirectory: true)
    private var timer: Timer?
    private var lastMTime: Date?
    private var info = Info()
    private var intentsRequested = false
    private let onChange: @Sendable (Info) -> Void

    init(onChange: @escaping @Sendable (Info) -> Void) { self.onChange = onChange }

    func start() {
        refresh(force: true)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh(force: false) }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func refresh(force: Bool) {
        let assertionsURL = dbDirectory.appendingPathComponent("Assertions.json")
        let configURL = dbDirectory.appendingPathComponent("ModeConfigurations.json")
        var next = Info()

        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: assertionsURL.path)
            let mtime = attrs[.modificationDate] as? Date
            if !force, mtime == lastMTime, info.source == .database { return }
            lastMTime = mtime
            let data = try Data(contentsOf: assertionsURL)
            let cfg = try? Data(contentsOf: configURL)
            next.state = FocusParser.state(assertions: data, configurations: cfg)
            next.source = .database
            next.knownModes = cfg.map { Array(FocusParser.modeNames(configurations: $0).values).sorted() } ?? []
            next.detail = next.state.isActive ? "\(next.state.name ?? "?") (\(next.state.identifier ?? "?"))" : "no Focus active"
        } catch let e as NSError {
            let denied = e.domain == NSCocoaErrorDomain && (e.code == NSFileReadNoPermissionError) ||
                         e.domain == NSPOSIXErrorDomain && (e.code == Int(EPERM) || e.code == Int(EACCES))
            next.accessDenied = denied
            next.detail = denied ? "macOS blocked reading the Focus database — grant Full Disk Access" : "Focus database not found (\(e.code))"
            applyIntentsFallback(into: &next)
        }

        guard next != info else { return }
        info = next
        onChange(next)
    }

    private static let intentsUnusableNote = "; the on/off fallback doesn’t work in this build, so Focus rules stay inactive"

    /// `INFocusStatusCenter` needs the Communication Notifications entitlement, which an ad-hoc signature doesn't
    /// carry. Without it every query logs a system error, and the returned value doesn't reveal that, so check first.
    private static let hasCommunicationEntitlement: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let key = "com.apple.developer.usernotifications.communication" as CFString
        return SecTaskCopyValueForEntitlement(task, key, nil) as? Bool ?? false
    }()

    /// Boolean-only fallback via the Intents framework (macOS 12+).
    private func applyIntentsFallback(into next: inout Info) {
        guard Self.hasCommunicationEntitlement else {
            next.detail += Self.intentsUnusableNote
            return
        }
        let center = INFocusStatusCenter.default
        if !intentsRequested {
            intentsRequested = true
            center.requestAuthorization { _ in }
        }
        guard center.authorizationStatus == .authorized else { return }
        next.source = .intents
        let raw: Any? = center.focusStatus.isFocused          // Bool? or NSNumber? depending on how the SDK imports it
        let focused = (raw as? Bool) ?? ((raw as? NSNumber)?.boolValue ?? false)
        next.state = FocusStatus(isActive: focused, name: focused ? "Focus" : nil, identifier: nil)
        next.detail += "; using Intents fallback (no mode names)"
    }
}
