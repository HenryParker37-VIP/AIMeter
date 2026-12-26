import XCTest
@testable import ClaudeMeterCore

/// Payload shape from code.claude.com/docs/en/statusline (fields as documented).
let docExamplePayload = """
{
  "hook_event_name": "Status",
  "session_id": "abc123",
  "transcript_path": "/Users/dev/.claude/projects/-Users-dev-app/abc123.jsonl",
  "cwd": "/Users/dev/app",
  "model": { "id": "claude-opus-5-5", "display_name": "Opus 5.5" },
  "workspace": { "current_dir": "/Users/dev/app", "project_dir": "/Users/dev/app", "added_dirs": [] },
  "version": "2.1.300",
  "output_style": { "name": "default" },
  "cost": { "total_cost_usd": 0.01234, "total_duration_ms": 45000, "total_api_duration_ms": 2300,
            "total_lines_added": 156, "total_lines_removed": 23 },
  "context_window": { "total_input_tokens": 15500, "total_output_tokens": 1200, "context_window_size": 200000,
    "used_percentage": 8, "remaining_percentage": 92,
    "current_usage": { "input_tokens": 8500, "output_tokens": 1200, "cache_creation_input_tokens": 5000,
                       "cache_read_input_tokens": 2000 } },
  "exceeds_200k_tokens": false,
  "effort": { "level": "high" },
  "rate_limits": {
    "five_hour": { "used_percentage": 23.5, "resets_at": 1738425600 },
    "seven_day": { "used_percentage": 41.2, "resets_at": 1738857600 },
    "spend_limit": { "used_percentage": 62.8, "resets_at": 1740787200, "used_usd": 314.12, "limit_usd": 500, "period": "monthly" }
  }
}
"""

final class TelemetryTests: XCTestCase {
    func testSanitizerReadsDocumentedFields() throws {
        let now = Date(timeIntervalSince1970: 1_738_400_000)
        let s = try XCTUnwrap(TelemetrySanitizer.snapshot(fromStatusLineJSON: Data(docExamplePayload.utf8), now: now))
        XCTAssertEqual(s.sessionId, "abc123")
        XCTAssertEqual(s.modelId, "claude-opus-5-5")
        XCTAssertEqual(s.modelDisplayName, "Opus 5.5")
        XCTAssertEqual(s.claudeCodeVersion, "2.1.300")
        XCTAssertEqual(s.sessionCostUSD, 0.01234)
        XCTAssertEqual(s.contextWindowSize, 200000)
        XCTAssertEqual(s.contextUsedPercentage, 8)
        XCTAssertEqual(s.currentCacheReadTokens, 2000)
        XCTAssertEqual(s.effort, "high")
        XCTAssertEqual(s.window("five_hour")?.usedPercentage, 23.5)
        XCTAssertEqual(s.window("five_hour")?.resetsAt, Date(timeIntervalSince1970: 1738425600))
        XCTAssertEqual(s.window("seven_day")?.usedPercentage, 41.2)
        XCTAssertEqual(s.window("spend_limit")?.usedUSD, 314.12)
        XCTAssertEqual(s.window("spend_limit")?.period, "monthly")
    }

