import Foundation
import ClaudeMeterCore

/// Everything the popover needs after one refresh.
struct RefreshResult: Sendable {
    var report: ImportReport?
    var error: String?
    var totals: UsageRow?
    var models: [UsageRow] = []
    var activeSessions: [UsageRow] = []
    var recentSessions: [UsageRow] = []
    var latestEvent: UsageStore.LatestEvent?
    var stats: UsageStore.Stats?
    var snapshots: [TelemetrySnapshot] = []
    var roots: [String] = []
    var finishedAt = Date()
}

struct AnalyticsData: Sendable {
    var totals: UsageRow?
    var models: [UsageRow] = []
    var projects: [UsageRow] = []
    var sessions: [UsageRow] = []
    var byModelSeries: [SeriesPoint] = []
    var overallSeries: [SeriesPoint] = []
}

/// Owns the database and does all file/SQLite work off the main thread.
actor MeterEngine {
    private var prices = PricingCatalog.bundled
    private var engine: ImportEngine?
    private var paths: MeterPaths
    private var openError: String?

    init(paths: MeterPaths) { self.paths = paths }

    func updatePaths(_ p: MeterPaths) {
        paths = p
        engine = nil  // reopen with the new roots on next use (same database file)
    }

    private func ensure() -> ImportEngine? {
        if engine == nil {
            do { engine = try ImportEngine(paths: paths, catalog: prices); openError = nil }
            catch { openError = "Could not open database: \(error)" }
        }
        return engine
    }

    func refresh(catalog: PricingCatalog, changed: [String]?, popover: Filter, activeWindow: TimeInterval, retentionDays: Int) -> RefreshResult {
        if prices.version != catalog.version { prices = catalog; engine = nil }
        let co = popover.claudeOnly
        var r = RefreshResult()
        r.roots = paths.transcriptRoots.map(\.path)
        r.snapshots = TelemetryStore(directory: paths.telemetryDir).loadAll()
        guard let e = ensure() else { r.error = openError; return r }
        r.report = e.importNew(changedPaths: changed)
        if changed == nil, retentionDays > 0 { _ = e.applyRetention(days: retentionDays) }
        r.totals = e.store.totals(popover)
        r.models = e.store.byModel(popover)
        let now = Date()
        r.activeSessions = e.store.bySession(Filter(range: DateRange(start: now.addingTimeInterval(-activeWindow)), claudeOnly: co), limit: 20)
        r.recentSessions = e.store.bySession(Filter(claudeOnly: co), limit: 8)
        r.latestEvent = e.store.latestEvent(claudeOnly: co)
        r.stats = e.store.stats()
        r.finishedAt = Date()
        return r
    }

    func analytics(_ f: Filter, bucket: Bucket) -> AnalyticsData {
        guard let e = ensure() else { return AnalyticsData() }
        var a = AnalyticsData()
        a.totals = e.store.totals(f)
        a.models = e.store.byModel(Filter(range: f.range, project: f.project, claudeOnly: f.claudeOnly))
        a.projects = e.store.byProject(Filter(range: f.range, modelKey: f.modelKey, claudeOnly: f.claudeOnly), limit: 100)
        a.sessions = e.store.bySession(Filter(range: f.range, modelKey: f.modelKey, project: f.project, claudeOnly: f.claudeOnly), limit: 300)
        a.byModelSeries = e.store.series(f, bucket: bucket, groupByModel: true)
        a.overallSeries = e.store.series(f, bucket: bucket, groupByModel: false)
        return a
    }

    func reimportAll() -> String {
        guard let e = ensure() else { return openError ?? "unavailable" }
        do {
            let r = try e.reimportAll()
            return "Re-imported \(r.eventsUpserted) responses from \(r.filesRead) files in \(String(format: "%.1f", r.duration))s."
        } catch { return "Re-import failed: \(error)" }
    }

    func rebuildCosts() -> String {
        guard let e = ensure() else { return openError ?? "unavailable" }
        do {
            let n = try e.store.recomputeCosts(catalog: e.catalog)
            return "Re-priced \(n) responses with pricing \(e.catalog.version)."
        } catch { return "Rebuild failed: \(error)" }
    }

    func clearCache() -> String {
        engine = nil
        let fm = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            try? fm.removeItem(atPath: paths.databaseURL.path + suffix)
        }
        guard let e = ensure() else { return openError ?? "unavailable" }
        let r = e.importNew()
        return "Database cleared (quota snapshots kept). Rebuilt from local logs: \(r.eventsUpserted) responses."
    }

    func pruneTelemetry() {
        TelemetryStore(directory: paths.telemetryDir).prune(olderThan: 7 * 86_400)
    }

    func exportCSV(_ f: Filter, to url: URL) throws -> Int {
        guard let e = ensure() else { throw CocoaError(.fileWriteUnknown) }
        var out = ""
        var n = -1
        e.store.exportEvents(f) { fields in
            out += fields.map(Self.csvEscape).joined(separator: ",") + "\n"
            n += 1
        }
        try out.data(using: .utf8)!.write(to: url, options: .atomic)
        return max(n, 0)
    }

    func exportJSON(_ f: Filter, to url: URL) throws {
        guard let e = ensure() else { throw CocoaError(.fileWriteUnknown) }
        func row(_ r: UsageRow) -> [String: Any] {
            [
                "key": r.id, "title": r.title, "model_ids": r.modelIds,
                "input_tokens": r.tokens.input, "output_tokens": r.tokens.output,
                "cache_read_tokens": r.tokens.cacheRead, "cache_write_tokens": r.tokens.cacheWrite,
                "sessions": r.sessions, "responses": r.cost.events,
                "estimated_api_cost_usd": r.cost.estimatedUSD,
                "unpriced_responses": r.cost.unpricedEvents, "assumed_price_responses": r.cost.assumedEvents,
                "last_used": r.lastSeen.map { ISO8601DateFormatter().string(from: $0) as Any } ?? NSNull(),
            ]
        }
        let daily = e.store.series(f, bucket: .day, groupByModel: true).map { p -> [String: Any] in
            ["day": p.bucket, "model": p.group, "input_tokens": p.tokens.input, "output_tokens": p.tokens.output,
             "cache_read_tokens": p.tokens.cacheRead, "cache_write_tokens": p.tokens.cacheWrite,
             "estimated_api_cost_usd": p.costUSD]
        }
        let doc: [String: Any] = [
            "generated_at": ISO8601DateFormatter().string(from: Date()),
            "note": "Estimated API-equivalent value from local Claude Code logs. Not a bill.",
            "pricing_version": e.catalog.version,
            "by_model": e.store.byModel(f).map(row),
            "by_project": e.store.byProject(f).map(row),
            "daily_by_model": daily,
        ]
        let data = try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    static func csvEscape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }
}

