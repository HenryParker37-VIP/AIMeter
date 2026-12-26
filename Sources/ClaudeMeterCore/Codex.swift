import Foundation

// MARK: - Codex (OpenAI) provider
//
// Reads the same official local sources Codex Meter uses, read-only:
//   ~/.codex/sessions/**/*.jsonl and ~/.codex/archived_sessions/**/*.jsonl
//     • turn_context        → current model for the following responses
//     • session_meta        → session id + cwd
//     • token_usage_record  → one billable response (usage, response_id)
//     • event_msg/token_count → provider-reported rate_limits (primary = 5h, secondary = weekly)
// auth.json and any credential file are never opened.

public struct CodexPaths: Sendable {
    public var codexHome: URL
    public var roots: [URL] {
        ["sessions", "archived_sessions"].map { codexHome.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    public init(codexHome: URL) { self.codexHome = codexHome }

    public static func current(environment env: [String: String] = ProcessInfo.processInfo.environment) -> CodexPaths {
        if let h = env["CODEX_HOME"], !h.isEmpty {
            return CodexPaths(codexHome: URL(fileURLWithPath: (h as NSString).expandingTildeInPath, isDirectory: true))
        }
        return CodexPaths(codexHome: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true))
    }

    public func discoverTranscripts() -> [String] {
        var out: [String] = []
        for root in roots {
            guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in en where url.pathExtension == "jsonl" { out.append(url.path) }
        }
        return out.sorted()
    }
}

/// Quota as Codex reports it. `usedPercent` is USED (Codex Meter displays 100 − used as "remaining").
public struct CodexQuotaWindow: Codable, Equatable, Sendable {
    public var usedPercent: Double
    public var windowMinutes: Int?
    public var resetsAt: Date?
}

public struct CodexQuotaSnapshot: Codable, Equatable, Sendable {
    public var capturedAt: Date
    public var limitId: String?
    public var planType: String?
    public var primary: CodexQuotaWindow?
    public var secondary: CodexQuotaWindow?
    public var sourceFile: String?

    /// Converts to the shared snapshot shape so the same quota evaluator (stale/reset logic) applies.
    public func asTelemetry() -> TelemetrySnapshot {
        var windows: [RateWindow] = []
        func label(_ w: CodexQuotaWindow, fallback: String) -> (String, String) {
            switch w.windowMinutes {
            case 300: return ("five_hour", "5-hour")
            case 10080: return ("seven_day", "Weekly")
            case let m?: return ("window_\(m)m", m % 1440 == 0 ? "\(m / 1440)-day" : "\(m)-minute")
            default: return (fallback, fallback == "five_hour" ? "5-hour" : "Weekly")
            }
        }
        if let p = primary { let (id, l) = label(p, fallback: "five_hour"); windows.append(RateWindow(id: id, label: l, usedPercentage: p.usedPercent, resetsAt: p.resetsAt)) }
        if let s = secondary { let (id, l) = label(s, fallback: "seven_day"); windows.append(RateWindow(id: id, label: l, usedPercentage: s.usedPercent, resetsAt: s.resetsAt)) }
        return TelemetrySnapshot(capturedAt: capturedAt, sessionId: "codex", windows: windows, hasRateLimits: !windows.isEmpty)
    }
}

/// Per-file parsing state, persisted so incremental reads resume with the right model/session.
public struct CodexFileState: Codable, Equatable, Sendable {
    public var model: String?
    public var sessionId: String?
    public var cwd: String?
    public var hasUsageRecords = false
    public init() {}
}

public enum CodexLineOutcome: Equatable, Sendable {
    case event(UsageEvent)
    case quota(CodexQuotaSnapshot)
    case context
    case skipped
    case malformed
}

public enum CodexLineParser {
    static let markers = ["\"token_usage_record\"", "\"token_count\"", "\"turn_context\"", "\"session_meta\""].map { Data($0.utf8) }

    public static func parse(line: Data, state: inout CodexFileState, sourceFile: String) -> CodexLineOutcome {
        guard markers.contains(where: { line.range(of: $0) != nil }) else { return .skipped }
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return .malformed }
        let type = obj["type"] as? String
        let payload = obj["payload"] as? [String: Any] ?? [:]
        let ts = (obj["timestamp"] as? String).flatMap(TranscriptLineParser.parseDate)

