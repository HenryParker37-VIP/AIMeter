import XCTest
@testable import ClaudeMeterCore

final class ParserTests: XCTestCase {
    func parse(_ s: String) -> LineOutcome {
        TranscriptLineParser.parse(line: Data(s.utf8), sourceFile: "/x.jsonl", fallbackSessionId: "fb", fallbackProject: "proj")
    }

    func testAssistantLineYieldsMetadataOnly() {
        guard case .event(let e) = parse(Fixture.assistant(id: "msg_1", w5: 100, w1h: 400)) else { return XCTFail() }
        XCTAssertEqual(e.dedupeKey, "m:msg_1|r:req_1")
        XCTAssertEqual(e.model, "claude-opus-5-5")
        XCTAssertEqual(e.sessionId, "sess-A")
        XCTAssertEqual(e.projectPath, "/Users/dev/alpha")
        XCTAssertEqual(e.cacheWrite5mTokens, 100)
        XCTAssertEqual(e.cacheWrite1hTokens, 400)
        XCTAssertEqual(e.cacheWriteUnknownTTLTokens, 0)
        XCTAssertEqual(e.totalTokens, 10 + 100 + 1000 + 500)
        // No field of the event can hold content.
        XCTAssertFalse(String(describing: e).contains("SECRET"))
    }

    func testSkipsAndIncompleteRecords() {
        XCTAssertEqual(parse(Fixture.user()), .skipped(.noUsage))
        XCTAssertEqual(parse(Fixture.assistant(id: "m", model: "<synthetic>")), .skipped(.syntheticModel))
        XCTAssertEqual(parse(Fixture.assistant(id: "m", apiError: true)), .skipped(.apiError))
        XCTAssertEqual(parse(Fixture.assistant(id: "m", input: nil, output: nil, cacheRead: nil, cacheCreate: nil)),
                       .skipped(.missingTokenFields))
        XCTAssertEqual(parse(#"{"type":"assistant","usage": {"#), .malformed)
        XCTAssertEqual(parse(""), .skipped(.noUsage))
    }

    func testMissingBreakdownMarksUnknownTTL() {
        guard case .event(let e) = parse(Fixture.assistant(id: "m", cacheCreate: 700)) else { return XCTFail() }
        XCTAssertEqual(e.cacheWriteUnknownTTLTokens, 700)
    }

    func testDedupeKeyFallbacks() {
        guard case .event(let a) = parse(Fixture.assistant(id: nil, uuid: "U1")) else { return XCTFail() }
        XCTAssertEqual(a.dedupeKey, "u:U1")
        guard case .event(let b) = parse(Fixture.assistant(id: "m9", request: nil)) else { return XCTFail() }
        XCTAssertEqual(b.dedupeKey, "m:m9|r:-")
    }
}

final class IncrementalReaderTests: XCTestCase {
    func collect(_ url: URL, _ cursor: FileCursor?) throws -> ([String], ReadResult) {
        var lines: [String] = []
        let r = try IncrementalJSONLReader.read(path: url.path, cursor: cursor) { lines.append(String(decoding: $0, as: UTF8.self)) }
        return (lines, r)
    }

    func testPartialLineIsDeferredUntilComplete() throws {
        let tmp = TempDir()
        let f = tmp.write("a.jsonl", lines: ["one", "two", "thr"], trailingNewline: false)
        let (l1, r1) = try collect(f, nil)
        XCTAssertEqual(l1, ["one", "two"])
        XCTAssertEqual(r1.cursor.offset, 8)
        tmp.append(f, "ee\nfour\n")
        let (l2, r2) = try collect(f, r1.cursor)
        XCTAssertEqual(l2, ["three", "four"])
        let (l3, _) = try collect(f, r2.cursor)
        XCTAssertEqual(l3, [], "nothing new → nothing re-read")
        XCTAssertFalse(IncrementalJSONLReader.needsRead(path: f.path, cursor: r2.cursor))
    }

    func testTruncationAndRotationRestart() throws {
        let tmp = TempDir()
        let f = tmp.write("b.jsonl", lines: ["aaaa", "bbbb", "cccc"])
        let (_, r1) = try collect(f, nil)
        // Truncate (shorter than cursor) → restart.
        try "x\n".data(using: .utf8)!.write(to: f)
        let (l2, r2) = try collect(f, r1.cursor)
        XCTAssertEqual(l2, ["x"])
        XCTAssertTrue(r2.restarted)
        // Rotation: replace the file with a new inode.
        try FileManager.default.removeItem(at: f)
        tmp.write("b.jsonl", lines: ["new1", "new2", "new3", "new4"])
        let (l3, r3) = try collect(f, r2.cursor)
        XCTAssertEqual(l3.count, 4)
        XCTAssertTrue(r3.restarted)
    }

    func testCRLFAndLargeLines() throws {
        let tmp = TempDir()
        let big = String(repeating: "z", count: 3 * IncrementalJSONLReader.chunkSize)
        let f = tmp.write("c.jsonl", lines: ["a\r", big, "b"])
        let (lines, _) = try collect(f, nil)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0], "a")
        XCTAssertEqual(lines[1].count, big.count)
    }
}

