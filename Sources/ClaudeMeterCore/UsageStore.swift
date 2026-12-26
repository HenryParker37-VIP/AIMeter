import Foundation

public struct DateRange: Equatable, Sendable {
    public var start: Date?
    public var end: Date?
    public init(start: Date? = nil, end: Date? = nil) { self.start = start; self.end = end }
    public static let all = DateRange()
}

public enum RangePreset: String, CaseIterable, Identifiable, Sendable, Codable {
    case today, last24h, last7d, last30d, all, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .today: return "Today"
        case .last24h: return "24h"
        case .last7d: return "7 days"
        case .last30d: return "30 days"
        case .all: return "All"
        case .custom: return "Custom"
        }
    }
    public func range(now: Date = Date(), calendar: Calendar = .current, custom: DateRange = .all) -> DateRange {
        switch self {
        case .today: return DateRange(start: calendar.startOfDay(for: now), end: nil)
        case .last24h: return DateRange(start: now.addingTimeInterval(-86_400), end: nil)
        case .last7d: return DateRange(start: now.addingTimeInterval(-7 * 86_400), end: nil)
        case .last30d: return DateRange(start: now.addingTimeInterval(-30 * 86_400), end: nil)
        case .all: return .all
        case .custom: return custom
        }
    }
}

public enum Bucket: String, CaseIterable, Sendable {
    case hour, day, week, month
    var sqliteFormat: String {
        switch self {
        case .hour: return "%Y-%m-%d %H:00"
        case .day: return "%Y-%m-%d"
        case .week: return "%Y-W%W"
        case .month: return "%Y-%m"
        }
    }
}

public struct UsageRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var tokens: TokenTotals
    public var cost: CostSummary
    public var sessions: Int
    public var firstSeen: Date?
    public var lastSeen: Date?
    /// Distinct raw model identifiers in this group.
    public var modelIds: [String]
}

public struct SeriesPoint: Identifiable, Equatable, Sendable {
    public var id: String { bucket + "|" + group }
    public var bucket: String
    public var bucketStart: Date
    public var group: String
    public var groupTitle: String
    public var tokens: TokenTotals
    public var costUSD: Double
}

public struct Filter: Equatable, Sendable {
    public var range: DateRange = .all
    public var modelKey: String?
    public var project: String?
    public var sessionId: String?
    /// Only Claude models (excludes non-Claude models routed through a gateway).
    public var claudeOnly: Bool = false
    public init(range: DateRange = .all, modelKey: String? = nil, project: String? = nil, sessionId: String? = nil, claudeOnly: Bool = false) {
        self.range = range; self.modelKey = modelKey; self.project = project; self.sessionId = sessionId; self.claudeOnly = claudeOnly
    }
}

/// Local, metadata-only usage history.
public final class UsageStore {
    public let db: SQLiteDB
    public let path: String
    public static let schemaVersion = 1

    public init(path: String) throws {
        self.path = path
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        db = try SQLiteDB(path: path)
        try db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY;")
        try migrate()
    }

    private func migrate() throws {
        try db.exec("""
        CREATE TABLE IF NOT EXISTS usage_events(
          dedupe_key TEXT PRIMARY KEY,
          message_id TEXT, request_id TEXT,
          session_id TEXT NOT NULL, project_path TEXT NOT NULL,
          model TEXT NOT NULL, model_key TEXT NOT NULL,
          ts REAL NOT NULL,
          input_tokens INTEGER NOT NULL DEFAULT 0,
          output_tokens INTEGER NOT NULL DEFAULT 0,
          cache_read_tokens INTEGER NOT NULL DEFAULT 0,
          cache_write_5m INTEGER NOT NULL DEFAULT 0,
          cache_write_1h INTEGER NOT NULL DEFAULT 0,
          cache_write_unknown INTEGER NOT NULL DEFAULT 0,
          speed TEXT, inference_geo TEXT,
          is_sidechain INTEGER NOT NULL DEFAULT 0,
          source_file TEXT,
          cost_usd REAL NOT NULL DEFAULT 0,
          cost_status INTEGER NOT NULL DEFAULT 0,
          pricing_version TEXT
        );
        CREATE INDEX IF NOT EXISTS ix_events_ts ON usage_events(ts);
        CREATE INDEX IF NOT EXISTS ix_events_model ON usage_events(model_key, ts);
        CREATE INDEX IF NOT EXISTS ix_events_session ON usage_events(session_id);
        CREATE INDEX IF NOT EXISTS ix_events_project ON usage_events(project_path, ts);
        CREATE TABLE IF NOT EXISTS files(
          path TEXT PRIMARY KEY, file_id TEXT, offset INTEGER, size INTEGER, mtime REAL, head_hash TEXT, head_len INTEGER,
          malformed INTEGER NOT NULL DEFAULT 0, incomplete INTEGER NOT NULL DEFAULT 0, restarts INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
        """)
        try setMeta("schema_version", String(Self.schemaVersion))
    }

