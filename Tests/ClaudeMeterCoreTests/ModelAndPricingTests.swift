import XCTest
@testable import ClaudeMeterCore

final class ModelIdentityTests: XCTestCase {
    func testCurrentStyleIds() {
        let a = ModelNormalizer.identify("claude-opus-5-5")
        XCTAssertEqual(a.canonicalKey, "opus-5-5")
        XCTAssertEqual(a.displayName, "Claude Opus 5.5")
        XCTAssertEqual(ModelNormalizer.identify("claude-sonnet-4-5-20250929").canonicalKey, "sonnet-4-5")
        XCTAssertEqual(ModelNormalizer.identify("claude-opus-4-20250514").canonicalKey, "opus-4")
        XCTAssertEqual(ModelNormalizer.identify("claude-fable-5-2").displayName, "Claude Fable 5.2")
        XCTAssertEqual(ModelNormalizer.identify("claude-haiku-4-5-20251001").canonicalKey, "haiku-4-5")
    }

    func testProviderAndSuffixVariantsGroupTogether() {
        XCTAssertEqual(ModelNormalizer.identify("us.anthropic.claude-opus-4-1-20250805-v1:0").canonicalKey, "opus-4-1")
        XCTAssertEqual(ModelNormalizer.identify("claude-opus-4-1@20250805").canonicalKey, "opus-4-1")
        XCTAssertEqual(ModelNormalizer.identify("claude-opus-5-5[1m]").canonicalKey, "opus-5-5")
        XCTAssertEqual(ModelNormalizer.identify("CLAUDE-SONNET-5-5").canonicalKey, "sonnet-5-5")
    }

    func testLegacyStyle() {
        XCTAssertEqual(ModelNormalizer.identify("claude-3-5-sonnet-20241022").canonicalKey, "sonnet-3-5")
        XCTAssertEqual(ModelNormalizer.identify("claude-3-opus-20240229").canonicalKey, "opus-3")
        XCTAssertEqual(ModelNormalizer.identify("claude-3-5-haiku-20241022").displayName, "Claude Haiku 3.5")
    }

    func testUnknownAndFutureModelsAreNotDropped() {
        let future = ModelNormalizer.identify("claude-nova-7-1")
        XCTAssertEqual(future.canonicalKey, "nova-7-1")
        XCTAssertEqual(future.displayName, "Claude Nova 7.1")
        let preview = ModelNormalizer.identify("claude-mythos-preview")
        XCTAssertEqual(preview.canonicalKey, "mythos-preview")
        let other = ModelNormalizer.identify("gpt-oss-120b")
        XCTAssertNil(other.canonicalKey)
        XCTAssertEqual(other.groupKey, "gpt-oss-120b")
        XCTAssertEqual(ModelNormalizer.shortName("claude-opus-5-5"), "Opus 5.5")
    }
}

final class PricingTests: XCTestCase {
    let ts = Date(timeIntervalSince1970: 1_790_000_000)

    func event(_ model: String, input: Int = 0, output: Int = 0, read: Int = 0, w5: Int = 0, w1h: Int = 0,
               unknown: Int = 0, speed: String? = nil, geo: String? = nil) -> UsageEvent {
        UsageEvent(dedupeKey: UUID().uuidString, sessionId: "s", projectPath: "/p", model: model, timestamp: ts,
                   inputTokens: input, outputTokens: output, cacheReadTokens: read, cacheWrite5mTokens: w5,
                   cacheWrite1hTokens: w1h, cacheWriteUnknownTTLTokens: unknown, speed: speed, inferenceGeo: geo)
    }

    func testDecemberLineupAndRates() {
        for model in ClaudeLineup.featured {
            XCTAssertEqual(ModelNormalizer.identify(model.id).canonicalKey, model.key)
            XCTAssertNotNil(PricingCatalog.bundled.rule(forKey: model.key, at: ts))
        }
        XCTAssertMoney(CostCalculator.cost(of: event("claude-opus-5-6", output: 1000, read: 1000)).usd, 0.0202)
        XCTAssertMoney(CostCalculator.cost(of: event("claude-opus-5-6", output: 1000, speed: "fast")).usd, 0.04)
        XCTAssertMoney(CostCalculator.cost(of: event("claude-sonnet-5-6", input: 1000, w1h: 1000)).usd, 0.006)
    }