final class ImportEngineTests: XCTestCase {
    func makeEngine(_ tmp: TempDir) throws -> ImportEngine {
        try ImportEngine(paths: tmp.paths())
    }

    func testImportDedupesStreamingChunksAndResumedSessions() throws {
        let tmp = TempDir()
        // Streaming: same message id/request id written once per content block, output grows.
        tmp.write("dot-claude/projects/-Users-dev-alpha/sess-A.jsonl", lines: [
            Fixture.user(),
            Fixture.assistant(id: "msg_1", output: 1, w5: 0, w1h: 500),
            Fixture.assistant(id: "msg_1", output: 250, w5: 0, w1h: 500),
            Fixture.assistant(id: "msg_2", model: "claude-sonnet-5-5", ts: "2026-11-14T11:00:00Z", output: 40, w5: 500, w1h: 0),
            #"{"type":"assistant","message":{"usage":{"input_tokens":"#,
            Fixture.assistant(id: "syn", model: "<synthetic>"),
        ])
        // Resumed session replays msg_1 in a new file; subagent sidechain in a nested folder.
        tmp.write("dot-claude/projects/-Users-dev-alpha/sess-B.jsonl", lines: [
            Fixture.assistant(id: "msg_1", session: "sess-B", output: 250, w5: 0, w1h: 500),
            Fixture.assistant(id: "msg_3", session: "sess-B", model: "claude-haiku-5-5", ts: "2026-11-13T08:00:00Z"),
        ])
        tmp.write("dot-claude/projects/-Users-dev-beta/sess-C/subagents/agent-1.jsonl", lines: [
            Fixture.assistant(id: "msg_4", session: "sess-C", cwd: "/Users/dev/beta", model: "claude-fable-5-2", sidechain: true),
        ])

        let engine = try makeEngine(tmp)
        let report = engine.importNew()
        XCTAssertEqual(report.filesRead, 3)
        XCTAssertEqual(report.malformedLines, 1)
        XCTAssertTrue(report.errors.isEmpty)

        let totals = engine.store.totals(Filter())
        XCTAssertEqual(totals.cost.events, 4, "msg_1 counted once across chunks and the resumed file")
        XCTAssertEqual(totals.tokens.output, 250 + 40 + 100 + 100)

        let models = engine.store.byModel(Filter())
        XCTAssertEqual(Set(models.map(\.id)), ["opus-5-5", "sonnet-5-5", "haiku-5-5", "fable-5-2"])
        let opus = models.first { $0.id == "opus-5-5" }!
        XCTAssertEqual(opus.tokens.output, 250)
        XCTAssertEqual(opus.cost.assumedEvents, 0)
        XCTAssertMoney(opus.cost.estimatedUSD, CostCalculator.cost(of: UsageEvent(
            dedupeKey: "x", sessionId: "", projectPath: "", model: "claude-opus-5-5", timestamp: Date(),
            inputTokens: 10, outputTokens: 250, cacheReadTokens: 1000, cacheWrite1hTokens: 500)).usd)

        // Second pass with nothing new reads nothing.
        let again = engine.importNew()
        XCTAssertEqual(again.filesRead, 0)
        XCTAssertEqual(engine.store.totals(Filter()).cost.events, 4)
    }

    func testIncrementalAppendIsPickedUp() throws {
        let tmp = TempDir()
        let f = tmp.write("dot-claude/projects/p/s.jsonl", lines: [Fixture.assistant(id: "a1")])
        let engine = try makeEngine(tmp)
        engine.importNew()
        XCTAssertEqual(engine.store.stats().events, 1)
        tmp.append(f, Fixture.assistant(id: "a2", ts: "2026-11-14T10:05:00Z") + "\n" + String(Fixture.assistant(id: "a3").prefix(40)))
        let r = engine.importNew(changedPaths: [f.path])
        XCTAssertEqual(r.eventsUpserted, 1, "complete line imported, half-written line deferred")
        tmp.append(f, String(Fixture.assistant(id: "a3").dropFirst(40)) + "\n")
        engine.importNew(changedPaths: [f.path])
        XCTAssertEqual(engine.store.stats().events, 3)
    }