    func testAbsentRateLimitsAndFutureWindows() throws {
        let noLimits = try XCTUnwrap(TelemetrySanitizer.snapshot(fromStatusLineJSON: Data(#"{"session_id":"x","model":{"id":"claude-sonnet-5-5"}}"#.utf8)))
        XCTAssertFalse(noLimits.hasRateLimits)
        XCTAssertTrue(noLimits.windows.isEmpty)
        let future = try XCTUnwrap(TelemetrySanitizer.snapshot(fromStatusLineJSON: Data("""
        {"session_id":"y","rate_limits":{"seven_day":{"used_percentage":10,"resets_at":2000000000},
         "model_scoped":[{"display_name":"Fable","used_percentage":57,"resets_at":2000000000}]}}
        """.utf8)))
        XCTAssertEqual(future.windows.map(\.id).sorted(), ["model_scoped:Fable", "seven_day"])
        XCTAssertNil(TelemetrySanitizer.snapshot(fromStatusLineJSON: Data("garbage".utf8)))
    }

    func testStoreRoundTripAndPrune() throws {
        let tmp = TempDir()
        let store = TelemetryStore(directory: tmp.url.appendingPathComponent("t"))
        var s = try XCTUnwrap(TelemetrySanitizer.snapshot(fromStatusLineJSON: Data(docExamplePayload.utf8), now: Date()))
        try store.write(s)
        s.sessionId = "../../evil/path"
        s.capturedAt = Date().addingTimeInterval(-30 * 86_400)
        try store.write(s)
        XCTAssertEqual(store.loadAll().count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.url.appendingPathComponent("t/______evil_path.json").path))
        store.prune(olderThan: 7 * 86_400)
        XCTAssertEqual(store.loadAll().map(\.sessionId), ["abc123"])
    }
}

final class QuotaTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    func snap(_ session: String, age: TimeInterval, five: Double?, fiveReset: TimeInterval = 3600, week: Double? = nil) -> TelemetrySnapshot {
        var w: [RateWindow] = []
        if let five { w.append(RateWindow(id: "five_hour", label: "", usedPercentage: five, resetsAt: now.addingTimeInterval(fiveReset))) }
        if let week { w.append(RateWindow(id: "seven_day", label: "", usedPercentage: week, resetsAt: now.addingTimeInterval(86_400))) }
        return TelemetrySnapshot(capturedAt: now.addingTimeInterval(-age), sessionId: session, windows: w, hasRateLimits: !w.isEmpty)
    }

    func testNewestSnapshotWinsAcrossSessions() {
        let q = QuotaEvaluator.summarize([snap("a", age: 600, five: 70, week: 20), snap("b", age: 30, five: 72)], now: now)
        XCTAssertEqual(q.fiveHour, .current(percent: 72, resetsAt: now.addingTimeInterval(3600), capturedAt: now.addingTimeInterval(-30)))
        XCTAssertEqual(q.sevenDay.percent, 20, "week only reported by the older snapshot")
        XCTAssertEqual(q.latestCapture, now.addingTimeInterval(-30))
    }

    func testUnavailableIsNeverZero() {
        let q = QuotaEvaluator.summarize([snap("a", age: 5, five: nil)], now: now)
        XCTAssertEqual(q.fiveHour, .unavailable)
        XCTAssertNil(q.fiveHour.percent)
        XCTAssertEqual(Formatters.percent(q.fiveHour.percent), "--")
    }

    func testStaleAndReset() {
        let stale = QuotaEvaluator.summarize([snap("a", age: 3600, five: 50, fiveReset: 600)], now: now)
        XCTAssertTrue(stale.fiveHour.isStale)
        XCTAssertEqual(stale.fiveHour.percent, 50)
        let reset = QuotaEvaluator.summarize([snap("a", age: 4000, five: 99, fiveReset: -10)], now: now)
        XCTAssertEqual(reset.fiveHour, .reset(at: now.addingTimeInterval(-10), capturedAt: now.addingTimeInterval(-4000)))
        XCTAssertNil(reset.fiveHour.percent, "old percentage is void after the official reset time")
    }

    func testSeverityAndFormatting() {
        XCTAssertEqual(QuotaEvaluator.severity(42), .normal)
        XCTAssertEqual(QuotaEvaluator.severity(75), .warning)
        XCTAssertEqual(QuotaEvaluator.severity(95), .critical)
        XCTAssertEqual(Formatters.countdown(to: now.addingTimeInterval(2 * 3600 + 15 * 60 + 5), now: now), "2h 15m")
        XCTAssertEqual(Formatters.countdown(to: now.addingTimeInterval(3 * 86_400 + 4 * 3600 + 1), now: now), "3d 4h")
        XCTAssertEqual(Formatters.countdown(to: now.addingTimeInterval(30), now: now), "<1m")
        XCTAssertEqual(Formatters.countdown(to: now.addingTimeInterval(-5), now: now), "now")
        XCTAssertEqual(Formatters.age(of: now.addingTimeInterval(-125), now: now), "2m ago")
        XCTAssertEqual(Formatters.percent(0.4), "<1%")
        XCTAssertEqual(Formatters.percent(41.6), "42%")
        XCTAssertEqual(Formatters.tokens(1_234_567), "1.23M")
        XCTAssertEqual(Formatters.tokens(950), "950")
        XCTAssertEqual(Formatters.money(12.454), "$12.45")
        XCTAssertEqual(Formatters.money(0.004), "<$0.01")
        XCTAssertEqual(Formatters.money(12.45, currency: "VND", vndRate: 25_000), "311.250 ₫")
        XCTAssertEqual(Formatters.money(12.45, currency: "VND", vndRate: nil), "$12.45", "no rate → stay in USD")
    }

    func testAlertPlannerDoesNotRepeat() {
        XCTAssertEqual(AlertPlanner.thresholdToAnnounce(percent: 76, thresholds: [50, 75, 90], alreadyAnnounced: nil), 75)
        XCTAssertNil(AlertPlanner.thresholdToAnnounce(percent: 80, thresholds: [50, 75, 90], alreadyAnnounced: 75))
        XCTAssertEqual(AlertPlanner.thresholdToAnnounce(percent: 91, thresholds: [50, 75, 90], alreadyAnnounced: 75), 90)
        XCTAssertNil(AlertPlanner.thresholdToAnnounce(percent: 10, thresholds: [50], alreadyAnnounced: nil))
        let r = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(AlertPlanner.cycleKey(windowId: "five_hour", resetsAt: r),
                       AlertPlanner.cycleKey(windowId: "five_hour", resetsAt: r.addingTimeInterval(20)), "jitter tolerated")
    }
}

final class IntegrationTests: XCTestCase {
    func makeHelper(_ tmp: TempDir) -> URL {
        let helper = tmp.url.appendingPathComponent("build/claude-meter-statusline")
        try! FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! "#!/bin/sh\necho helper\n".data(using: .utf8)!.write(to: helper)
        return helper
    }

