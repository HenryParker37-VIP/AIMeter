import XCTest
@testable import ClaudeMeterCore

/// Fixture lines mirror the real ~/.codex/sessions format observed on this Mac (content stripped).
enum CodexFixture {
    static func meta(session: String = "sess-1", cwd: String = "/Users/dev/proj") -> String {
        #"{"timestamp":"2026-11-06T02:58:02.513Z","ordinal":0,"type":"session_meta","payload":{"session_id":"\#(session)","id":"\#(session)","cwd":"\#(cwd)","cli_version":"0.166.0","model_provider":"openai"}}"#
    }
    static func turn(model: String) -> String {
        #"{"timestamp":"2026-11-06T02:58:04.798Z","ordinal":9,"type":"turn_context","payload":{"turn_id":"t1","cwd":"/Users/dev/proj","model":"\#(model)","effort":"medium"}}"#
    }
    static func usage(resp: String, input: Int, cached: Int, output: Int, ts: String = "2026-11-06T02:58:09.794Z", write: Int = 0) -> String {
        #"{"timestamp":"\#(ts)","ordinal":19,"type":"token_usage_record","payload":{"thread_id":"sess-1","session_id":"sess-1","response_id":"\#(resp)","usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"cache_write_input_tokens":\#(write),"output_tokens":\#(output),"reasoning_output_tokens":0,"total_tokens":\#(input + output)}}}"#
    }
    static func tokenCount(primaryUsed: Double, secondaryUsed: Double, ts: String = "2026-11-06T02:58:09.982Z", limitId: String = "codex",
                           last: (Int, Int, Int)? = nil) -> String {
        let info = last.map { #"{"last_token_usage":{"input_tokens":\#($0.0),"cached_input_tokens":\#($0.1),"cache_write_input_tokens":0,"output_tokens":\#($0.2)}}"# } ?? "null"
        return #"{"timestamp":"\#(ts)","ordinal":22,"type":"event_msg","payload":{"type":"token_count","info":\#(info),"rate_limits":{"limit_id":"\#(limitId)","primary":{"used_percent":\#(primaryUsed),"window_minutes":300,"resets_at":1793951885},"secondary":{"used_percent":\#(secondaryUsed),"window_minutes":10080,"resets_at":1794356616},"credits":{"has_credits":false},"plan_type":"plus"}}}"#
    }
}

final class CodexTests: XCTestCase {
    func makeEngine(_ tmp: TempDir) throws -> CodexImportEngine {
        try CodexImportEngine(paths: CodexPaths(codexHome: tmp.url.appendingPathComponent("codex")),
                              databasePath: tmp.url.appendingPathComponent("codex.sqlite").path)
    }

    func testParsesUsageModelSessionAndQuota() throws {
        let tmp = TempDir()
        tmp.write("codex/sessions/2026/11/06/rollout-a.jsonl", lines: [
            CodexFixture.meta(), CodexFixture.turn(model: "gpt-6.1-sol"),
            #"{"type":"response_item","payload":{"type":"message","content":"SECRET"}}"#,
            CodexFixture.usage(resp: "resp_1", input: 32754, cached: 13056, output: 168),
            CodexFixture.tokenCount(primaryUsed: 0, secondaryUsed: 61),
            CodexFixture.turn(model: "gpt-6.1-terra"),
            CodexFixture.usage(resp: "resp_2", input: 1000, cached: 0, output: 10, ts: "2026-11-06T03:00:00Z"),
            CodexFixture.usage(resp: "resp_2", input: 1000, cached: 0, output: 10, ts: "2026-11-06T03:00:00Z"), // duplicate
        ])
        let e = try makeEngine(tmp)
        let r = e.importNew()
        XCTAssertEqual(r.eventsUpserted, 2)
        let models = e.store.byModel(Filter())
        XCTAssertEqual(Set(models.map(\.id)), ["gpt-6.1-sol", "gpt-6.1-terra"])
        let sol = models.first { $0.id == "gpt-6.1-sol" }!
        XCTAssertEqual(sol.tokens.input, 32754 - 13056, "cached tokens are not double counted")
        XCTAssertEqual(sol.tokens.cacheRead, 13056)
        // $2 fresh input, $0.10 cached, $10 output per 1M
        XCTAssertMoney(sol.cost.estimatedUSD, Double(19698) * 2 / 1e6 + 13056 * 0.10 / 1e6 + 168 * 10 / 1e6)
        XCTAssertEqual(e.store.byProject(Filter()).first?.title, "proj")
        let q = try XCTUnwrap(e.latestQuota)
        XCTAssertEqual(q.primary?.usedPercent, 0)
        XCTAssertEqual(q.secondary?.usedPercent, 61)
        let summary = QuotaEvaluator.summarize([q.asTelemetry()], now: q.capturedAt.addingTimeInterval(60))
        XCTAssertEqual(summary.sevenDay.percent, 61, "used percent stays USED (remaining would be 39)")
        XCTAssertEqual(summary.fiveHour.percent, 0)
    }