    // MARK: meta

    public func meta(_ key: String) -> String? {
        var out: String?
        try? db.prepare("SELECT value FROM meta WHERE key=?").bind([key]).rows { out = $0.string(0) }
        return out
    }

    public func setMeta(_ key: String, _ value: String) throws {
        try db.prepare("INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value")
            .bind([key, value]).run()
    }

    // MARK: writes

    private lazy var upsertStmt: SQLiteDB.Statement? = try? db.prepare("""
    INSERT INTO usage_events(dedupe_key,message_id,request_id,session_id,project_path,model,model_key,ts,
      input_tokens,output_tokens,cache_read_tokens,cache_write_5m,cache_write_1h,cache_write_unknown,
      speed,inference_geo,is_sidechain,source_file,cost_usd,cost_status,pricing_version)
    VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
    ON CONFLICT(dedupe_key) DO UPDATE SET
      input_tokens=excluded.input_tokens, output_tokens=excluded.output_tokens,
      cache_read_tokens=excluded.cache_read_tokens, cache_write_5m=excluded.cache_write_5m,
      cache_write_1h=excluded.cache_write_1h, cache_write_unknown=excluded.cache_write_unknown,
      speed=excluded.speed, cost_usd=excluded.cost_usd, cost_status=excluded.cost_status,
      pricing_version=excluded.pricing_version
    WHERE (excluded.output_tokens + excluded.input_tokens + excluded.cache_read_tokens
           + excluded.cache_write_5m + excluded.cache_write_1h + excluded.cache_write_unknown)
        > (usage_events.output_tokens + usage_events.input_tokens + usage_events.cache_read_tokens
           + usage_events.cache_write_5m + usage_events.cache_write_1h + usage_events.cache_write_unknown)
    """)

    /// Inserts an event, or — for a repeated message/request id (streaming chunks, resumed
    /// sessions replaying history) — keeps a single row with the most complete token counts.
    /// Returns true when a row was inserted or improved.
    @discardableResult
    public func upsert(_ e: UsageEvent, cost: EventCost, pricingVersion: String) throws -> Bool {
        guard let stmt = upsertStmt else { throw SQLiteError(code: -1, message: "upsert not prepared") }
        let identity = ModelNormalizer.identify(e.model)
        try stmt.bind([
            e.dedupeKey, e.messageId, e.requestId, e.sessionId, e.projectPath, e.model, identity.groupKey,
            e.timestamp.timeIntervalSince1970, e.inputTokens, e.outputTokens, e.cacheReadTokens,
            e.cacheWrite5mTokens, e.cacheWrite1hTokens, e.cacheWriteUnknownTTLTokens,
            e.speed, e.inferenceGeo, e.isSidechain, e.sourceFile, cost.usd, cost.status.rawValue, pricingVersion,
        ]).run()
        return db.changes > 0
    }

    public func cursor(for path: String) -> FileCursor? {
        var c: FileCursor?
        try? db.prepare("SELECT file_id, offset, size, mtime, head_hash, head_len FROM files WHERE path=?").bind([path]).rows {
            c = FileCursor(path: path, fileId: $0.string(0) ?? "", offset: Int64($0.int(1)), size: Int64($0.int(2)), mtime: $0.double(3),
                           headHash: $0.string(4) ?? "", headLength: $0.int(5))
        }
        return c
    }

