import Foundation

/// USD per million tokens.
public struct ModelRates: Codable, Equatable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double
    public var cacheRead: Double

    public init(input: Double, output: Double, cacheWrite5m: Double, cacheWrite1h: Double, cacheRead: Double) {
        self.input = input; self.output = output
        self.cacheWrite5m = cacheWrite5m; self.cacheWrite1h = cacheWrite1h; self.cacheRead = cacheRead
    }

    /// Standard prompt-caching multipliers: 5m write 1.25x, 1h write 2x input.
    public static func standard(input: Double, output: Double, cacheRead: Double) -> ModelRates {
        ModelRates(input: input, output: output, cacheWrite5m: input * 1.25, cacheWrite1h: input * 2, cacheRead: cacheRead)
    }

    func scaled(_ f: Double) -> ModelRates {
        ModelRates(input: input * f, output: output * f, cacheWrite5m: cacheWrite5m * f,
                   cacheWrite1h: cacheWrite1h * f, cacheRead: cacheRead * f)
    }
}

public struct PricingRule: Codable, Equatable, Sendable {
    public var key: String
    public var effectiveFrom: Date?
    public var effectiveUntil: Date?
    public var standard: ModelRates
    /// Per-request tier: when prompt tokens (input + cache) exceed the threshold, every category uses `longContext`.
    public var longContextThreshold: Int?
    public var longContext: ModelRates?
    /// Fast-mode input/output price; cache prices derive from it with the model's multipliers.
    public var fastInput: Double?
    public var fastOutput: Double?
    public var source: String

    public init(key: String, effectiveFrom: Date? = nil, effectiveUntil: Date? = nil, standard: ModelRates,
                longContextThreshold: Int? = nil, longContext: ModelRates? = nil,
                fastInput: Double? = nil, fastOutput: Double? = nil, source: String) {
        self.key = key; self.effectiveFrom = effectiveFrom; self.effectiveUntil = effectiveUntil
        self.standard = standard; self.longContextThreshold = longContextThreshold; self.longContext = longContext
        self.fastInput = fastInput; self.fastOutput = fastOutput; self.source = source
    }

    func applies(at date: Date) -> Bool {
        if let from = effectiveFrom, date < from { return false }
        if let until = effectiveUntil, date >= until { return false }
        return true
    }
}

public struct PricingCatalog: Codable, Equatable, Sendable {
    public var version: String
    public var sourceURL: String
    public var retrievedAt: String
    public var rules: [PricingRule]

    public func rule(forKey key: String, at date: Date) -> PricingRule? {
        rules.first { $0.key == key && $0.applies(at: date) }
    }

    /// Pricing bundled with this build. Verified against the official page on the date below.
    /// Rules carry effective dates so historical usage is never re-priced with a later price list
    /// once a dated rule is added.
    public static let bundled: PricingCatalog = {
        let official = "platform.claude.com/docs/en/about-claude/pricing (retrieved 2026-12-26)"
        let historical = "Historical list price (model retired; not on the current pricing page)"
        func r(_ key: String, _ i: Double, _ o: Double, read: Double, src: String = official,
               fast: (Double, Double)? = nil, long: (Int, ModelRates)? = nil) -> PricingRule {
            PricingRule(key: key, standard: .standard(input: i, output: o, cacheRead: read),
                        longContextThreshold: long?.0, longContext: long?.1,
                        fastInput: fast?.0, fastOutput: fast?.1, source: src)
        }
        let haiku55Long = ModelRates(input: 0.50, output: 2.50, cacheWrite5m: 0.625, cacheWrite1h: 1.0, cacheRead: 0.05)
        // Sonnet 4 / 4.5 with the 1M beta charged a premium above 200k prompt tokens.
        let sonnet4Long = ModelRates(input: 6, output: 22.5, cacheWrite5m: 7.5, cacheWrite1h: 12, cacheRead: 0.6)
        let rules: [PricingRule] = [
            r("fable-5-2", 8, 40, read: 0.20, fast: (16, 80)),
            r("mythos-5-2", 8, 40, read: 0.20, fast: (16, 80)),
            r("opus-5-6", 4, 20, read: 0.20, fast: (8, 40)),
            r("sonnet-5-6", 2, 10, read: 0.10),
            r("opus-5-5", 4, 20, read: 0.20, fast: (8, 40)),
            r("sonnet-5-5", 2, 10, read: 0.10),
            r("haiku-5-5", 0.10, 0.50, read: 0.01, long: (100_000, haiku55Long)),
            r("fable-5-1", 10, 50, read: 0.25),
            r("mythos-5-1", 10, 50, read: 0.25),
            r("fable-5", 10, 50, read: 1.0),
            r("mythos-5", 10, 50, read: 1.0),
            r("opus-5", 5, 25, read: 0.50, fast: (10, 50)),
            r("opus-4-8", 5, 25, read: 0.50, fast: (10, 50)),
            r("opus-4-7", 5, 25, read: 0.50),
            r("opus-4-6", 5, 25, read: 0.50),
            r("opus-4-5", 5, 25, read: 0.50),
            r("opus-4-1", 15, 75, read: 1.50),
            r("opus-4", 15, 75, read: 1.50),
            r("sonnet-5", 2, 10, read: 0.20),
            r("sonnet-4-6", 3, 15, read: 0.30),
            r("sonnet-4-5", 3, 15, read: 0.30, long: (200_000, sonnet4Long)),
            r("sonnet-4", 3, 15, read: 0.30, long: (200_000, sonnet4Long)),
            r("haiku-4-5", 1, 5, read: 0.10),
            r("sonnet-3-7", 3, 15, read: 0.30, src: historical),
            r("sonnet-3-5", 3, 15, read: 0.30, src: historical),
            r("haiku-3-5", 0.80, 4, read: 0.08, src: historical),
            r("opus-3", 15, 75, read: 1.50, src: historical),
            r("haiku-3", 0.25, 1.25, read: 0.03, src: historical),
        ]
        return PricingCatalog(version: "anthropic-list-2026-12-26",
                              sourceURL: "https://platform.claude.com/docs/en/about-claude/pricing",
                              retrievedAt: "2026-12-26", rules: rules)
    }()
}

