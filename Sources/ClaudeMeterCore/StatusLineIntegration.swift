import Foundation

/// What Claude Meter remembers about its status-line change so it can be undone exactly.
public struct IntegrationState: Codable, Equatable, Sendable {
    public var installedAt: Date
    public var settingsPath: String
    public var ourCommand: String
    /// The user's previous `statusLine` object as JSON text, or nil if there was none.
    public var originalStatusLineJSON: String?
    public var backupPath: String?

    /// The user's previous status-line command, which the helper keeps running (chained).
    public var originalCommand: String? {
        guard let json = originalStatusLineJSON, let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return obj["command"] as? String
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e
    }()
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    public static func load(from url: URL) -> IntegrationState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(IntegrationState.self, from: data)
    }
    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(self).write(to: url, options: .atomic)
    }
}

public enum IntegrationStatus: Equatable, Sendable {
    case notInstalled(existingCommand: String?)
    case installed(chainedCommand: String?)
    /// Our state file exists but settings.json no longer points at our helper (user changed it).
    case modifiedByUser(currentCommand: String?)
    case settingsUnreadable(String)
}

public enum IntegrationError: Error, CustomStringConvertible {
    case settingsNotJSONObject(String)
    case helperMissing(String)
    public var description: String {
        switch self {
        case .settingsNotJSONObject(let p): return "\(p) is not a JSON object; refusing to modify it."
        case .helperMissing(let p): return "Status-line helper not found at \(p)."
        }
    }
}

/// Installs/uninstalls Claude Meter's status-line helper in Claude Code's user settings,
/// preserving (and chaining) any existing status line, with a backup and exact undo.
public struct StatusLineIntegration {
    public static let marker = "claude-meter-statusline"
    public let paths: MeterPaths
    let configDir: URL?

    /// `configDir` nil = the primary profile (legacy single-profile behaviour).
    public init(paths: MeterPaths, configDir: URL? = nil) { self.paths = paths; self.configDir = configDir }

    public var settingsURL: URL { configDir.map { $0.appendingPathComponent("settings.json") } ?? paths.claudeSettingsURL }

    var isPrimary: Bool {
        guard let c = configDir else { return true }
        return c.standardizedFileURL.path == paths.claudeSettingsURL.deletingLastPathComponent().standardizedFileURL.path
    }

    /// Per-profile state file; the primary profile keeps the original name.
    public var stateURL: URL {
        if isPrimary { return paths.integrationStateURL }
        let name = configDir!.lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return paths.appSupport.appendingPathComponent("statusline-integration-\(name).json")
    }

    static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    public var ourCommand: String {
        let base = Self.q(paths.helperInstallURL.path)
        return isPrimary ? base : base + " --state " + Self.q(stateURL.path)
    }