    func readSettings(_ p: MeterPaths) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: Data(contentsOf: p.claudeSettingsURL))) as! [String: Any]
    }

    func testInstallChainsExistingAndUninstallRestoresExactly() throws {
        let tmp = TempDir()
        let p = tmp.paths()
        let original = #"{"model":"opus","permissions":{"allow":["Bash(ls:*)"]},"statusLine":{"type":"command","command":"~/.claude/my-line.sh","padding":2}}"#
        try FileManager.default.createDirectory(at: p.claudeSettingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try original.data(using: .utf8)!.write(to: p.claudeSettingsURL)
        let integ = StatusLineIntegration(paths: p)
        XCTAssertEqual(integ.status(), .notInstalled(existingCommand: "~/.claude/my-line.sh"))

        try integ.install(helperSource: makeHelper(tmp))
        let s = readSettings(p)
        let line = s["statusLine"] as! [String: Any]
        XCTAssertTrue((line["command"] as! String).contains("claude-meter-statusline"))
        XCTAssertEqual(line["padding"] as? Int, 2, "user padding preserved")
        XCTAssertEqual(s["model"] as? String, "opus", "unrelated keys untouched")
        XCTAssertNotNil(s["permissions"])
        XCTAssertEqual(integ.status(), .installed(chainedCommand: "~/.claude/my-line.sh"))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: p.helperInstallURL.path))
        let state = try XCTUnwrap(IntegrationState.load(from: p.integrationStateURL))
        let backup = try XCTUnwrap(state.backupPath)
        XCTAssertEqual(try String(contentsOfFile: backup, encoding: .utf8), original, "byte-exact backup")

        // Installing twice is a no-op.
        try integ.install(helperSource: makeHelper(tmp))
        XCTAssertEqual(IntegrationState.load(from: p.integrationStateURL)?.originalCommand, "~/.claude/my-line.sh")

        XCTAssertEqual(try integ.uninstall(), .restored)
        let restored = readSettings(p)["statusLine"] as! [String: Any]
        XCTAssertEqual(restored["command"] as? String, "~/.claude/my-line.sh")
        XCTAssertEqual(restored["padding"] as? Int, 2)
        XCTAssertEqual(integ.status(), .notInstalled(existingCommand: "~/.claude/my-line.sh"))
    }

    func testInstallWithoutSettingsAndUninstallRemovesOnlyOurs() throws {
        let tmp = TempDir()
        let p = tmp.paths()
        let integ = StatusLineIntegration(paths: p)
        try integ.install(helperSource: makeHelper(tmp))
        XCTAssertNotNil(readSettings(p)["statusLine"])
        XCTAssertEqual(try integ.uninstall(), .removedOurs)
        XCTAssertNil(readSettings(p)["statusLine"])
    }

    func testUserChangeAfterInstallIsLeftAlone() throws {
        let tmp = TempDir()
        let p = tmp.paths()
        let integ = StatusLineIntegration(paths: p)
        try integ.install(helperSource: makeHelper(tmp))
        var s = readSettings(p)
        s["statusLine"] = ["type": "command", "command": "my-new-line"]
        try JSONSerialization.data(withJSONObject: s).write(to: p.claudeSettingsURL)
        XCTAssertEqual(integ.status(), .modifiedByUser(currentCommand: "my-new-line"))
        XCTAssertEqual(try integ.uninstall(), .leftUserChangeAlone)
        XCTAssertEqual((readSettings(p)["statusLine"] as? [String: Any])?["command"] as? String, "my-new-line")
    }

    func testRefusesToTouchInvalidSettings() throws {
        let tmp = TempDir()
        let p = tmp.paths()
        try FileManager.default.createDirectory(at: p.claudeSettingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "[1,2,3]".data(using: .utf8)!.write(to: p.claudeSettingsURL)
        XCTAssertThrowsError(try StatusLineIntegration(paths: p).install(helperSource: makeHelper(tmp)))
        XCTAssertEqual(try String(contentsOf: p.claudeSettingsURL, encoding: .utf8), "[1,2,3]")
    }
}