// MARK: - Codex provider engine (independent actor, own database)

struct CodexRefreshResult: Sendable {
    var report: ImportReport?
    var error: String?
    var quota: CodexQuotaSnapshot?
    var today: UsageRow?
    var last7d: UsageRow?
    var allTime: UsageRow?
    var models: [UsageRow] = []
    var recentSessions: [UsageRow] = []
    var stats: UsageStore.Stats?
    var roots: [String] = []
    var ledger: CodexLedger?
    var ledgerEstimate: CodexLedgerEstimate?
    var ledgerError: String?
    var finishedAt = Date()
}

actor CodexEngine {
    private var prices = PricingCatalog.openAI
    private var engine: CodexImportEngine?
    private let paths: CodexPaths
    private let dbPath: String
    private var openError: String?

    init(paths: CodexPaths, dbPath: String) { self.paths = paths; self.dbPath = dbPath }

    private func ensure() -> CodexImportEngine? {
        if engine == nil {
            do { engine = try CodexImportEngine(paths: paths, databasePath: dbPath, catalog: prices); openError = nil }
            catch { openError = "Could not open Codex database: \(error)" }
        }
        return engine
    }

    func refresh(catalog: PricingCatalog, changed: [String]?, modelsRange: DateRange) -> CodexRefreshResult {
        if prices.version != catalog.version { prices = catalog; engine = nil }
        var r = CodexRefreshResult()
        r.roots = paths.roots.map(\.path)
        guard !r.roots.isEmpty else { r.error = "No Codex session folder found at \(paths.codexHome.path)"; return r }
        guard let e = ensure() else { r.error = openError; return r }
        r.report = e.importNew(changedPaths: changed)
        r.quota = e.latestQuota
        let now = Date()
        r.today = e.store.totals(Filter(range: RangePreset.today.range(now: now)))
        r.last7d = e.store.totals(Filter(range: RangePreset.last7d.range(now: now)))
        r.allTime = e.store.totals(Filter())
        r.models = e.store.byModel(Filter(range: modelsRange))
        r.recentSessions = e.store.bySession(Filter(), limit: 8)
        r.stats = e.store.stats()
        do { r.ledger = try CodexLedger.read(codexHome: paths.codexHome) }
        catch { r.ledgerError = "Codex state database busy or unreadable: \(error)" }
        if let l = r.ledger {
            var mix: [String: TokenTotals] = [:]
            for row in e.store.byModel(Filter()) { mix[row.id.lowercased(), default: TokenTotals()] = mix[row.id.lowercased(), default: TokenTotals()] + row.tokens }
            r.ledgerEstimate = CodexLedgerEstimate.compute(ledger: l, logMix: mix, overallMix: r.allTime?.tokens, catalog: e.catalog)
        }
        r.finishedAt = Date()
        return r
    }

    func analytics(_ input: Filter, bucket: Bucket) -> AnalyticsData {
        guard let e = ensure() else { return AnalyticsData() }
        var a = AnalyticsData()
        let f = Filter(range: input.range, modelKey: input.modelKey, project: input.project)  // no Claude-only filter here
        a.totals = e.store.totals(f)
        a.models = e.store.byModel(Filter(range: f.range, project: f.project))
        a.projects = e.store.byProject(Filter(range: f.range, modelKey: f.modelKey), limit: 100)
        a.sessions = e.store.bySession(Filter(range: f.range, modelKey: f.modelKey, project: f.project), limit: 300)
        a.byModelSeries = e.store.series(f, bucket: bucket, groupByModel: true)
        a.overallSeries = e.store.series(f, bucket: bucket, groupByModel: false)
        return a
    }

    /// One official live check through `codex app-server` (runs off the main actor).
    func fetchLive() -> Result<CodexQuotaSnapshot, CodexLiveClient.Failure> {
        guard let exe = CodexLiveClient.locate() else { return .failure(.notFound) }
        return CodexLiveClient.fetch(executable: exe)
    }

    func reimportAll() -> String {
        guard let e = ensure() else { return openError ?? "unavailable" }
        do { try e.store.resetAll(); let r = e.importNew(); return "Codex: re-imported \(r.eventsUpserted) responses." }
        catch { return "Codex re-import failed: \(error)" }
    }
}