        switch type {
        case "session_meta":
            state.sessionId = (payload["session_id"] as? String) ?? (payload["id"] as? String) ?? state.sessionId
            state.cwd = (payload["cwd"] as? String) ?? state.cwd
            return .context
        case "turn_context":
            if let m = payload["model"] as? String, !m.isEmpty { state.model = m }
            state.cwd = (payload["cwd"] as? String) ?? state.cwd
            return .context
        case "token_usage_record":
            guard let usage = payload["usage"] as? [String: Any], let ts else { return .skipped }
            state.hasUsageRecords = true
            let key = (payload["response_id"] as? String).map { "codex:\($0)" }
                ?? "codex:\(sourceFile):\(obj["ordinal"].map { "\($0)" } ?? TranscriptLineParser.stableHash(line))"
            return .event(event(usage: usage, key: key, ts: ts, state: state,
                                session: (payload["session_id"] as? String) ?? (payload["thread_id"] as? String), file: sourceFile))
        case "event_msg":
            guard (payload["type"] as? String) == "token_count" else { return .skipped }
            if let rl = payload["rate_limits"] as? [String: Any], let ts {
                return .quota(quota(rl, ts: ts, file: sourceFile))
            }
            return .skipped
        default:
            return .skipped
        }
    }

    /// Usage carried by a token_count line, used only for older logs that never wrote token_usage_record.
    public static func legacyUsage(line: Data, state: CodexFileState, sourceFile: String) -> UsageEvent? {
        guard !state.hasUsageRecords,
              let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let payload = obj["payload"] as? [String: Any], (payload["type"] as? String) == "token_count",
              let info = payload["info"] as? [String: Any], let last = info["last_token_usage"] as? [String: Any],
              let ts = (obj["timestamp"] as? String).flatMap(TranscriptLineParser.parseDate) else { return nil }
        return event(usage: last, key: "codex-tc:\(sourceFile):\(obj["timestamp"] as? String ?? "")", ts: ts,
                     state: state, session: nil, file: sourceFile)
    }

    static func event(usage: [String: Any], key: String, ts: Date, state: CodexFileState, session: String?, file: String) -> UsageEvent {
        let input = TranscriptLineParser.int(usage["input_tokens"]) ?? 0
        let cached = TranscriptLineParser.int(usage["cached_input_tokens"]) ?? 0
        let write = TranscriptLineParser.int(usage["cache_write_input_tokens"]) ?? 0
        let output = TranscriptLineParser.int(usage["output_tokens"]) ?? 0  // includes reasoning
        // OpenAI input_tokens already include cached (and cache-write) tokens: count each token once.
        let fresh = max(0, input - cached - write)
        let fileName = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        return UsageEvent(dedupeKey: key, sessionId: session ?? state.sessionId ?? fileName,
                          projectPath: state.cwd ?? "", model: state.model ?? "unknown", timestamp: ts,
                          inputTokens: fresh, outputTokens: output, cacheReadTokens: cached,
                          cacheWrite5mTokens: write, sourceFile: file)
    }

    static func quota(_ rl: [String: Any], ts: Date, file: String) -> CodexQuotaSnapshot {
        func w(_ any: Any?) -> CodexQuotaWindow? {
            guard let d = any as? [String: Any], let used = TelemetrySanitizer.double(d["used_percent"]) else { return nil }
            return CodexQuotaWindow(usedPercent: used, windowMinutes: TranscriptLineParser.int(d["window_minutes"]),
                                    resetsAt: TelemetrySanitizer.double(d["resets_at"]).map { Date(timeIntervalSince1970: $0) })
        }
        return CodexQuotaSnapshot(capturedAt: ts, limitId: rl["limit_id"] as? String, planType: rl["plan_type"] as? String,
                                  primary: w(rl["primary"]), secondary: w(rl["secondary"]), sourceFile: file)
    }
}

/// Incremental importer for Codex logs. Its own database file — never shared with the Claude store.
public final class CodexImportEngine {
    public let paths: CodexPaths
    public let store: UsageStore
    public let catalog: PricingCatalog

    public init(paths: CodexPaths, databasePath: String, catalog: PricingCatalog = .openAI) throws {
        self.paths = paths
        self.catalog = catalog
        self.store = try UsageStore(path: databasePath)
        if store.meta("pricing_version") != catalog.version { _ = try store.recomputeCosts(catalog: catalog) }
    }

    public var latestQuota: CodexQuotaSnapshot? {
        guard let s = store.meta("codex_quota"), let d = s.data(using: .utf8) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(CodexQuotaSnapshot.self, from: d)
    }

