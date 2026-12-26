import Foundation

/// A model identifier resolved into family/version so that dated or
/// provider-prefixed IDs of the same model are grouped and priced together.
public struct ModelIdentity: Hashable, Sendable, Codable {
    public var rawId: String
    /// e.g. "opus-5-5". nil when the ID is not a recognisable Claude model.
    public var canonicalKey: String?
    public var family: String?
    public var version: String?
    public var displayName: String

    /// Key used to group usage: the canonical key when known, the raw ID otherwise.
    public var groupKey: String { canonicalKey ?? rawId }
}

/// Current Claude lineup, always shown in the Models view (even with zero usage on this Mac).
public enum ClaudeLineup {
    public static let featured: [(key: String, id: String, name: String)] = [
        ("opus-5-6", "claude-opus-5-6", "Claude Opus 5.6"),
        ("fable-5-2", "claude-fable-5-2", "Claude Fable 5.2"),
        ("sonnet-5-6", "claude-sonnet-5-6", "Claude Sonnet 5.6"),
        ("haiku-5-5", "claude-haiku-5-5", "Claude Haiku 5.5"),
    ]
    public static func isClaude(_ raw: String) -> Bool { raw.lowercased().contains("claude") }
}

public enum ModelNormalizer {
    static let knownFamilies: Set<String> = ["opus", "sonnet", "haiku", "fable", "mythos", "instant"]

    public static func identify(_ raw: String) -> ModelIdentity {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var s = trimmed.lowercased()

        // "[1m]" style context suffixes used by Claude Code model aliases.
        if let bracket = s.firstIndex(of: "[") { s = String(s[..<bracket]) }
        // Provider prefixes: "us.anthropic.claude-…", "anthropic/claude-…", "anthropic.claude-…".
        guard let claudeRange = s.range(of: "claude-") ?? s.range(of: "claude_") else {
            return ModelIdentity(rawId: trimmed, canonicalKey: nil, family: nil, version: nil,
                                 displayName: trimmed.isEmpty ? "Unknown model" : trimmed)
        }
        s = String(s[claudeRange.lowerBound...]).replacingOccurrences(of: "_", with: "-")
        // Vertex "@20250805", Bedrock "-v1:0", ":0".
        if let at = s.firstIndex(of: "@") { s = String(s[..<at]) }
        s = s.replacingOccurrences(of: #"-v\d+(:\d+)?$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #":\d+$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "-latest", with: "")

        var tokens = s.split(separator: "-").map(String.init)
        guard tokens.first == "claude" else {
            return ModelIdentity(rawId: trimmed, canonicalKey: nil, family: nil, version: nil, displayName: trimmed)
        }
        tokens.removeFirst()

        var family: String?
        var versionParts: [String] = []
        if let first = tokens.first, first.allSatisfy(\.isNumber) {
            // Legacy style: claude-3-5-sonnet, claude-3-opus
            for t in tokens {
                if t.allSatisfy(\.isNumber) && family == nil { versionParts.append(t) }
                else if family == nil { family = t }
            }
        } else if let first = tokens.first {
            // Current style: claude-opus-5-5, claude-sonnet-4, claude-mythos-preview
            family = first
            for t in tokens.dropFirst() {
                if t.allSatisfy(\.isNumber) && t.count <= 2 { versionParts.append(t) }
                else if versionParts.isEmpty { versionParts.append(t) ; break }
                else { break }
            }
        }

        guard let fam = family, !fam.isEmpty else {
            return ModelIdentity(rawId: trimmed, canonicalKey: nil, family: nil, version: nil, displayName: trimmed)
        }
        let version = versionParts.isEmpty ? nil : versionParts.joined(separator: ".")
        let key = ([fam] + versionParts).joined(separator: "-")
        let famDisplay = fam.prefix(1).uppercased() + fam.dropFirst()
        var display = "Claude \(famDisplay)"
        if let v = version { display += " " + (v.first?.isNumber == true ? v : v.capitalized) }
        return ModelIdentity(rawId: trimmed, canonicalKey: key, family: fam, version: version, displayName: display)
    }

    /// Short label for tight places such as the menu bar ("Opus 5.5").
    public static func shortName(_ raw: String) -> String {
        let id = identify(raw)
        guard let fam = id.family else { return raw }
        let famDisplay = fam.prefix(1).uppercased() + fam.dropFirst()
        return id.version.map { "\(famDisplay) \($0)" } ?? famDisplay
    }
}
