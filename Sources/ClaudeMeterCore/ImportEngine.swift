import Foundation

public struct ImportReport: Equatable, Sendable {
    public var filesConsidered = 0
    public var filesRead = 0
    public var linesRead = 0
    public var eventsUpserted = 0
    public var malformedLines = 0
    public var incompleteRecords = 0
    public var restartedFiles = 0
    public var errors: [String] = []
    public var duration: TimeInterval = 0
    public init() {}
}

/// Turns Claude Code transcripts into usage rows, incrementally.
/// Confine an instance to a single serial queue.
public final class ImportEngine {
    public let paths: MeterPaths
    public let store: UsageStore
    public let catalog: PricingCatalog

    public init(paths: MeterPaths, catalog: PricingCatalog = .bundled, databasePath: String? = nil) throws {
        self.paths = paths
        self.catalog = catalog
        self.store = try UsageStore(path: databasePath ?? paths.databaseURL.path)
        if store.meta("pricing_version") != catalog.version {
            // Price list changed with an app update: re-price stored history with dated rules.
            _ = try store.recomputeCosts(catalog: catalog)
        }
    }

    /// Imports new lines. `changedPaths` narrows work to files reported by the file watcher;
    /// nil means a reconciliation pass that stats every transcript (cheap — no reads unless changed).
    @discardableResult
    public func importNew(changedPaths: [String]? = nil) -> ImportReport {
        let started = Date()
        var report = ImportReport()
        let candidates: [String]
        if let changed = changedPaths {
            candidates = Array(Set(changed.filter { $0.hasSuffix(".jsonl") })).sorted()
        } else {
            candidates = paths.discoverTranscripts()
        }
        report.filesConsidered = candidates.count
        let cursors = store.allCursors()

        for path in candidates {
            let cursor = cursors[path]
            guard IncrementalJSONLReader.needsRead(path: path, cursor: cursor) else { continue }
            let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let projectDir = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            var malformed = 0, incomplete = 0, upserts = 0
            do {
                try store.db.transaction {
                    let result = try IncrementalJSONLReader.read(path: path, cursor: cursor) { line in
                        switch TranscriptLineParser.parse(line: line, sourceFile: path,
                                                          fallbackSessionId: fileName, fallbackProject: projectDir) {
                        case .event(let e):
                            let cost = CostCalculator.cost(of: e, catalog: catalog)
                            if (try? store.upsert(e, cost: cost, pricingVersion: catalog.version)) == true { upserts += 1 }
                        case .malformed:
                            malformed += 1
                        case .skipped(let reason):
                            if reason == .missingTokenFields || reason == .missingTimestamp || reason == .missingModel {
                                incomplete += 1
                            }
                        }
                    }
                    try store.saveCursor(result.cursor, malformed: malformed, incomplete: incomplete, restarted: result.restarted)
                    report.linesRead += result.linesRead
                    if result.restarted { report.restartedFiles += 1 }
                }
                report.filesRead += 1
                report.eventsUpserted += upserts
                report.malformedLines += malformed
                report.incompleteRecords += incomplete
            } catch {
                report.errors.append("\((path as NSString).lastPathComponent): \(error)")
            }
        }
        report.duration = Date().timeIntervalSince(started)
        return report
    }

    /// Forgets all imported data and cursors, then re-reads every transcript.
    @discardableResult
    public func reimportAll() throws -> ImportReport {
        try store.resetAll()
        try store.setMeta("pricing_version", catalog.version)
        return importNew()
    }

    public func applyRetention(days: Int, now: Date = Date()) -> Int {
        guard days > 0 else { return 0 }
        return (try? store.deleteEvents(olderThan: now.addingTimeInterval(-Double(days) * 86_400))) ?? 0
    }
}