    func saveQuotaIfNewer(_ q: CodexQuotaSnapshot) {
        // Only ordinary Codex windows count as account quota (other limit ids are model/feature specific).
        if let id = q.limitId, id != "codex" { return }
        if let cur = latestQuota, cur.capturedAt >= q.capturedAt { return }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        if let d = try? enc.encode(q), let s = String(data: d, encoding: .utf8) { try? store.setMeta("codex_quota", s) }
    }

    func fileState(_ path: String) -> CodexFileState {
        guard let s = store.meta("codexstate:" + path), let d = s.data(using: .utf8),
              let st = try? JSONDecoder().decode(CodexFileState.self, from: d) else { return CodexFileState() }
        return st
    }

    func saveFileState(_ st: CodexFileState, _ path: String) {
        if let d = try? JSONEncoder().encode(st), let s = String(data: d, encoding: .utf8) { try? store.setMeta("codexstate:" + path, s) }
    }

    @discardableResult
    public func importNew(changedPaths: [String]? = nil) -> ImportReport {
        let started = Date()
        var report = ImportReport()
        let candidates = changedPaths.map { Array(Set($0.filter { $0.hasSuffix(".jsonl") })).sorted() } ?? paths.discoverTranscripts()
        report.filesConsidered = candidates.count
        let cursors = store.allCursors()
        for path in candidates {
            let cursor = cursors[path]
            guard IncrementalJSONLReader.needsRead(path: path, cursor: cursor) else { continue }
            var state = fileState(path)
            var malformed = 0, upserts = 0
            var newestQuota: CodexQuotaSnapshot?
            do {
                try store.db.transaction {
                    let result = try IncrementalJSONLReader.read(path: path, cursor: cursor) { line in
                        switch CodexLineParser.parse(line: line, state: &state, sourceFile: path) {
                        case .event(let e):
                            if (try? store.upsert(e, cost: CostCalculator.cost(of: e, catalog: catalog), pricingVersion: catalog.version)) == true { upserts += 1 }
                        case .quota(let q):
                            if (q.limitId ?? "codex") == "codex", newestQuota == nil || q.capturedAt > newestQuota!.capturedAt { newestQuota = q }
                            if let e = CodexLineParser.legacyUsage(line: line, state: state, sourceFile: path),
                               (try? store.upsert(e, cost: CostCalculator.cost(of: e, catalog: catalog), pricingVersion: catalog.version)) == true { upserts += 1 }
                        case .malformed: malformed += 1
                        case .context, .skipped: break
                        }
                    }
                    if result.restarted { report.restartedFiles += 1 }
                    try store.saveCursor(result.cursor, malformed: malformed, incomplete: 0, restarted: result.restarted)
                    report.linesRead += result.linesRead
                }
                saveFileState(state, path)
                if let q = newestQuota { saveQuotaIfNewer(q) }
                report.filesRead += 1
                report.eventsUpserted += upserts
                report.malformedLines += malformed
            } catch {
                report.errors.append("\((path as NSString).lastPathComponent): \(error)")
            }
        }
        report.duration = Date().timeIntervalSince(started)
        return report
    }
}


// MARK: - Codex thread ledger (state_*.sqlite) — the source of Codex Meter's "All local logs"

public struct CodexLedger: Equatable, Sendable {
    public struct ModelTotal: Equatable, Sendable, Identifiable {
        public var id: String { model }
        public var model: String
        public var tokens: Int
        public var threads: Int
    }
    public var file: String
    public var totalTokens: Int
    public var threads: Int
    public var byModel: [ModelTotal]
    public var lastUpdated: Date?
    /// Tokens per (model, UTC day of the thread's last update) — lets dated price rules apply.
    public struct DayBucket: Equatable, Sendable {
        public var model: String
        public var day: Date
        public var tokens: Int
        public init(model: String, day: Date, tokens: Int) { self.model = model; self.day = day; self.tokens = tokens }
    }
    public var buckets: [DayBucket] = []