    func testFiltersSeriesAndSessions() throws {
        let tmp = TempDir()
        tmp.write("dot-claude/projects/p/s1.jsonl", lines: [
            Fixture.assistant(id: "1", session: "s1", cwd: "/w/alpha", ts: "2026-11-10T10:00:00Z"),
            Fixture.assistant(id: "2", session: "s1", cwd: "/w/alpha", model: "claude-sonnet-5-5", ts: "2026-11-12T10:00:00Z"),
        ])
        tmp.write("dot-claude/projects/q/s2.jsonl", lines: [
            Fixture.assistant(id: "3", session: "s2", cwd: "/w/beta", ts: "2026-11-14T10:00:00Z"),
        ])
        let engine = try makeEngine(tmp)
        engine.importNew()
        let iso = ISO8601DateFormatter()
        let since = Filter(range: DateRange(start: iso.date(from: "2026-11-11T00:00:00Z")))
        XCTAssertEqual(engine.store.totals(since).cost.events, 2)
        XCTAssertEqual(engine.store.byProject(Filter(modelKey: "opus-5-5")).map(\.title).sorted(), ["alpha", "beta"])
        XCTAssertEqual(engine.store.bySession(Filter(modelKey: "opus-5-5", project: "/w/alpha")).map(\.id), ["s1"])
        let series = engine.store.series(Filter(), bucket: .month, groupByModel: false)
        XCTAssertEqual(series.count, 1)
        XCTAssertEqual(series.first?.tokens.output, 300)
        XCTAssertEqual(engine.store.series(Filter(), bucket: .day).count, 3)
        XCTAssertEqual(engine.store.latestEvent()?.sessionId, "s2")
    }

    func testRetentionAndReimport() throws {
        let tmp = TempDir()
        tmp.write("dot-claude/projects/p/s.jsonl", lines: [
            Fixture.assistant(id: "old", ts: "2020-01-01T00:00:00Z"),
            Fixture.assistant(id: "new", ts: "2026-11-14T00:00:00Z"),
        ])
        let engine = try makeEngine(tmp)
        engine.importNew()
        let iso = ISO8601DateFormatter()
        XCTAssertEqual(engine.applyRetention(days: 30, now: iso.date(from: "2026-11-15T00:00:00Z")!), 1)
        XCTAssertEqual(engine.store.stats().events, 1)
        try engine.reimportAll()
        XCTAssertEqual(engine.store.stats().events, 2)
    }

    func testPricingVersionChangeReprices() throws {
        let tmp = TempDir()
        tmp.write("dot-claude/projects/p/s.jsonl", lines: [Fixture.assistant(id: "1", model: "claude-opus-9")])
        let paths = tmp.paths()
        do {
            let e = try ImportEngine(paths: paths)
            e.importNew()
            XCTAssertEqual(e.store.totals(Filter()).cost.unpricedEvents, 1)
        }
        var catalog = PricingCatalog.bundled
        catalog.version = "test-next"
        catalog.rules.append(PricingRule(key: "opus-9", standard: .standard(input: 1, output: 1, cacheRead: 1), source: "t"))
        let e2 = try ImportEngine(paths: paths, catalog: catalog)
        let t = e2.store.totals(Filter())
        XCTAssertEqual(t.cost.unpricedEvents, 0)
        XCTAssertGreaterThan(t.cost.estimatedUSD, 0)
    }

    func testLargeLogPerformance() throws {
        let tmp = TempDir()
        var lines: [String] = []
        for i in 0..<20_000 {
            lines.append(Fixture.user())
            lines.append(Fixture.assistant(id: "m\(i)", request: "r\(i)", w5: 100, w1h: 400))
        }
        tmp.write("dot-claude/projects/p/big.jsonl", lines: lines)
        let engine = try makeEngine(tmp)
        let start = Date()
        let r = engine.importNew()
        let full = Date().timeIntervalSince(start)
        XCTAssertEqual(r.eventsUpserted, 20_000)
        let start2 = Date()
        let r2 = engine.importNew()
        let noop = Date().timeIntervalSince(start2)
        XCTAssertEqual(r2.filesRead, 0)
        print("PERF full import 40k lines: \(String(format: "%.2f", full))s; reconciliation no-op: \(String(format: "%.4f", noop))s")
        XCTAssertLessThan(noop, 0.5)
    }

    func testClaudeOnlyFilterExcludesGatewayModels() throws {
        let tmp = TempDir()
        tmp.write("dot-claude/projects/p/s.jsonl", lines: [
            Fixture.assistant(id: "c1", model: "claude-opus-5-5", ts: "2026-11-14T10:00:00Z"),
            Fixture.assistant(id: "g1", model: "gemini-3.8-flash", ts: "2026-11-14T11:00:00Z"),
        ])
        let engine = try makeEngine(tmp)
        engine.importNew()
        XCTAssertEqual(engine.store.byModel(Filter()).count, 2)
        XCTAssertEqual(engine.store.byModel(Filter(claudeOnly: true)).map(\.id), ["opus-5-5"])
        XCTAssertEqual(engine.store.latestEvent(claudeOnly: true)?.model, "claude-opus-5-5")
        XCTAssertEqual(engine.store.latestEvent()?.model, "gemini-3.8-flash")
    }
}