    func testIncrementalResumeKeepsModelAndNewestQuotaWins() throws {
        let tmp = TempDir()
        let f = tmp.write("codex/sessions/x.jsonl", lines: [CodexFixture.meta(), CodexFixture.turn(model: "gpt-6-luna"),
                                                            CodexFixture.tokenCount(primaryUsed: 10, secondaryUsed: 20)])
        let e = try makeEngine(tmp)
        e.importNew()
        tmp.append(f, CodexFixture.usage(resp: "r9", input: 100, cached: 0, output: 5) + "\n"
                   + CodexFixture.tokenCount(primaryUsed: 42, secondaryUsed: 68, ts: "2026-11-07T00:00:00Z") + "\n"
                   + CodexFixture.tokenCount(primaryUsed: 99, secondaryUsed: 99, ts: "2026-11-01T00:00:00Z", limitId: "codex") + "\n")
        e.importNew(changedPaths: [f.path])
        XCTAssertEqual(e.store.byModel(Filter()).first?.id, "gpt-6-luna", "model remembered across incremental reads")
        XCTAssertEqual(e.latestQuota?.primary?.usedPercent, 42, "older snapshot does not overwrite newer")
    }

    func testNonCodexLimitIdIgnoredAndLegacyUsageFallback() throws {
        let tmp = TempDir()
        tmp.write("codex/archived_sessions/old.jsonl", lines: [
            CodexFixture.meta(), CodexFixture.turn(model: "gpt-6-sol"),
            CodexFixture.tokenCount(primaryUsed: 5, secondaryUsed: 6, last: (500, 100, 50)),
            CodexFixture.tokenCount(primaryUsed: 77, secondaryUsed: 77, ts: "2026-11-08T00:00:00Z", limitId: "other-model"),
        ])
        let e = try makeEngine(tmp)
        e.importNew()
        XCTAssertEqual(e.latestQuota?.primary?.usedPercent, 5)
        let t = e.store.totals(Filter())
        XCTAssertEqual(t.tokens.input, 400)
        XCTAssertEqual(t.tokens.cacheRead, 100)
        XCTAssertEqual(t.tokens.output, 50)
    }

    func testUnknownGPTModelIsUnpriced() throws {
        let tmp = TempDir()
        tmp.write("codex/sessions/y.jsonl", lines: [CodexFixture.turn(model: "gpt-5.3-codex"), CodexFixture.usage(resp: "z", input: 10, cached: 0, output: 1)])
        let e = try makeEngine(tmp)
        e.importNew()
        XCTAssertEqual(e.store.totals(Filter()).cost.unpricedEvents, 1)
    }

    func testLedgerReadsNewestStateDatabase() throws {
        let tmp = TempDir()
        let home = tmp.url.appendingPathComponent("codex"); try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        for (v, rows) in [(4, [(10, "gpt-6-luna")]), (5, [(100, "gpt-6.1-sol"), (50, "gpt-6.1-sol"), (7, "gpt-6-luna")])] {
            let db = try SQLiteDB(path: home.appendingPathComponent("state_\(v).sqlite").path)
            try db.exec("CREATE TABLE threads(id TEXT, tokens_used INTEGER, updated_at INTEGER, model TEXT, title TEXT)")
            for (i, r) in rows.enumerated() { try db.prepare("INSERT INTO threads VALUES(?,?,?,?,'secret')").bind(["t\(i)", r.0, 1_790_000_000 + i, r.1]).run() }
        }
        let l = try XCTUnwrap(CodexLedger.read(codexHome: home))
        XCTAssertTrue(l.file.hasSuffix("state_5.sqlite"))
        XCTAssertEqual(l.totalTokens, 157)
        XCTAssertEqual(l.threads, 3)
        XCTAssertEqual(l.byModel.first?.model, "gpt-6.1-sol")
        XCTAssertEqual(l.byModel.first?.tokens, 150)
    }

