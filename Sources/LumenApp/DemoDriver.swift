import LumenCore

/// Pretend lamps for demo mode (`LUMEN_DEMO=1`): they remember what they were told. No network, no Bluetooth.
actor DemoDriver: LampDriver {
    nonisolated let capabilities = DriverCapabilities(minimumCommandInterval: 0.12, supportsFades: true)
    private var states: [LampID: LampState] = [:]

    func apply(_ change: LampChange, to lamp: LampID) async throws {
        var s = states[lamp] ?? .off
        if let p = change.power { s.on = p }
        if let b = change.brightness { s.brightness = Double(b) }
        if let c = change.color { s.color = c }
        states[lamp] = s
    }

    func fetchState(of lamp: LampID) async throws -> LampState { states[lamp] ?? .off }
}