/// Runs the real compiled helper binary end to end.
final class StatusLineHelperTests: XCTestCase {
    func helperURL() throws -> URL {
        // Tests run from .build/<config>/; the helper executable is built alongside.
        #if os(macOS)
        let base = Bundle(for: StatusLineHelperTests.self).bundleURL.deletingLastPathComponent()
        #else
        let base = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        #endif
        let candidates = [base.appendingPathComponent("claude-meter-statusline")]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c.path) { return c }
        throw XCTSkip("helper binary not built next to tests")
    }

    func run(_ helper: URL, home: URL, stdin: String) throws -> String {
        let p = Process()
        p.executableURL = helper
        var env = ProcessInfo.processInfo.environment
        env["CLAUDE_METER_HOME"] = home.path
        p.environment = env
        let i = Pipe(), o = Pipe()
        p.standardInput = i; p.standardOutput = o
        try p.run()
        i.fileHandleForWriting.write(Data(stdin.utf8)); try i.fileHandleForWriting.close()
        let out = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: out, as: UTF8.self)
    }

    func testHelperWritesSnapshotAndPrintsDefaultLine() throws {
        let helper = try helperURL()
        let tmp = TempDir()
        let start = Date()
        let out = try run(helper, home: tmp.url, stdin: docExamplePayload)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(out.trimmingCharacters(in: .whitespacesAndNewlines), "Opus 5.5 · ctx 8% · 5h 24% · 7d 41%")
        let snaps = TelemetryStore(directory: tmp.url.appendingPathComponent("telemetry/sessions")).loadAll()
        XCTAssertEqual(snaps.first?.window("five_hour")?.usedPercentage, 23.5)
        print("PERF helper round trip: \(String(format: "%.3f", elapsed))s")
    }

    func testHelperChainsUserCommand() throws {
        let helper = try helperURL()
        let tmp = TempDir()
        let state = IntegrationState(installedAt: Date(), settingsPath: "", ourCommand: "x",
                                     originalStatusLineJSON: #"{"type":"command","command":"cat | wc -c | tr -d ' '"}"#)
        try state.save(to: tmp.url.appendingPathComponent("statusline-integration.json"))
        let out = try run(helper, home: tmp.url, stdin: docExamplePayload)
        XCTAssertEqual(out.trimmingCharacters(in: .whitespacesAndNewlines), "\(docExamplePayload.utf8.count)",
                       "user's command receives the identical stdin")
        XCTAssertEqual(TelemetryStore(directory: tmp.url.appendingPathComponent("telemetry/sessions")).loadAll().count, 1)
    }
}

