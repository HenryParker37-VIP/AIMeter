import Foundation

/// One billable assistant response recorded by Claude Code in a JSONL transcript.
/// Only usage metadata is kept — never message content.
public struct UsageEvent: Equatable, Sendable {
    public var dedupeKey: String
    public var messageId: String?
    public var requestId: String?
    public var sessionId: String
    public var projectPath: String
    public var model: String
    public var timestamp: Date
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWrite5mTokens: Int
    public var cacheWrite1hTokens: Int
    /// Cache-creation tokens whose TTL (5m vs 1h) is not recorded in the transcript.
    public var cacheWriteUnknownTTLTokens: Int
    public var speed: String?
    public var inferenceGeo: String?
    public var isSidechain: Bool
    public var sourceFile: String

    public init(dedupeKey: String, messageId: String? = nil, requestId: String? = nil,
                sessionId: String, projectPath: String, model: String, timestamp: Date,
                inputTokens: Int = 0, outputTokens: Int = 0, cacheReadTokens: Int = 0,
                cacheWrite5mTokens: Int = 0, cacheWrite1hTokens: Int = 0,
                cacheWriteUnknownTTLTokens: Int = 0, speed: String? = nil,
                inferenceGeo: String? = nil, isSidechain: Bool = false, sourceFile: String = "") {
        self.dedupeKey = dedupeKey
        self.messageId = messageId
        self.requestId = requestId
        self.sessionId = sessionId
        self.projectPath = projectPath
        self.model = model
        self.timestamp = timestamp
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWrite5mTokens = cacheWrite5mTokens
        self.cacheWrite1hTokens = cacheWrite1hTokens
        self.cacheWriteUnknownTTLTokens = cacheWriteUnknownTTLTokens
        self.speed = speed
        self.inferenceGeo = inferenceGeo
        self.isSidechain = isSidechain
        self.sourceFile = sourceFile
    }

    public var cacheWriteTokens: Int { cacheWrite5mTokens + cacheWrite1hTokens + cacheWriteUnknownTTLTokens }
    /// Every input-side token the request carried (fresh input + cache reads + cache writes).
    public var promptTokens: Int { inputTokens + cacheReadTokens + cacheWriteTokens }
    public var totalTokens: Int { promptTokens + outputTokens }
}

/// Token totals for any grouping (model, project, session, day…).
public struct TokenTotals: Equatable, Sendable, Codable {
    public var input: Int = 0
    public var output: Int = 0
    public var cacheRead: Int = 0
    public var cacheWrite: Int = 0

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
    }

    public var total: Int { input + output + cacheRead + cacheWrite }
    /// Share of input-side tokens served from cache (0…1). nil when there is no input.
    public var cacheHitRatio: Double? {
        let denom = input + cacheRead + cacheWrite
        return denom > 0 ? Double(cacheRead) / Double(denom) : nil
    }

    public static func + (a: TokenTotals, b: TokenTotals) -> TokenTotals {
        TokenTotals(input: a.input + b.input, output: a.output + b.output,
                    cacheRead: a.cacheRead + b.cacheRead, cacheWrite: a.cacheWrite + b.cacheWrite)
    }
}

/// Estimated API-equivalent cost of a grouping, with honesty flags.
public struct CostSummary: Equatable, Sendable, Codable {
    /// Sum over events whose model had a known price.
    public var estimatedUSD: Double = 0
    /// Events priced with an assumption (e.g. unknown cache TTL priced at 5-minute rate).
    public var assumedEvents: Int = 0
    /// Events whose model is not in the pricing catalog — excluded from `estimatedUSD`.
    public var unpricedEvents: Int = 0
    public var events: Int = 0

    public init(estimatedUSD: Double = 0, assumedEvents: Int = 0, unpricedEvents: Int = 0, events: Int = 0) {
        self.estimatedUSD = estimatedUSD; self.assumedEvents = assumedEvents
        self.unpricedEvents = unpricedEvents; self.events = events
    }

    public var isComplete: Bool { unpricedEvents == 0 }
}