    func testAstraLongContextIncludesCachedInput() {
        let short = event("gpt-6.3-astra", input: 2000, output: 1000, read: 270000)
        let long = event("gpt-6.3-astra", input: 2001, output: 1000, read: 270000)
        XCTAssertMoney(CostCalculator.cost(of: short, catalog: .openAI).usd, 0.164)
        XCTAssertMoney(CostCalculator.cost(of: long, catalog: .openAI).usd, 0.308016)
    }

    func testOfficialRatesBundled() {
        let c = PricingCatalog.bundled
        XCTAssertEqual(c.rule(forKey: "opus-5-5", at: ts)?.standard, ModelRates(input: 4, output: 20, cacheWrite5m: 5, cacheWrite1h: 8, cacheRead: 0.20))
        XCTAssertEqual(c.rule(forKey: "sonnet-5-5", at: ts)?.standard, ModelRates(input: 2, output: 10, cacheWrite5m: 2.5, cacheWrite1h: 4, cacheRead: 0.10))
        XCTAssertEqual(c.rule(forKey: "fable-5-2", at: ts)?.standard, ModelRates(input: 8, output: 40, cacheWrite5m: 10, cacheWrite1h: 16, cacheRead: 0.20))
        XCTAssertEqual(c.rule(forKey: "haiku-5-5", at: ts)?.standard, ModelRates(input: 0.10, output: 0.50, cacheWrite5m: 0.125, cacheWrite1h: 0.20, cacheRead: 0.01))
        XCTAssertEqual(c.rule(forKey: "opus-4-1", at: ts)?.standard.output, 75)
    }

    func testCacheTTLPricing() {
        let known = CostCalculator.cost(of: event("claude-opus-5-5", input: 10, output: 100, read: 1000, w5: 200, w1h: 300))
        XCTAssertMoney(known.usd, 0.00564)
        XCTAssertEqual(known.status, .priced)

        let unknown = CostCalculator.cost(of: event("claude-opus-5-5", input: 10, output: 100, read: 1000, unknown: 500))
        XCTAssertMoney(unknown.usd, 0.00474)
        XCTAssertEqual(unknown.status, .assumed, "unknown TTL must be flagged, not silently priced")
    }

    func testHaikuLongContextTierIsPerRequest() {
        let long = CostCalculator.cost(of: event("claude-haiku-5-5", input: 50_000, output: 1_000, read: 60_000))
        XCTAssertMoney(long.usd, 0.0305)
        XCTAssertTrue(long.notes.contains("long-context tier"))
        let short = CostCalculator.cost(of: event("claude-haiku-5-5", input: 50_000, output: 1_000, read: 40_000))
        XCTAssertMoney(short.usd, 0.0059)
    }

    func testFastModeAndResidency() {
        let fast = CostCalculator.cost(of: event("claude-opus-5-5", input: 1000, output: 1000, read: 1000, speed: "fast"))
        XCTAssertMoney(fast.usd, 0.0484)
        XCTAssertEqual(fast.status, .priced)
        let fastUnknown = CostCalculator.cost(of: event("claude-sonnet-5-5", input: 1000, speed: "fast"))
        XCTAssertEqual(fastUnknown.status, .assumed)
        let geo = CostCalculator.cost(of: event("claude-sonnet-5-5", input: 1_000_000, geo: "us"))
        XCTAssertMoney(geo.usd, 2.2)
    }

    func testUnknownModelIsUnpricedNotZeroed() {
        let c = CostCalculator.cost(of: event("claude-mythos-preview", input: 1000, output: 1000))
        XCTAssertEqual(c.status, .unpriced)
        XCTAssertEqual(CostCalculator.cost(of: event("gpt-oss", input: 5)).status, .unpriced)
    }

    func testDatedRulesDoNotRepriceHistory() {
        let cut = Date(timeIntervalSince1970: 1_800_000_000)
        let catalog = PricingCatalog(version: "t", sourceURL: "", retrievedAt: "", rules: [
            PricingRule(key: "opus-9", effectiveUntil: cut, standard: .standard(input: 10, output: 50, cacheRead: 1), source: "old"),
            PricingRule(key: "opus-9", effectiveFrom: cut, standard: .standard(input: 5, output: 25, cacheRead: 0.5), source: "new"),
        ])
        var before = event("claude-opus-9", input: 1_000_000); before.timestamp = cut.addingTimeInterval(-1)
        var after = event("claude-opus-9", input: 1_000_000); after.timestamp = cut
        XCTAssertMoney(CostCalculator.cost(of: before, catalog: catalog).usd, 10)
        XCTAssertMoney(CostCalculator.cost(of: after, catalog: catalog).usd, 5)
    }
}