    /// Newest state_N.sqlite in the Codex home (Codex bumps N on schema migrations).
    public static func locate(codexHome: URL) -> URL? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: codexHome.path) else { return nil }
        let candidates = names.compactMap { n -> (Int, String)? in
            guard n.hasPrefix("state_"), n.hasSuffix(".sqlite"),
                  let v = Int(n.dropFirst(6).dropLast(7)) else { return nil }
            return (v, n)
        }
        return candidates.max { $0.0 < $1.0 }.map { codexHome.appendingPathComponent($0.1) }
    }

    /// Read-only. Only aggregate columns are queried (no titles, messages or paths are read).
    public static func read(codexHome: URL) throws -> CodexLedger? {
        guard let url = locate(codexHome: codexHome) else { return nil }
        let db = try SQLiteDB(path: url.path, readOnly: true)
        var total = 0, count = 0
        var last: Date?
        try db.prepare("SELECT COALESCE(SUM(tokens_used),0), COUNT(*), MAX(updated_at) FROM threads").bind([]).rows {
            total = $0.int(0); count = $0.int(1)
            if !$0.isNull(2) { last = Date(timeIntervalSince1970: $0.double(2)) }
        }
        var models: [ModelTotal] = []
        // `model` column exists in newer schemas only.
        if (try? db.prepare("SELECT COALESCE(model,'unknown'), SUM(tokens_used), COUNT(*) FROM threads GROUP BY 1 ORDER BY 2 DESC")
            .bind([]).rows { models.append(ModelTotal(model: $0.string(0) ?? "unknown", tokens: $0.int(1), threads: $0.int(2))) }) == nil {
            models = []
        }
        var buckets: [DayBucket] = []
        let bucketSQL = "SELECT COALESCE(model,'unknown'), CAST(COALESCE(updated_at,0)/86400 AS INTEGER), SUM(tokens_used) FROM threads GROUP BY 1,2"
        if (try? db.prepare(bucketSQL).bind([]).rows {
            buckets.append(DayBucket(model: $0.string(0) ?? "unknown", day: Date(timeIntervalSince1970: Double($0.int(1)) * 86400), tokens: $0.int(2)))
        }) == nil {
            buckets = [DayBucket(model: "unknown", day: last ?? Date(), tokens: total)]   // old schema: no model column
        }
        return CodexLedger(file: url.path, totalTokens: total, threads: count, byModel: models, lastUpdated: last, buckets: buckets)
    }
}

// MARK: - USD estimate for the thread ledger

/// Codex stores one token total per thread (no input / cached / output split). To price it we
/// borrow the split this Mac's own session logs show for the same model (or for all Codex
/// models when that model has no logs left), then apply the list price that was in force on
/// the thread's last-update day. Models with no known price are excluded and reported.
public struct CodexLedgerEstimate: Equatable, Sendable {
    public var estimatedUSD: Double = 0
    public var pricedTokens: Int = 0
    public var unpricedTokens: Int = 0
    public struct ModelTokens: Equatable, Sendable {
        public var model: String
        public var tokens: Int
    }
    /// Unpriced models, largest first, with their token totals.
    public var unpricedModels: [ModelTokens] = []
    /// Priced tokens whose split came from the all-models average (model had no session logs).
    public var averageMixTokens: Int = 0

    public init() {}

    /// - Parameters:
    ///   - logMix: token totals from session logs keyed by lower-cased model id.
    ///   - overallMix: token totals over every Codex response in the session logs.
    public static func compute(ledger: CodexLedger, logMix: [String: TokenTotals], overallMix: TokenTotals?,
                               catalog: PricingCatalog = .openAI) -> CodexLedgerEstimate {
        var r = CodexLedgerEstimate()
        var unpriced: [String: Int] = [:]
        let fallback: TokenTotals = (overallMix?.total ?? 0) > 0 ? overallMix! : TokenTotals(input: 1)   // no logs at all: treat as fresh input
        for b in ledger.buckets where b.tokens > 0 {
            let key = b.model.lowercased()
            guard let rule = catalog.rule(forKey: key, at: b.day) else { unpriced[b.model, default: 0] += b.tokens; continue }
            let own = logMix[key].flatMap { $0.total > 0 ? $0 : nil }
            let mix = own ?? fallback
            if mix.cacheWrite > 0 && rule.standard.cacheWrite5m == 0 {
                unpriced[b.model, default: 0] += b.tokens
                continue
            }
            if own == nil { r.averageMixTokens += b.tokens }
            let t = Double(mix.total), rates = rule.standard
            let perToken = (Double(mix.input) * rates.input + Double(mix.cacheRead) * rates.cacheRead
                            + Double(mix.output) * rates.output + Double(mix.cacheWrite) * rates.cacheWrite5m) / t / 1_000_000
            r.estimatedUSD += Double(b.tokens) * perToken
            r.pricedTokens += b.tokens
        }
        r.unpricedTokens = unpriced.values.reduce(0, +)
        r.unpricedModels = unpriced.sorted { $0.value > $1.value }.map { ModelTokens(model: $0.key, tokens: $0.value) }
        return r
    }
}