    public func allCursors() -> [String: FileCursor] {
        var out: [String: FileCursor] = [:]
        try? db.prepare("SELECT path, file_id, offset, size, mtime, head_hash, head_len FROM files").bind([]).rows {
            let p = $0.string(0) ?? ""
            out[p] = FileCursor(path: p, fileId: $0.string(1) ?? "", offset: Int64($0.int(2)), size: Int64($0.int(3)), mtime: $0.double(4),
                                headHash: $0.string(5) ?? "", headLength: $0.int(6))
        }
        return out
    }

    public func saveCursor(_ c: FileCursor, malformed: Int, incomplete: Int, restarted: Bool) throws {
        try db.prepare("""
        INSERT INTO files(path,file_id,offset,size,mtime,head_hash,head_len,malformed,incomplete,restarts) VALUES(?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(path) DO UPDATE SET file_id=excluded.file_id, offset=excluded.offset, size=excluded.size,
          mtime=excluded.mtime, head_hash=excluded.head_hash, head_len=excluded.head_len, malformed=files.malformed+excluded.malformed,
          incomplete=files.incomplete+excluded.incomplete, restarts=files.restarts+excluded.restarts
        """).bind([c.path, c.fileId, c.offset, c.size, c.mtime, c.headHash, c.headLength, malformed, incomplete, restarted ? 1 : 0]).run()
    }

    public func recomputeCosts(catalog: PricingCatalog) throws -> Int {
        var events: [(String, UsageEvent)] = []
        try db.prepare("""
        SELECT dedupe_key, model, ts, input_tokens, output_tokens, cache_read_tokens, cache_write_5m,
               cache_write_1h, cache_write_unknown, speed, inference_geo FROM usage_events
        """).bind([]).rows { r in
            let e = UsageEvent(dedupeKey: r.string(0) ?? "", sessionId: "", projectPath: "", model: r.string(1) ?? "",
                               timestamp: Date(timeIntervalSince1970: r.double(2)), inputTokens: r.int(3),
                               outputTokens: r.int(4), cacheReadTokens: r.int(5), cacheWrite5mTokens: r.int(6),
                               cacheWrite1hTokens: r.int(7), cacheWriteUnknownTTLTokens: r.int(8),
                               speed: r.string(9), inferenceGeo: r.string(10))
            events.append((e.dedupeKey, e))
        }
        let upd = try db.prepare("UPDATE usage_events SET cost_usd=?, cost_status=?, pricing_version=?, model_key=? WHERE dedupe_key=?")
        try db.transaction {
            for (key, e) in events {
                let c = CostCalculator.cost(of: e, catalog: catalog)
                try upd.bind([c.usd, c.status.rawValue, catalog.version, ModelNormalizer.identify(e.model).groupKey, key]).run()
            }
        }
        try setMeta("pricing_version", catalog.version)
        return events.count
    }

    public func deleteEvents(olderThan date: Date) throws -> Int {
        try db.prepare("DELETE FROM usage_events WHERE ts < ?").bind([date.timeIntervalSince1970]).run()
        return db.changes
    }

    public func resetAll() throws {
        try db.exec("DELETE FROM usage_events; DELETE FROM files; DELETE FROM meta WHERE key != 'schema_version';")
        try db.exec("VACUUM")
    }

    // MARK: reads

    private func whereClause(_ f: Filter) -> (String, [Any?]) {
        var parts: [String] = []
        var args: [Any?] = []
        if let s = f.range.start { parts.append("ts >= ?"); args.append(s.timeIntervalSince1970) }
        if let e = f.range.end { parts.append("ts < ?"); args.append(e.timeIntervalSince1970) }
        if let m = f.modelKey { parts.append("model_key = ?"); args.append(m) }
        if let p = f.project { parts.append("project_path = ?"); args.append(p) }
        if let s = f.sessionId { parts.append("session_id = ?"); args.append(s) }
        if f.claudeOnly { parts.append("LOWER(model) LIKE '%claude%'") }
        return (parts.isEmpty ? "" : "WHERE " + parts.joined(separator: " AND "), args)
    }

    private static let sums = """
    SUM(input_tokens), SUM(output_tokens), SUM(cache_read_tokens),
    SUM(cache_write_5m + cache_write_1h + cache_write_unknown),
    SUM(CASE WHEN cost_status < 2 THEN cost_usd ELSE 0 END),
    SUM(CASE WHEN cost_status = 1 THEN 1 ELSE 0 END),
    SUM(CASE WHEN cost_status = 2 THEN 1 ELSE 0 END),
    COUNT(*), COUNT(DISTINCT session_id), MIN(ts), MAX(ts)
    """

