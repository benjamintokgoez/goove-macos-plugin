import Foundation

/// Plain-JSON persistence for `Config` (human-editable) and the small runtime `DayState`.
public struct ConfigStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public var configURL: URL { directory.appendingPathComponent("config.json") }
    public var stateURL: URL { directory.appendingPathComponent("state.json") }
    public var looksURL: URL { directory.appendingPathComponent("looks.json") }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Loads config.json, or writes & returns the starter config if none exists.
    public func loadOrCreate(starter: @autoclosure () -> Config = Defaults.starter()) throws -> Config {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: configURL.path) {
            return try ConfigStore.decoder().decode(Config.self, from: Data(contentsOf: configURL))
        }
        let c = starter()
        try save(c)
        return c
    }

    public func save(_ config: Config) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try ConfigStore.encoder().encode(config).write(to: configURL, options: .atomic)
    }

    public func loadDayState() -> Engine.DayState? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? ConfigStore.decoder().decode(Engine.DayState.self, from: data)
    }

    public func loadLookMemory() -> LookMemory? {
        guard let data = try? Data(contentsOf: looksURL) else { return nil }
        return try? ConfigStore.decoder().decode(LookMemory.self, from: data)
    }

    public func save(lookMemory: LookMemory) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? ConfigStore.encoder().encode(lookMemory) { try? data.write(to: looksURL, options: .atomic) }
    }

    public func save(dayState: Engine.DayState) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? ConfigStore.encoder().encode(dayState) { try? data.write(to: stateURL, options: .atomic) }
    }
}