extension PricingCatalog {
    /// OpenAI Standard-tier text prices for Codex models. Cache-write slots hold the
    /// 30-minute (cacheWrite5m) and 12-hour (cacheWrite1h) write prices.
    public static let openAI: PricingCatalog = {
        let official = "developers.openai.com/docs/pricing (retrieved 2026-11-15)"
        func r(_ key: String, _ i: Double, _ cached: Double, _ w30: Double, _ w12: Double, _ o: Double, src: String = official) -> PricingRule {
            PricingRule(key: key, standard: ModelRates(input: i, output: o, cacheWrite5m: w30, cacheWrite1h: w12, cacheRead: cached), source: src)
        }
        func current(_ key: String, _ input: Double, _ cached: Double, _ output: Double) -> PricingRule {
            PricingRule(key: key, standard: .standard(input: input, output: output, cacheRead: cached),
                        longContextThreshold: 272_000,
                        longContext: .standard(input: input * 2, output: output * 1.5, cacheRead: cached * 2),
                        source: "developers.openai.com/api/docs/pricing (retrieved 2026-12-26)")
        }
        // GPT-5.6 family (dated: OpenAI cut Luna/Terra on 2026-07-30; Sol promo price through 2026-11-30).
        // Cache-write slots use the 1.25x / 2.5x input pattern of the GPT-6 rows (Codex logs report no cache writes).
        func day(_ s: String) -> Date { ISO8601DateFormatter().date(from: s + "T00:00:00Z")! }
        func g(_ key: String, _ i: Double, _ cached: Double, _ o: Double, from: Date? = nil, until: Date? = nil, src: String) -> PricingRule {
            PricingRule(key: key, effectiveFrom: from, effectiveUntil: until,
                        standard: ModelRates(input: i, output: o, cacheWrite5m: i * 1.25, cacheWrite1h: i * 2.5, cacheRead: cached), source: src)
        }
        let cut = day("2026-07-30"), promoFrom = day("2026-08-21"), promoUntil = day("2026-12-01")
        let blog = "openai.com/blog/advancing-the-price-performance-frontier-with-gpt-5-6 + developers.openai.com/api/docs/models/gpt-5.6-luna (retrieved 2026-11-21)"
        let launch = "launch price per OpenAI/press 2026-07 (cached input assumed 10% of input)"
        let gpt56: [PricingRule] = [
            g("gpt-5.6-luna", 1.00, 0.10, 6, until: cut, src: launch),
            g("gpt-5.6-luna", 0.20, 0.02, 1.20, from: cut, src: blog),
            g("gpt-5.6-terra", 2.50, 0.25, 15, until: cut, src: launch),
            g("gpt-5.6-terra", 2.00, 0.20, 12, from: cut, src: blog),
            g("gpt-5.6-sol", 5, 0.50, 30, until: promoFrom, src: blog + " (cached assumed 10% of input)"),
            g("gpt-5.6-sol", 4, 0.40, 20, from: promoFrom, until: promoUntil, src: "developers.openai.com/api/docs/pricing — Sol promotional price (retrieved 2026-11-21)"),
            g("gpt-5.6-sol", 5, 0.50, 30, from: promoUntil, src: blog + " (cached assumed 10% of input)"),
        ]
        return PricingCatalog(version: "openai-list-2026-12-26", sourceURL: "https://developers.openai.com/api/docs/pricing",
                              retrievedAt: "2026-12-26", rules: gpt56 + [
            current("gpt-6.3-astra", 8, 0.40, 40),
            r("gpt-6.2-astra", 8, 0.40, 10, 20, 40, src: "developers.openai.com/api/docs/pricing (retrieved 2026-11-21)"),
            current("gpt-6.2-sol", 2, 0.10, 10),
            r("gpt-6-astra", 10, 1.00, 12.50, 25, 50),
            r("gpt-6.1-sol", 2, 0.10, 2.50, 5, 10),
            current("gpt-6.1-terra", 1, 0.05, 5),
            current("gpt-6-luna", 0.10, 0.01, 0.50),
            // GPT-6 Sol: OpenAI Help Center table (input $2, cached $0.20, output $10); cache-write price not published there.
            r("gpt-6-sol", 2, 0.20, 2.50, 5, 10, src: "help.openai.com/en/articles/20001415 (cache-write assumed = 6.1 Sol)"),
        ])
    }()
}