final class ClaudeUsagePageTests: XCTestCase {
    // Text as rendered on claude.ai/settings/usage (screenshot 2026-11-15).
    let page = """
    Your usage
    Pro
    On track. You should reach tomorrow's reset with room to spare.
    Current session
    Resets at 3:00 AM
    93% used
    This week
    Resets Monday 9:00 PM
    25% used
    Fable
    Up to 50% of your weekly limit
    Resets Monday 9:00 PM
    3% used
    """

    func testBareUsageWithPromotionalBadges() throws {
        let windows = ClaudeUsagePageParser.parse("""
        Your usage
        Current session
        2x
        Resets at 6:30 PM
        2x usage until Jan 3
        Now: 4 hr 14 min of 5 hr
        19%
        This week
        Up to 2x
        ▸
        Resets Monday 9:00 PM
        Now: day 5 of 7
        45%
        Usage credits
        20%
        """)
        XCTAssertEqual(windows.map(\.title), ["Current session", "This week"])
        XCTAssertEqual(windows.map(\.usedPercent), [19, 45])
        XCTAssertTrue(windows.allSatisfy { $0.resetsAt != nil })
    }

    func testParsesSessionWeekAndFable() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let now = ISO8601DateFormatter().date(from: "2026-11-14T18:43:00Z")!  // Sun 01:43 local
        let w = ClaudeUsagePageParser.parse(page, now: now, calendar: cal)
        XCTAssertEqual(w.map(\.title), ["Current session", "This week", "Fable"])
        XCTAssertEqual(w.map(\.usedPercent), [93, 25, 3])
        let f = ISO8601DateFormatter(); f.timeZone = cal.timeZone
        XCTAssertEqual(w[0].resetsAt, ISO8601DateFormatter().date(from: "2026-11-14T20:00:00Z"), "3:00 AM local today")
        XCTAssertEqual(w[1].resetsAt, ISO8601DateFormatter().date(from: "2026-11-16T14:00:00Z"), "Monday 9 PM local")
        let snap = try XCTUnwrap(ClaudeUsagePageParser.snapshot(from: w, now: now))
        let q = QuotaEvaluator.summarize([snap], now: now)
        XCTAssertEqual(q.fiveHour.percent, 93)
        XCTAssertEqual(q.sevenDay.percent, 25)
        XCTAssertEqual(q.others.first?.window.label, "Weekly · Fable")
        XCTAssertEqual(q.others.first?.state.percent, 3)
    }

    func testParsesInlineTitlesAndUsedFirstVariants() {
        let now = ISO8601DateFormatter().date(from: "2026-12-18T07:00:00Z")!
        let w = ClaudeUsagePageParser.parse("""
        Plan usage limits
        Current session 41% used · Resets in 2 hr 10 min
        Weekly limits
        All models
        Resets Monday 9:00 PM
        Used 63%
        You've used 63% of your weekly limit across all models this week so far, keep going.
        """, now: now)
        XCTAssertEqual(w.map(\.title), ["Current session", "All models"])
        XCTAssertEqual(w.map(\.usedPercent), [41, 63])
        XCTAssertNotNil(w[0].resetsAt)
    }

    func testSignedOutDetection() {
        XCTAssertTrue(ClaudeUsagePageParser.looksSignedOut(text: "Loading...", path: "/logout"))
        XCTAssertTrue(ClaudeUsagePageParser.looksSignedOut(text: "", path: "/login"))
        XCTAssertTrue(ClaudeUsagePageParser.looksSignedOut(text: "Continue with Google\nContinue with email", path: "/"))
        XCTAssertFalse(ClaudeUsagePageParser.looksSignedOut(text: page, path: "/settings/usage"))
    }

    func testLoggedOutOrChangedPageGivesNothing() {
        XCTAssertTrue(ClaudeUsagePageParser.parse("Log in\nContinue with Google").isEmpty)
        XCTAssertNil(ClaudeUsagePageParser.snapshot(from: [], now: Date()))
    }
}
