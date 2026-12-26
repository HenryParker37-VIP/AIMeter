import Foundation

public enum QuotaSeverity: Sendable, Equatable { case normal, warning, critical }

/// What the UI may honestly say about one account quota window.
public enum QuotaState: Equatable, Sendable {
    /// No snapshot has ever contained this window.
    case unavailable
    /// Snapshot is recent enough to trust.
    case current(percent: Double, resetsAt: Date?, capturedAt: Date)
    /// Snapshot exists but is older than the staleness threshold; value shown with its age.
    case stale(percent: Double, resetsAt: Date?, capturedAt: Date)
    /// The official reset time has passed since the last snapshot: the old percentage is void and
    /// the new value is unknown until Claude Code receives its next response.
    case reset(at: Date, capturedAt: Date)

    public var percent: Double? {
        switch self {
        case .current(let p, _, _), .stale(let p, _, _): return p
        default: return nil
        }
    }
    public var resetsAt: Date? {
        switch self {
        case .current(_, let r, _), .stale(_, let r, _): return r
        default: return nil
        }
    }
    public var capturedAt: Date? {
        switch self {
        case .current(_, _, let c), .stale(_, _, let c), .reset(_, let c): return c
        case .unavailable: return nil
        }
    }
    public var isStale: Bool { if case .stale = self { return true }; return false }
}

public struct OtherWindowState: Equatable, Sendable, Identifiable {
    public var window: RateWindow
    public var state: QuotaState
    public var id: String { window.id }
}

public struct QuotaSummary: Equatable, Sendable {
    public var fiveHour: QuotaState
    public var sevenDay: QuotaState
    /// Any other windows Claude Code reported (gateway spend limit, future per-model windows).
    public var others: [OtherWindowState]
    public var latestCapture: Date?
    public var source: String?

    public static let empty = QuotaSummary(fiveHour: .unavailable, sevenDay: .unavailable, others: [], latestCapture: nil, source: nil)
}

public enum QuotaEvaluator {
    public static let defaultStaleAfter: TimeInterval = 15 * 60

    public static func state(window: RateWindow?, capturedAt: Date?, now: Date,
                             staleAfter: TimeInterval = defaultStaleAfter) -> QuotaState {
        guard let w = window, let captured = capturedAt else { return .unavailable }
        if let reset = w.resetsAt, reset <= now { return .reset(at: reset, capturedAt: captured) }
        let pct = min(max(w.usedPercentage, 0), 1000)
        if now.timeIntervalSince(captured) > staleAfter {
            return .stale(percent: pct, resetsAt: w.resetsAt, capturedAt: captured)
        }
        return .current(percent: pct, resetsAt: w.resetsAt, capturedAt: captured)
    }

    /// Rate limits are account-wide, so the newest snapshot carrying a window wins,
    /// regardless of which Claude Code session reported it.
    public static func summarize(_ snapshots: [TelemetrySnapshot], now: Date,
                                 staleAfter: TimeInterval = defaultStaleAfter) -> QuotaSummary {
        let sorted = snapshots.sorted { $0.capturedAt > $1.capturedAt }
        var latest: [String: (RateWindow, Date)] = [:]
        for snap in sorted {
            for w in snap.windows where latest[w.id] == nil { latest[w.id] = (w, snap.capturedAt) }
        }
        func st(_ id: String) -> QuotaState {
            state(window: latest[id]?.0, capturedAt: latest[id]?.1, now: now, staleAfter: staleAfter)
        }
        let others = latest.keys.filter { $0 != "five_hour" && $0 != "seven_day" }.sorted().map { id in
            OtherWindowState(window: latest[id]!.0, state: st(id))
        }
        let latestWithLimits = sorted.first { $0.hasRateLimits }?.capturedAt
        return QuotaSummary(fiveHour: st("five_hour"), sevenDay: st("seven_day"), others: others,
                            latestCapture: latestWithLimits,
                            source: latest.isEmpty ? nil : "Claude Code status line (rate_limits)")
    }

    public static func severity(_ percent: Double, warning: Double = 70, critical: Double = 90) -> QuotaSeverity {
        if percent >= critical { return .critical }
        if percent >= warning { return .warning }
        return .normal
    }
}

/// Decides which usage alerts to fire without repeating them.
public enum AlertPlanner {
    /// Identifies one quota cycle. resets_at can jitter by a few seconds between responses,
    /// so it is bucketed to 10 minutes.
    public static func cycleKey(windowId: String, resetsAt: Date?) -> String {
        guard let r = resetsAt else { return "\(windowId)@none" }
        let bucket = Int((r.timeIntervalSince1970 / 600).rounded())
        return "\(windowId)@\(bucket)"
    }

    /// Returns the highest threshold crossed that has not been announced yet in this cycle.
    public static func thresholdToAnnounce(percent: Double, thresholds: [Int], alreadyAnnounced: Int?) -> Int? {
        let crossed = thresholds.filter { percent >= Double($0) }.max()
        guard let c = crossed else { return nil }
        if let done = alreadyAnnounced, done >= c { return nil }
        return c
    }
}

public enum Formatters {
    public static func countdown(to date: Date, now: Date = Date()) -> String {
        let s = Int(date.timeIntervalSince(now))
        if s <= 0 { return "now" }
        if s < 60 { return "<1m" }
        let d = s / 86_400, h = (s % 86_400) / 3600, m = (s % 3600) / 60
        if d > 0 { return h > 0 ? "\(d)d \(h)h" : "\(d)d" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    public static func age(of date: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(date))
        if s < 10 { return "just now" }
        if s < 60 { return "\(s)s ago" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86_400 { return "\(s / 3600)h \((s % 3600) / 60)m ago" }
        return "\(s / 86_400)d ago"
    }

    public static func tokens(_ n: Int) -> String {
        let d = Double(n)
        switch abs(d) {
        case 1_000_000_000...: return String(format: "%.2fB", d / 1_000_000_000)
        case 1_000_000...: return String(format: "%.2fM", d / 1_000_000)
        case 10_000...: return String(format: "%.0fK", d / 1_000)
        case 1_000...: return String(format: "%.1fK", d / 1_000)
        default: return "\(n)"
        }
    }

    public static func percent(_ p: Double?) -> String {
        guard let p else { return "--" }
        if p > 0 && p < 1 { return "<1%" }
        return "\(Int(p.rounded()))%"
    }

    /// USD by default; optional VND using a user-supplied rate (VND per USD).
    public static func money(_ usd: Double, currency: String = "USD", vndRate: Double? = nil) -> String {
        if currency == "VND", let rate = vndRate, rate > 0 {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.groupingSeparator = "."
            f.maximumFractionDigits = 0
            return (f.string(from: NSNumber(value: (usd * rate).rounded())) ?? "0") + " ₫"
        }
        if usd > 0 && usd < 0.01 { return "<$0.01" }
        return String(format: "$%.2f", usd)
    }
}
