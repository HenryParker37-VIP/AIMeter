import Foundation

/// Locations Claude Meter reads from and writes to.
public struct MeterPaths: Sendable {
    public var home: URL
    /// Claude Meter's own data (database, telemetry, backups). Never inside ~/.claude.
    public var appSupport: URL
    public var claudeConfigDirs: [URL]

    public var databaseURL: URL { appSupport.appendingPathComponent("usage.sqlite") }
    public var telemetryDir: URL { appSupport.appendingPathComponent("telemetry/sessions", isDirectory: true) }
    public var backupsDir: URL { appSupport.appendingPathComponent("backups", isDirectory: true) }
    /// Local-only diagnostics (e.g. the last unreadable claude.ai usage page text). Never uploaded.
    public var diagnosticsDir: URL { appSupport.appendingPathComponent("diagnostics", isDirectory: true) }
    public var integrationStateURL: URL { appSupport.appendingPathComponent("statusline-integration.json") }
    public var helperInstallURL: URL { appSupport.appendingPathComponent("bin/claude-meter-statusline") }

    /// `projects/` folders that exist on disk.
    public var transcriptRoots: [URL] {
        var seen = Set<String>()
        return claudeConfigDirs.map { $0.appendingPathComponent("projects", isDirectory: true) }.filter {
            var isDir: ObjCBool = false
            let path = $0.standardizedFileURL.path
            guard !seen.contains(path), FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return false }
            seen.insert(path)
            return true
        }
    }

    /// Config dirs that exist on disk (each is a separate Claude Code profile).
    public var existingConfigDirs: [URL] {
        var seen = Set<String>()
        return claudeConfigDirs.filter {
            var isDir: ObjCBool = false
            let p = $0.standardizedFileURL.path
            guard !seen.contains(p), FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { return false }
            seen.insert(p); return true
        }
    }

    /// settings.json Claude Code reads for the user scope.
    public var claudeSettingsURL: URL {
        (claudeConfigDirs.first ?? home.appendingPathComponent(".claude")).appendingPathComponent("settings.json")
    }

    public init(home: URL, appSupport: URL, claudeConfigDirs: [URL]) {
        self.home = home; self.appSupport = appSupport; self.claudeConfigDirs = claudeConfigDirs
    }

    /// Default discovery. `CLAUDE_METER_HOME` overrides app data (used by tests),
    /// `CLAUDE_CONFIG_DIR` (comma-separated) is honoured like Claude Code does, and
    /// `extraConfigDirs` comes from the app's settings because GUI apps do not inherit shell env.
    public static func current(environment env: [String: String] = ProcessInfo.processInfo.environment,
                               extraConfigDirs: [String] = []) -> MeterPaths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let appSupport: URL
        if let override = env["CLAUDE_METER_HOME"], !override.isEmpty {
            appSupport = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            #if os(macOS)
            appSupport = home.appendingPathComponent("Library/Application Support/ClaudeMeter", isDirectory: true)
            #else
            appSupport = home.appendingPathComponent(".local/share/ClaudeMeter", isDirectory: true)
            #endif
        }
        var dirs: [URL] = []
        for raw in extraConfigDirs where !raw.isEmpty {
            dirs.append(URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true))
        }
        if let cfg = env["CLAUDE_CONFIG_DIR"], !cfg.isEmpty {
            for part in cfg.split(separator: ",") {
                let p = part.trimmingCharacters(in: .whitespaces)
                if !p.isEmpty { dirs.append(URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true)) }
            }
        }
        dirs.append(home.appendingPathComponent(".claude", isDirectory: true))
        // Extra profiles such as ~/.claude-pro (used with CLAUDE_CONFIG_DIR) are discovered automatically.
        if let names = try? FileManager.default.contentsOfDirectory(atPath: home.path) {
            for n in names.sorted() where n.hasPrefix(".claude-") || n.hasPrefix(".claude_") {
                var isDir: ObjCBool = false
                let u = home.appendingPathComponent(n, isDirectory: true)
                if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue { dirs.append(u) }
            }
        }
        dirs.append(home.appendingPathComponent(".config/claude", isDirectory: true))
        return MeterPaths(home: home, appSupport: appSupport, claudeConfigDirs: dirs)
    }

    /// All `*.jsonl` transcripts under the roots (main sessions and subagent sidechains).
    public func discoverTranscripts() -> [String] {
        var out: [String] = []
        for root in transcriptRoots {
            guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in en where url.pathExtension == "jsonl" {
                out.append(url.path)
            }
        }
        return out.sorted()
    }
}