    func readSettings() throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return nil }
        let data = try Data(contentsOf: settingsURL)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw IntegrationError.settingsNotJSONObject(settingsURL.path)
        }
        return obj
    }

    func writeSettings(_ obj: [String: Any]) throws {
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var opts: JSONSerialization.WritingOptions = [.prettyPrinted]
        if #available(macOS 10.15, *) { opts.insert(.withoutEscapingSlashes) }
        let data = try JSONSerialization.data(withJSONObject: obj, options: opts)
        try data.write(to: settingsURL, options: .atomic)
    }

    static func isOurs(_ command: String?) -> Bool { command?.contains(marker) == true }

    public func status() -> IntegrationStatus {
        let settings: [String: Any]?
        do { settings = try readSettings() } catch { return .settingsUnreadable("\(error)") }
        let current = (settings?["statusLine"] as? [String: Any])?["command"] as? String
        let state = IntegrationState.load(from: stateURL)
        if Self.isOurs(current) { return .installed(chainedCommand: state?.originalCommand) }
        if state != nil { return .modifiedByUser(currentCommand: current) }
        return .notInstalled(existingCommand: current)
    }

    /// Copies the helper to a stable location and points `statusLine` at it.
    /// Existing settings are backed up first and every other key is left untouched.
    public func install(helperSource: URL, now: Date = Date()) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: helperSource.path) else { throw IntegrationError.helperMissing(helperSource.path) }

        var settings = try readSettings() ?? [:]
        let existing = settings["statusLine"] as? [String: Any]

        // Install or refresh the helper binary.
        try fm.createDirectory(at: paths.helperInstallURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if helperSource.standardizedFileURL.path != paths.helperInstallURL.standardizedFileURL.path {
            let tmp = paths.helperInstallURL.appendingPathExtension("tmp")
            try? fm.removeItem(at: tmp)
            try fm.copyItem(at: helperSource, to: tmp)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.path)
            // POSIX rename is atomic: a running status line never sees a half-copied helper.
            guard rename(tmp.path, paths.helperInstallURL.path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: paths.helperInstallURL.path])
            }
        }

        if Self.isOurs(existing?["command"] as? String) { return }  // already wired up

        var backupPath: String?
        if fm.fileExists(atPath: settingsURL.path) {
            try fm.createDirectory(at: paths.backupsDir, withIntermediateDirectories: true)
            let stamp = Int(now.timeIntervalSince1970)
            let backup = paths.backupsDir.appendingPathComponent("settings.json.\(stamp).bak")
            try? fm.removeItem(at: backup)
            try fm.copyItem(at: settingsURL, to: backup)
            backupPath = backup.path
        }

        var originalJSON: String?
        if let existing {
            let data = try JSONSerialization.data(withJSONObject: existing, options: [.sortedKeys])
            originalJSON = String(data: data, encoding: .utf8)
        }
        let state = IntegrationState(installedAt: now, settingsPath: settingsURL.path, ourCommand: ourCommand,
                                     originalStatusLineJSON: originalJSON, backupPath: backupPath)
        try state.save(to: stateURL)

        var ours: [String: Any] = ["type": "command", "command": ourCommand]
        if let padding = existing?["padding"] { ours["padding"] = padding }
        if let refresh = existing?["refreshInterval"] { ours["refreshInterval"] = refresh }
        settings["statusLine"] = ours
        try writeSettings(settings)
    }

    public enum UninstallOutcome: Equatable { case restored, removedOurs, leftUserChangeAlone, nothingToDo }

    /// Restores the user's previous status line. Never deletes user configuration we did not create.
    @discardableResult
    public func uninstall() throws -> UninstallOutcome {
        let state = IntegrationState.load(from: stateURL)
        var settings = try readSettings() ?? [:]
        let current = (settings["statusLine"] as? [String: Any])?["command"] as? String
        var outcome: UninstallOutcome = .nothingToDo

        if Self.isOurs(current) {
            if let json = state?.originalStatusLineJSON, let data = json.data(using: .utf8),
               let original = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                settings["statusLine"] = original
                outcome = .restored
            } else {
                settings.removeValue(forKey: "statusLine")
                outcome = .removedOurs
            }
            try writeSettings(settings)
        } else if state != nil {
            outcome = .leftUserChangeAlone
        }
        try? FileManager.default.removeItem(at: stateURL)
        return outcome
    }
}

/// Minimal line printed by the helper when the user had no status line of their own.
public enum DefaultStatusLine {
    public static func render(_ s: TelemetrySnapshot?) -> String {
        guard let s else { return "Claude Meter" }
        var parts: [String] = []
        if let m = s.modelDisplayName ?? s.modelId.map(ModelNormalizer.shortName) { parts.append(m) }
        if let c = s.contextUsedPercentage { parts.append("ctx \(Int(c.rounded()))%") }
        if let w = s.window("five_hour") { parts.append("5h \(Int(w.usedPercentage.rounded()))%") }
        if let w = s.window("seven_day") { parts.append("7d \(Int(w.usedPercentage.rounded()))%") }
        return parts.isEmpty ? "Claude Meter" : parts.joined(separator: " · ")
    }
}