    private func readSums(_ r: SQLiteDB.Row, from i: Int32) -> (TokenTotals, CostSummary, Int, Date?, Date?) {
        let t = TokenTotals(input: r.int(i), output: r.int(i + 1), cacheRead: r.int(i + 2), cacheWrite: r.int(i + 3))
        let c = CostSummary(estimatedUSD: r.double(i + 4), assumedEvents: r.int(i + 5), unpricedEvents: r.int(i + 6), events: r.int(i + 7))
        let first = r.isNull(i + 9) ? nil : Date(timeIntervalSince1970: r.double(i + 9))
        let last = r.isNull(i + 10) ? nil : Date(timeIntervalSince1970: r.double(i + 10))
        return (t, c, r.int(i + 8), first, last)
    }

    public func totals(_ f: Filter) -> UsageRow {
        let (w, args) = whereClause(f)
        var row = UsageRow(id: "total", title: "Total", tokens: TokenTotals(), cost: CostSummary(), sessions: 0, modelIds: [])
        try? db.prepare("SELECT \(Self.sums) FROM usage_events \(w)").bind(args).rows { r in
            let (t, c, s, first, last) = readSums(r, from: 0)
            row.tokens = t; row.cost = c; row.sessions = s; row.firstSeen = first; row.lastSeen = last
        }
        return row
    }

    public func byModel(_ f: Filter) -> [UsageRow] {
        let (w, args) = whereClause(f)
        var rows: [UsageRow] = []
        try? db.prepare("""
        SELECT model_key, GROUP_CONCAT(DISTINCT model), \(Self.sums) FROM usage_events \(w)
        GROUP BY model_key ORDER BY SUM(input_tokens+output_tokens+cache_read_tokens+cache_write_5m+cache_write_1h+cache_write_unknown) DESC
        """).bind(args).rows { r in
            let key = r.string(0) ?? "?"
            let ids = (r.string(1) ?? "").split(separator: ",").map(String.init).sorted()
            let (t, c, s, first, last) = readSums(r, from: 2)
            let name = ModelNormalizer.identify(ids.first ?? key).displayName
            rows.append(UsageRow(id: key, title: name, subtitle: ids.joined(separator: ", "), tokens: t, cost: c,
                                 sessions: s, firstSeen: first, lastSeen: last, modelIds: ids))
        }
        return rows
    }

    public func byProject(_ f: Filter, limit: Int = 50) -> [UsageRow] {
        let (w, args) = whereClause(f)
        var rows: [UsageRow] = []
        try? db.prepare("""
        SELECT project_path, GROUP_CONCAT(DISTINCT model_key), \(Self.sums) FROM usage_events \(w)
        GROUP BY project_path ORDER BY SUM(cost_usd) DESC, COUNT(*) DESC LIMIT \(limit)
        """).bind(args).rows { r in
            let path = r.string(0) ?? "?"
            let (t, c, s, first, last) = readSums(r, from: 2)
            let models = (r.string(1) ?? "").split(separator: ",").map(String.init).sorted()
            rows.append(UsageRow(id: path, title: (path as NSString).lastPathComponent, subtitle: path, tokens: t, cost: c,
                                 sessions: s, firstSeen: first, lastSeen: last, modelIds: models))
        }
        return rows
    }

    public func bySession(_ f: Filter, limit: Int = 100) -> [UsageRow] {
        let (w, args) = whereClause(f)
        var rows: [UsageRow] = []
        try? db.prepare("""
        SELECT session_id, MAX(project_path), GROUP_CONCAT(DISTINCT model_key), \(Self.sums) FROM usage_events \(w)
        GROUP BY session_id ORDER BY MAX(ts) DESC LIMIT \(limit)
        """).bind(args).rows { r in
            let sid = r.string(0) ?? "?"
            let project = r.string(1) ?? ""
            let (t, c, _, first, last) = readSums(r, from: 3)
            let models = (r.string(2) ?? "").split(separator: ",").map(String.init).sorted()
            rows.append(UsageRow(id: sid, title: (project as NSString).lastPathComponent, subtitle: project,
                                 tokens: t, cost: c, sessions: 1, firstSeen: first, lastSeen: last, modelIds: models))
        }
        return rows
    }

