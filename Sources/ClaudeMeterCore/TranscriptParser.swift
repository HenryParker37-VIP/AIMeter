import Foundation

public enum SkipReason: String, Sendable, CaseIterable {
    case noUsage            // user/system/summary lines, tool results…
    case syntheticModel     // "<synthetic>" placeholder messages
    case apiError           // isApiErrorMessage — not billed
    case missingTokenFields // usage object without any token field (incomplete record)
    case missingTimestamp
    case missingModel
}

public enum LineOutcome: Equatable, Sendable {
    case event(UsageEvent)
    case skipped(SkipReason)
    case malformed
}

/// Parses one Claude Code transcript line. Reads only metadata: type, ids, model,
/// usage, timestamp, cwd. Message content is never copied out of the line.
public enum TranscriptLineParser {
    static let usageMarker = Data("\"usage\"".utf8)

    static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func parseDate(_ s: String) -> Date? {
        isoFractional.date(from: s) ?? isoPlain.date(from: s)
    }

    public static func parse(line: Data, sourceFile: String, fallbackSessionId: String, fallbackProject: String) -> LineOutcome {
        // Cheap pre-filter: most lines (user prompts, tool results) carry no usage block.
        guard line.range(of: usageMarker) != nil else { return .skipped(.noUsage) }
        guard let obj = (try? JSONSerialization.jsonObject(with: line, options: [])) as? [String: Any] else {
            return .malformed
        }
        let type = obj["type"] as? String
        guard let message = obj["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any] else {
            return .skipped(.noUsage)
        }
        if let role = message["role"] as? String, role != "assistant" { return .skipped(.noUsage) }
        if let type, type != "assistant" { return .skipped(.noUsage) }
        if (obj["isApiErrorMessage"] as? Bool) == true { return .skipped(.apiError) }

        guard let model = message["model"] as? String, !model.isEmpty else { return .skipped(.missingModel) }
        if model == "<synthetic>" { return .skipped(.syntheticModel) }

        let input = int(usage["input_tokens"])
        let output = int(usage["output_tokens"])
        let cacheRead = int(usage["cache_read_input_tokens"])
        let cacheCreation = int(usage["cache_creation_input_tokens"])
        if input == nil && output == nil && cacheRead == nil && cacheCreation == nil {
            return .skipped(.missingTokenFields)
        }

        var w5 = 0, w1h = 0, wUnknown = cacheCreation ?? 0
        if let breakdown = usage["cache_creation"] as? [String: Any] {
            let a = int(breakdown["ephemeral_5m_input_tokens"]) ?? 0
            let b = int(breakdown["ephemeral_1h_input_tokens"]) ?? 0
            w5 = a; w1h = b
            wUnknown = max(0, (cacheCreation ?? (a + b)) - a - b)
        }

        guard let ts = (obj["timestamp"] as? String).flatMap(parseDate) else { return .skipped(.missingTimestamp) }

        let messageId = message["id"] as? String
        let requestId = obj["requestId"] as? String
        let uuid = obj["uuid"] as? String
        let dedupeKey: String
        if let messageId {
            dedupeKey = "m:\(messageId)|r:\(requestId ?? "-")"
        } else if let uuid {
            dedupeKey = "u:\(uuid)"
        } else {
            dedupeKey = "h:\(stableHash(line))"
        }

        let event = UsageEvent(
            dedupeKey: dedupeKey, messageId: messageId, requestId: requestId,
            sessionId: (obj["sessionId"] as? String) ?? fallbackSessionId,
            projectPath: (obj["cwd"] as? String) ?? fallbackProject,
            model: model, timestamp: ts,
            inputTokens: input ?? 0, outputTokens: output ?? 0, cacheReadTokens: cacheRead ?? 0,
            cacheWrite5mTokens: w5, cacheWrite1hTokens: w1h, cacheWriteUnknownTTLTokens: wUnknown,
            speed: usage["speed"] as? String,
            inferenceGeo: (usage["inference_geo"] as? String) ?? (message["inference_geo"] as? String),
            isSidechain: (obj["isSidechain"] as? Bool) ?? false,
            sourceFile: sourceFile)
        return .event(event)
    }

    static func int(_ any: Any?) -> Int? {
        switch any {
        case let n as Int: return n
        case let n as NSNumber: return n.intValue
        case let d as Double: return Int(d)
        case let s as String: return Int(s)
        default: return nil
        }
    }

    /// FNV-1a, stable across launches (Swift's Hasher is randomly seeded).
    static func stableHash(_ data: Data) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in data { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }
}