public enum CostStatus: Int, Sendable, Codable {
    /// Priced from a catalog rule with every input known.
    case priced = 0
    /// Priced, but with an assumption (e.g. cache TTL unknown → 5-minute write price).
    case assumed = 1
    /// No price for this model — excluded from totals and reported as incomplete.
    case unpriced = 2
}

public struct EventCost: Equatable, Sendable {
    public var usd: Double
    public var status: CostStatus
    public var notes: [String]
}

public enum CostCalculator {
    public static func cost(of e: UsageEvent, catalog: PricingCatalog = .bundled) -> EventCost {
        let identity = ModelNormalizer.identify(e.model)
        let key = identity.canonicalKey ?? e.model.lowercased()
        guard let rule = catalog.rule(forKey: key, at: e.timestamp) else {
            return EventCost(usd: 0, status: .unpriced, notes: ["No price for model \(e.model)"])
        }
        var notes: [String] = []
        var status: CostStatus = .priced

        var rates = rule.standard
        if let threshold = rule.longContextThreshold, let long = rule.longContext, e.promptTokens > threshold {
            rates = long
            notes.append("long-context tier")
        }
        if (rates.cacheWrite5m == 0 && (e.cacheWrite5mTokens > 0 || e.cacheWriteUnknownTTLTokens > 0)) ||
            (rates.cacheWrite1h == 0 && e.cacheWrite1hTokens > 0) {
            return EventCost(usd: 0, status: .unpriced, notes: ["Cache write price unavailable"])
        }
        if e.speed?.lowercased() == "fast" {
            if let fi = rule.fastInput, let fo = rule.fastOutput {
                let readMultiplier = rule.standard.input > 0 ? rule.standard.cacheRead / rule.standard.input : 0.1
                rates = ModelRates(input: fi, output: fo, cacheWrite5m: fi * 1.25, cacheWrite1h: fi * 2, cacheRead: fi * readMultiplier)
                notes.append("fast mode")
            } else {
                status = .assumed
                notes.append("fast mode price unknown; standard price used")
            }
        }
        if e.inferenceGeo?.lowercased() == "us" {
            rates = rates.scaled(1.1)
            notes.append("US data residency 1.1x")
        }
        if e.cacheWriteUnknownTTLTokens > 0 {
            status = .assumed
            notes.append("cache TTL unknown; 5-minute write price used")
        }
        let m = 1_000_000.0
        let usd = Double(e.inputTokens) / m * rates.input
            + Double(e.outputTokens) / m * rates.output
            + Double(e.cacheReadTokens) / m * rates.cacheRead
            + Double(e.cacheWrite5mTokens + e.cacheWriteUnknownTTLTokens) / m * rates.cacheWrite5m
            + Double(e.cacheWrite1hTokens) / m * rates.cacheWrite1h
        return EventCost(usd: usd, status: status, notes: notes)
    }
}