    public func series(_ f: Filter, bucket: Bucket, groupByModel: Bool = true) -> [SeriesPoint] {
        let (w, args) = whereClause(f)
        let fmt = bucket.sqliteFormat
        var points: [SeriesPoint] = []
        let group = groupByModel ? "model_key" : "'all'"
        try? db.prepare("""
        SELECT strftime('\(fmt)', ts, 'unixepoch', 'localtime') AS b, \(group), MIN(ts), MAX(model), \(Self.sums)
        FROM usage_events \(w) GROUP BY b, \(group) ORDER BY b
        """).bind(args).rows { r in
            let (t, c, _, _, _) = readSums(r, from: 4)
            let key = r.string(1) ?? "?"
            let title = groupByModel ? ModelNormalizer.identify(r.string(3) ?? key).displayName : "All models"
            points.append(SeriesPoint(bucket: r.string(0) ?? "", bucketStart: Date(timeIntervalSince1970: r.double(2)),
                                      group: key, groupTitle: title, tokens: t, costUSD: c.estimatedUSD))
        }
        return points
    }

    public struct LatestEvent: Equatable, Sendable {
        public var model: String
        public var timestamp: Date
        public var sessionId: String
        public var project: String
    }

    public func latestEvent(claudeOnly: Bool = false) -> LatestEvent? {
        var out: LatestEvent?
        let w = claudeOnly ? "WHERE LOWER(model) LIKE '%claude%'" : ""
        try? db.prepare("SELECT model, ts, session_id, project_path FROM usage_events \(w) ORDER BY ts DESC LIMIT 1").bind([]).rows {
            out = LatestEvent(model: $0.string(0) ?? "", timestamp: Date(timeIntervalSince1970: $0.double(1)),
                              sessionId: $0.string(2) ?? "", project: $0.string(3) ?? "")
        }
        return out
    }

    public struct Stats: Equatable, Sendable {
        public var events: Int
        public var files: Int
        public var malformedLines: Int
        public var incompleteRecords: Int
        public var restarts: Int
    }

    public func stats() -> Stats {
        var s = Stats(events: 0, files: 0, malformedLines: 0, incompleteRecords: 0, restarts: 0)
        try? db.prepare("SELECT COUNT(*) FROM usage_events").bind([]).rows { s.events = $0.int(0) }
        try? db.prepare("SELECT COUNT(*), COALESCE(SUM(malformed),0), COALESCE(SUM(incomplete),0), COALESCE(SUM(restarts),0) FROM files").bind([]).rows {
            s.files = $0.int(0); s.malformedLines = $0.int(1); s.incompleteRecords = $0.int(2); s.restarts = $0.int(3)
        }
        return s
    }

    /// Metadata-only export rows (no message content exists in the database).
    public func exportEvents(_ f: Filter, _ each: ([String]) -> Void) {
        let (w, args) = whereClause(f)
        each(["timestamp_utc", "session_id", "project_path", "model", "input_tokens", "output_tokens",
              "cache_read_tokens", "cache_write_5m_tokens", "cache_write_1h_tokens", "cache_write_unknown_ttl_tokens",
              "estimated_api_cost_usd", "cost_status", "pricing_version"])
        let iso = ISO8601DateFormatter()
        try? db.prepare("""
        SELECT ts, session_id, project_path, model, input_tokens, output_tokens, cache_read_tokens, cache_write_5m,
               cache_write_1h, cache_write_unknown, cost_usd, cost_status, pricing_version FROM usage_events \(w) ORDER BY ts
        """).bind(args).rows { r in
            let status = ["priced", "assumed", "unpriced"][min(max(r.int(11), 0), 2)]
            each([iso.string(from: Date(timeIntervalSince1970: r.double(0))), r.string(1) ?? "", r.string(2) ?? "",
                  r.string(3) ?? "", "\(r.int(4))", "\(r.int(5))", "\(r.int(6))", "\(r.int(7))", "\(r.int(8))",
                  "\(r.int(9))", String(format: "%.6f", r.double(10)), status, r.string(12) ?? ""])
        }
    }
}
