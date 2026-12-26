import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Parse only the standard text tables. Other sections reuse the same IDs at different prices.
public enum PriceFeed: String, CaseIterable, Sendable {
    case claude, codex

    public var base: PricingCatalog { self == .claude ? .bundled : .openAI }
    var endpoint: URL { URL(string: base.sourceURL + ".md")! }
    enum Invalid: Error { case table, response }

    public func fetch() async throws -> [PricingRule] {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.host == endpoint.host, http.url?.scheme == "https",
              data.count < 2_000_000, let text = String(data: data, encoding: .utf8) else { throw Invalid.response }
        return try parse(text)
    }

    func parse(_ text: String) throws -> [PricingRule] {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        func table(_ header: String, after index: Int = 0) -> [[String]] {
            guard let start = lines[index...].firstIndex(of: header) else { return [] }
            return lines[start...].dropFirst(2).prefix { $0.hasPrefix("|") }.map {
                $0.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
            }
        }
        func price(_ field: String) throws -> Double {
            guard field.first == "$", let n = Double(field.dropFirst().prefix { $0 != " " }),
                  n.isFinite, n > 0, n <= 10_000 else { throw Invalid.table }
            return n
        }
        var rules = [String: PricingRule]()
        let source = endpoint.absoluteString
        switch self {
        case .codex:
            guard let index = lines.firstIndex(of: "### Standard pricing data"),
                  text.contains("272,000 input tokens") else { throw Invalid.table }
            let header = "| Model | Short context input | Short context output | Short context cached input | Short context 30m write | Short context 12h write | Long context input | Long context output | Long context cached input | Long context 30m write | Long context 12h write |"
            guard lines[index...].dropFirst().first(where: { !$0.isEmpty }) == header else { throw Invalid.table }
            // Zero marks an unavailable write price. Never charge a zero rate for a recorded write.
            func writePrice(_ field: String) throws -> Double { try field == "-" ? 0 : price(field) }
            for row in table(header, after: index) {
                guard row.count == 11 else { throw Invalid.table }
                let key = String(row[0].prefix { $0 != " " })
                guard key.range(of: #"^gpt-[a-z0-9.-]{1,64}$"#, options: .regularExpression) != nil,
                      row[3] != "-", row[8] != "-" else { continue }
                func rates(_ i: Int) throws -> ModelRates {
                    try ModelRates(input: price(row[i]), output: price(row[i+1]), cacheWrite5m: writePrice(row[i+3]),
                                   cacheWrite1h: writePrice(row[i+4]), cacheRead: price(row[i+2]))
                }
                guard rules[key] == nil else { throw Invalid.table }
                rules[key] = try PricingRule(key: key, standard: rates(1), longContextThreshold: 272000,
                                             longContext: rates(6), source: source)
            }
            let simple = "| Model | Input | Output | Cached input |"
            let end = lines[index...].dropFirst().firstIndex(where: { $0.hasPrefix("### ") || $0.hasPrefix("<a ") }) ?? lines.endIndex
            if lines[index..<end].contains(simple) {
                for row in table(simple, after: index) {
                    guard row.count == 4 else { throw Invalid.table }
                    let key = row[0]
                    guard key.range(of: #"^gpt-[a-z0-9.-]{1,64}$"#, options: .regularExpression) != nil,
                          row[3] != "-", rules[key] == nil else { continue }
                    let rates = try ModelRates(input: price(row[1]), output: price(row[2]), cacheWrite5m: 0,
                                               cacheWrite1h: 0, cacheRead: price(row[3]))
                    rules[key] = PricingRule(key: key, standard: rates, source: source)
                }
            }
        case .claude:
            func key(_ name: String) -> String? {
                let label = String(name.prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces)
                guard label.range(of: #"^Claude [A-Za-z]+ [0-9]{1,2}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil else { return nil }
                return label.dropFirst(7).lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ".", with: "-")
            }
            for row in table("| Model | Base input tokens | 5m cache writes | 1h cache writes | Cache hits and refreshes | Output tokens |") {
                guard row.count == 6 else { throw Invalid.table }
                guard let id = key(row[0]), !row[0].contains("retired") else { continue }
                let p = try row.dropFirst().map(price)
                let rates = ModelRates(input: p[0], output: p[4], cacheWrite5m: p[1], cacheWrite1h: p[2], cacheRead: p[3])
                if row[0].contains("for prompts over") {
                    guard row[0].contains("over 100,000 tokens"), rules[id]?.longContextThreshold == 100000 else { throw Invalid.table }
                    rules[id]?.longContext = rates
                } else {
                    guard rules[id] == nil else { throw Invalid.table }
                    let tier = row[0].contains("for prompts up to")
                    if tier && !row[0].contains("up to 100,000 tokens") { throw Invalid.table }
                    rules[id] = PricingRule(key: id, standard: rates, longContextThreshold: tier ? 100000 : nil, source: source)
                }
            }
            for row in table("| Model | Input | Output |") where row.count == 3 {
                guard let id = key(row[0]), rules[id] != nil else { continue }
                rules[id]?.fastInput = try price(row[1])
                rules[id]?.fastOutput = try price(row[2])
            }
        }
        guard (2...500).contains(rules.count), rules.values.allSatisfy({ $0.longContextThreshold == nil || $0.longContext != nil }) else { throw Invalid.table }
        return rules.values.sorted { $0.key < $1.key }
    }
}

extension PricingCatalog {
    /// Existing rates remain in force until a change is observed. First prices also cover imported logs.
    public func merging(_ incoming: [PricingRule], now: Date) -> PricingCatalog {
        var result = self
        for var fresh in incoming {
            if let i = result.rules.firstIndex(where: { $0.key == fresh.key && $0.applies(at: now) }) {
                let previous = result.rules[i]
                if fresh.fastInput == nil { fresh.fastInput = previous.fastInput; fresh.fastOutput = previous.fastOutput }
                if fresh.longContext == nil { fresh.longContext = previous.longContext; fresh.longContextThreshold = previous.longContextThreshold }
                guard previous.standard != fresh.standard || previous.longContext != fresh.longContext ||
                      previous.longContextThreshold != fresh.longContextThreshold || previous.fastInput != fresh.fastInput ||
                      previous.fastOutput != fresh.fastOutput else { continue }
                fresh.effectiveFrom = now
                fresh.effectiveUntil = previous.effectiveUntil
                result.rules[i].effectiveUntil = now
            }
            result.rules.append(fresh)
        }
        let timestamp = ISO8601DateFormatter().string(from: now)
        if result.rules != rules { result.version = (sourceURL.contains("openai") ? "openai-" : "anthropic-") + timestamp }
        result.retrievedAt = timestamp
        return result
    }

    public var featured: [(key: String, id: String, name: String)] {
        ClaudeLineup.featured.map { item in
            let prefix = String(item.key.prefix { $0 != "-" }) + "-"
            let latest = rules.lazy.map(\.key).filter { $0.hasPrefix(prefix) }.max {
                $0.compare($1, options: .numeric) == .orderedAscending
            } ?? item.key
            let id = "claude-" + latest
            return (latest, id, ModelNormalizer.identify(id).displayName)
        }
    }
}
