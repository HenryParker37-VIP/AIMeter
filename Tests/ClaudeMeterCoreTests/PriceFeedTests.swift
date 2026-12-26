import XCTest
@testable import ClaudeMeterCore

final class PriceFeedTests: XCTestCase {
    func testRejectsMissingOrIncompleteTables() {
        for feed in PriceFeed.allCases {
            XCTAssertThrowsError(try feed.parse("<html>Access denied</html>"))
            XCTAssertThrowsError(try feed.parse("### Standard pricing data\n| Model | Input | Output |"))
        }
    }

    func testNewModelAndDatedChange() throws {
        let text = """
        | Model | Base input tokens | 5m cache writes | 1h cache writes | Cache hits and refreshes | Output tokens |
        | --- | --- | --- | --- | --- | --- |
        | Claude Opus 5.10 | $6 / MTok | $7.50 / MTok | $12 / MTok | $0.30 / MTok | $30 / MTok |
        | Claude Sonnet 5.6 | $1 / MTok | $1.25 / MTok | $2 / MTok | $0.05 / MTok | $5 / MTok |
        """
        let rules = try PriceFeed.claude.parse(text)
        let now = Date()
        let c = PricingCatalog.bundled.merging(rules, now: now)
        XCTAssertEqual(c.featured.first?.id, "claude-opus-5-10")
        XCTAssertEqual(c.rule(forKey: "sonnet-5-6", at: now)?.standard.input, 1)
        XCTAssertEqual(c.rule(forKey: "sonnet-5-6", at: now.addingTimeInterval(-1))?.standard.input, 2)
        XCTAssertEqual(c.merging(rules, now: now.addingTimeInterval(10)).version, c.version)
        XCTAssertThrowsError(try PriceFeed.claude.parse(text.replacingOccurrences(of: "$6 ", with: "$-6 ")))
    }

    func testStandardRatesOnlyAndCacheFallback() throws {
        let text = """
        Short up to 272,000 input tokens
        ### Standard pricing data
        | Model | Short context input | Short context output | Short context cached input | Short context 30m write | Short context 12h write | Long context input | Long context output | Long context cached input | Long context 30m write | Long context 12h write |
        | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
        | gpt-9-test | $8 | $40 | $0.40 | $10 | $20 | $16 | $60 | $0.80 | $20 | $40 |

        | Model | Input | Output | Cached input |
        | --- | --- | --- | --- |
        | gpt-9-mini | $1 | $2 | $0.1 |

        ### Fast pricing data
        | Model | Input | Output | Cached input |
        | --- | --- | --- | --- |
        | gpt-9-other | $10 | $20 | $1 |
        """
        let rules = try PriceFeed.codex.parse(text)
        XCTAssertEqual(rules.map(\.key), ["gpt-9-mini", "gpt-9-test"])
        XCTAssertEqual(rules.last?.longContext?.output, 60)
        let catalog = PricingCatalog.openAI.merging(rules, now: Date())
        let replay = try JSONDecoder().decode(PricingCatalog.self, from: JSONEncoder().encode(catalog))
        XCTAssertEqual(replay, catalog)
        let e = UsageEvent(dedupeKey: "a", sessionId: "b", projectPath: "", model: "gpt-9-mini", timestamp: Date(),
                           inputTokens: 100, outputTokens: 10, cacheWrite5mTokens: 1)
        XCTAssertEqual(CostCalculator.cost(of: e, catalog: replay).status, .unpriced)
        XCTAssertThrowsError(try PriceFeed.codex.parse(text.replacingOccurrences(of: "$40", with: "$40,000")))
    }

    func testLivePricing() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AI_METER_LIVE_TEST"] == "1")
        for feed in PriceFeed.allCases {
            let rules = try await feed.fetch()
            print("Validated \(feed.rawValue): \(rules.map(\.key))")
            XCTAssertGreaterThanOrEqual(rules.count, 4)
            XCTAssertTrue(rules.contains { $0.longContext != nil })
        }
    }
}