    func testLedgerEstimateUsesLogMixDatedPricesAndReportsUnpriced() throws {
        let tmp = TempDir()
        let home = tmp.url.appendingPathComponent("codex"); try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let db = try SQLiteDB(path: home.appendingPathComponent("state_5.sqlite").path)
        try db.exec("CREATE TABLE threads(id TEXT, tokens_used INTEGER, updated_at INTEGER, model TEXT)")
        let before = 1_784_000_000   // 2026-07-14, before the GPT-5.6 Luna price cut
        let after = 1_790_000_000    // 2026-09-21, after it
        let rows: [(String, Int, Int, String)] = [
            ("a", 1_000_000, after, "gpt-6.1-sol"),
            ("b", 1_000_000, before, "gpt-5.6-luna"),
            ("c", 1_000_000, after, "gpt-5.6-luna"),
            ("d", 500, after, "gpt-5.5"),
        ]
        for r in rows { try db.prepare("INSERT INTO threads VALUES(?,?,?,?)").bind([r.0, r.1, r.2, r.3]).run() }
        let l = try XCTUnwrap(CodexLedger.read(codexHome: home))
        XCTAssertEqual(l.buckets.count, 4)
        // Sol split from logs: 50% fresh input, 40% cached, 10% output. Luna has no logs → all-models split.
        let solMix = TokenTotals(input: 50, output: 10, cacheRead: 40)
        let overall = TokenTotals(input: 10, output: 10, cacheRead: 80)
        let est = CodexLedgerEstimate.compute(ledger: l, logMix: ["gpt-6.1-sol": solMix], overallMix: overall)
        // Sol: 0.5*2 + 0.4*0.10 + 0.1*10 = 2.04 $/M
        // Luna before cut: 0.1*1 + 0.8*0.10 + 0.1*6 = 0.78 ; after: 0.1*0.2 + 0.8*0.02 + 0.1*1.2 = 0.156
        XCTAssertEqual(est.estimatedUSD, 2.04 + 0.78 + 0.156, accuracy: 1e-9)
        XCTAssertEqual(est.pricedTokens, 3_000_000)
        XCTAssertEqual(est.averageMixTokens, 2_000_000)
        XCTAssertEqual(est.unpricedTokens, 500)
        XCTAssertEqual(est.unpricedModels.first?.model, "gpt-5.5")
    }

    func testGPT56SolPromoWindow() {
        let c = PricingCatalog.openAI
        XCTAssertEqual(c.rule(forKey: "gpt-5.6-sol", at: Date(timeIntervalSince1970: 1_784_000_000))?.standard.output, 30)
        XCTAssertEqual(c.rule(forKey: "gpt-5.6-sol", at: Date(timeIntervalSince1970: 1_790_000_000))?.standard.output, 20)
        XCTAssertEqual(c.rule(forKey: "gpt-5.6-sol", at: Date(timeIntervalSince1970: 1_800_000_000))?.standard.output, 30)
    }
}

/// Drives the real client against a fake app-server script that speaks the verified wire format.
final class CodexLiveClientTests: XCTestCase {
    func fakeServer(_ tmp: TempDir, body: String) throws -> String {
        let url = tmp.url.appendingPathComponent("fake-codex")
        try ("#!/bin/sh\n" + body).data(using: .utf8)!.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    func testHandshakeAndParseRealResponseShape() throws {
        let tmp = TempDir()
        let exe = try fakeServer(tmp, body: """
        read l1; echo '{"id":1,"result":{"userAgent":"x"}}'
        read l2; read l3
        echo '{"method":"account/rateLimits/updated","params":{}}'
        echo '{"id":2,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","primary":{"usedPercent":3,"windowDurationMins":300,"resetsAt":1794696271},"secondary":{"usedPercent":87,"windowDurationMins":10080,"resetsAt":1794817072},"planType":"plus"},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":3,"windowDurationMins":300,"resetsAt":1794696271},"secondary":{"usedPercent":87,"windowDurationMins":10080,"resetsAt":1794817072},"planType":"plus"}}}}'
        cat >/dev/null
        """)
        let r = CodexLiveClient.fetch(executable: exe, arguments: [], timeout: 5)
        let snap = try r.get()
        XCTAssertEqual(snap.primary?.usedPercent, 3)
        XCTAssertEqual(snap.secondary?.usedPercent, 87)
        XCTAssertEqual(snap.secondary?.resetsAt, Date(timeIntervalSince1970: 1794817072))
        XCTAssertEqual(snap.planType, "plus")
        let s = QuotaEvaluator.summarize([snap.asTelemetry()], now: Date(timeIntervalSince1970: 1794690000))
        XCTAssertEqual(s.sevenDay.percent, 87)   // 13% remaining
    }

    func testAuthErrorAndTimeout() throws {
        let tmp = TempDir()
        let auth = try fakeServer(tmp, body: """
        read l1; echo '{"id":1,"result":{}}'
        read l2; read l3
        echo '{"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":2}'
        cat >/dev/null
        """)
        XCTAssertEqual(CodexLiveClient.fetch(executable: auth, arguments: [], timeout: 5),
                       .failure(.server(code: -32600, message: "codex account authentication required to read rate limits")))
        let silent = try fakeServer(tmp, body: "cat >/dev/null\n")
        XCTAssertEqual(CodexLiveClient.fetch(executable: silent, arguments: [], timeout: 1), .failure(.timeout))
        XCTAssertEqual(CodexLiveClient.fetch(executable: "/nonexistent/codex"), .failure(.notFound))
    }
}
