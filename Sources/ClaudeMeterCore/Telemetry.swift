import Foundation

/// One rate-limit window reported by Claude Code (five_hour, seven_day, spend_limit, or any
/// future window such as a per-model weekly limit if Claude Code starts reporting it).
public struct RateWindow: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var usedPercentage: Double
    public var resetsAt: Date?
    public var usedUSD: Double?
    public var limitUSD: Double?
    public var period: String?

    public init(id: String, label: String, usedPercentage: Double, resetsAt: Date?,
                usedUSD: Double? = nil, limitUSD: Double? = nil, period: String? = nil) {
        self.id = id; self.label = label; self.usedPercentage = usedPercentage; self.resetsAt = resetsAt
        self.usedUSD = usedUSD; self.limitUSD = limitUSD; self.period = period
    }

    public static func label(for id: String) -> String {
        switch id {
        case "five_hour": return "5-hour session"
        case "seven_day": return "Weekly (all models)"
        case "spend_limit": return "Gateway spend limit"
        default:
            return id.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

/// Sanitised copy of the JSON Claude Code pipes to a status-line command.
/// Only whitelisted metadata is stored; the payload never contains conversation text.
public struct TelemetrySnapshot: Codable, Equatable, Sendable {
    public var capturedAt: Date
    public var sessionId: String
    public var transcriptPath: String?
    public var projectDir: String?
    public var cwd: String?
    public var modelId: String?
    public var modelDisplayName: String?
    public var claudeCodeVersion: String?
    public var sessionCostUSD: Double?
    public var contextWindowSize: Int?
    public var contextUsedPercentage: Double?
    public var currentInputTokens: Int?
    public var currentOutputTokens: Int?
    public var currentCacheCreationTokens: Int?
    public var currentCacheReadTokens: Int?
    public var effort: String?
    public var windows: [RateWindow]
    /// True when the payload had a `rate_limits` object at all.
    public var hasRateLimits: Bool

    public func window(_ id: String) -> RateWindow? { windows.first { $0.id == id } }

    public init(capturedAt: Date, sessionId: String, transcriptPath: String? = nil, projectDir: String? = nil, cwd: String? = nil,
                modelId: String? = nil, modelDisplayName: String? = nil, claudeCodeVersion: String? = nil, sessionCostUSD: Double? = nil,
                contextWindowSize: Int? = nil, contextUsedPercentage: Double? = nil, currentInputTokens: Int? = nil,
                currentOutputTokens: Int? = nil, currentCacheCreationTokens: Int? = nil, currentCacheReadTokens: Int? = nil,
                effort: String? = nil, windows: [RateWindow], hasRateLimits: Bool) {
        self.capturedAt = capturedAt; self.sessionId = sessionId; self.transcriptPath = transcriptPath; self.projectDir = projectDir
        self.cwd = cwd; self.modelId = modelId; self.modelDisplayName = modelDisplayName; self.claudeCodeVersion = claudeCodeVersion
        self.sessionCostUSD = sessionCostUSD; self.contextWindowSize = contextWindowSize; self.contextUsedPercentage = contextUsedPercentage
        self.currentInputTokens = currentInputTokens; self.currentOutputTokens = currentOutputTokens
        self.currentCacheCreationTokens = currentCacheCreationTokens; self.currentCacheReadTokens = currentCacheReadTokens
        self.effort = effort; self.windows = windows; self.hasRateLimits = hasRateLimits
    }
}

public enum TelemetrySanitizer {
    public static func snapshot(fromStatusLineJSON data: Data, now: Date = Date()) -> TelemetrySnapshot? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let model = obj["model"] as? [String: Any]
        let workspace = obj["workspace"] as? [String: Any]
        let cost = obj["cost"] as? [String: Any]
        let ctx = obj["context_window"] as? [String: Any]
        let current = ctx?["current_usage"] as? [String: Any]
        let effort = obj["effort"] as? [String: Any]

        var windows: [RateWindow] = []
        let rate = obj["rate_limits"] as? [String: Any]
        if let rate {
            for (key, value) in rate.sorted(by: { $0.key < $1.key }) {
                if let w = value as? [String: Any], let pct = double(w["used_percentage"]) {
                    windows.append(RateWindow(
                        id: key, label: RateWindow.label(for: key), usedPercentage: pct,
                        resetsAt: double(w["resets_at"]).map { Date(timeIntervalSince1970: $0) },
                        usedUSD: double(w["used_usd"]), limitUSD: double(w["limit_usd"]),
                        period: w["period"] as? String))
                } else if let list = value as? [[String: Any]] {
                    // Forward-compatible: arrays of model-scoped windows, e.g. [{display_name, used_percentage, resets_at}]
                    for (i, w) in list.enumerated() {
                        guard let pct = double(w["used_percentage"]) else { continue }
                        let name = (w["display_name"] as? String) ?? (w["id"] as? String) ?? "\(key) \(i + 1)"
                        windows.append(RateWindow(
                            id: "\(key):\(name)", label: "Weekly · \(name)", usedPercentage: pct,
                            resetsAt: double(w["resets_at"]).map { Date(timeIntervalSince1970: $0) }))
                    }
                }
            }
        }

        let sessionId = (obj["session_id"] as? String) ?? "unknown"
        return TelemetrySnapshot(
            capturedAt: now, sessionId: sessionId,
            transcriptPath: obj["transcript_path"] as? String,
            projectDir: (workspace?["project_dir"] as? String) ?? (workspace?["current_dir"] as? String),
            cwd: (obj["cwd"] as? String) ?? (workspace?["current_dir"] as? String),
            modelId: model?["id"] as? String,
            modelDisplayName: model?["display_name"] as? String,
            claudeCodeVersion: obj["version"] as? String,
            sessionCostUSD: double(cost?["total_cost_usd"]),
            contextWindowSize: double(ctx?["context_window_size"]).map { Int($0) },
            contextUsedPercentage: double(ctx?["used_percentage"]),
            currentInputTokens: double(current?["input_tokens"]).map { Int($0) },
            currentOutputTokens: double(current?["output_tokens"]).map { Int($0) },
            currentCacheCreationTokens: double(current?["cache_creation_input_tokens"]).map { Int($0) },
            currentCacheReadTokens: double(current?["cache_read_input_tokens"]).map { Int($0) },
            effort: effort?["level"] as? String,
            windows: windows,
            hasRateLimits: rate != nil)
    }

    static func double(_ any: Any?) -> Double? {
        switch any {
        case let n as NSNumber: return n.doubleValue
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let s as String: return Double(s)
        default: return nil
        }
    }
}

/// Stores one snapshot file per Claude Code session, written atomically by the status-line helper.
public struct TelemetryStore {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; e.outputFormatting = [.sortedKeys]; return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
    }()

    public static func safeFileName(_ sessionId: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(sessionId.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return cleaned.isEmpty ? "unknown" : String(cleaned.prefix(120))
    }

    public func write(_ snap: TelemetrySnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(Self.safeFileName(snap.sessionId) + ".json")
        try Self.encoder.encode(snap).write(to: url, options: .atomic)
    }

    public func loadAll(maxAge: TimeInterval? = nil, now: Date = Date()) -> [TelemetrySnapshot] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let snap = try? Self.decoder.decode(TelemetrySnapshot.self, from: data) else { return nil }
            if let maxAge, now.timeIntervalSince(snap.capturedAt) > maxAge { return nil }
            return snap
        }.sorted { $0.capturedAt > $1.capturedAt }
    }

    /// Deletes snapshot files older than `age`. Never touches anything outside `directory`.
    public func prune(olderThan age: TimeInterval, now: Date = Date()) {
        for snap in loadAll() where now.timeIntervalSince(snap.capturedAt) > age {
            let url = directory.appendingPathComponent(Self.safeFileName(snap.sessionId) + ".json")
            try? FileManager.default.removeItem(at: url)
        }
    }
}
