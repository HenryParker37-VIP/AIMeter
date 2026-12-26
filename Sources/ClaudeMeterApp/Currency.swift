import SwiftUI
import Foundation
import ClaudeMeterCore

// MARK: - USD → VND exchange rate (automatic, online)

/// Fetches the public USD→VND reference rate. Only the rate is requested; no usage data leaves the Mac.
/// Primary: open.er-api.com (daily). Fallback: jsDelivr-hosted currency-api. Refreshed every 6 h.
@MainActor
final class FXRate: ObservableObject {
    static let shared = FXRate()
    @Published private(set) var lastError: String?
    @Published private(set) var isFetching = false
    private var timer: Timer?
    static let maxAge: TimeInterval = 6 * 3600

    func start() {
        refreshIfStale()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { _ in
            Task { @MainActor in FXRate.shared.refreshIfStale() }
        }
        timer?.tolerance = 120
    }

    func refreshIfStale() {
        guard Prefs.d.string(forKey: Prefs.vndRateMode) != "manual" else { return }
        let at = Prefs.d.double(forKey: Prefs.vndAutoRateAt)
        if at > 0, Date().timeIntervalSince1970 - at < Self.maxAge, Prefs.d.double(forKey: Prefs.vndAutoRate) > 0 { return }
        refresh()
    }

    func refresh() {
        guard !isFetching else { return }
        isFetching = true
        Task {
            let result = await Self.fetch()
            self.isFetching = false
            switch result {
            case .success(let quote):
                Prefs.d.set(quote.rate, forKey: Prefs.vndAutoRate)
                Prefs.d.set(Date().timeIntervalSince1970, forKey: Prefs.vndAutoRateAt)
                Prefs.d.set(quote.source, forKey: Prefs.vndAutoSource)
                self.lastError = nil
            case .failure(let e):
                self.lastError = e.message
            }
        }
    }

    struct Quote: Sendable { var rate: Double; var source: String }
    struct FetchError: Error, Sendable { var message: String }

    nonisolated static func fetch() async -> Result<Quote, FetchError> {
        var problems: [String] = []
        let sources: [(name: String, url: String, path: [String])] = [
            ("open.er-api.com", "https://open.er-api.com/v6/latest/USD", ["rates", "VND"]),
            ("currency-api (jsDelivr)", "https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies/usd.json", ["usd", "vnd"]),
        ]
        for s in sources {
            do {
                let rate = try await get(s.url, path: s.path)
                return .success(Quote(rate: rate, source: s.name))
            } catch {
                problems.append("\(s.name): \((error as? FetchError)?.message ?? error.localizedDescription)")
            }
        }
        return .failure(FetchError(message: "Could not fetch USD→VND rate. " + problems.joined(separator: " · ")))
    }

    nonisolated private static func get(_ urlString: String, path: [String]) async throws -> Double {
        guard let url = URL(string: urlString) else { throw FetchError(message: "bad URL") }
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw FetchError(message: "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        var node: Any? = try JSONSerialization.jsonObject(with: data)
        for key in path { node = (node as? [String: Any])?[key] }
        guard let rate = (node as? NSNumber)?.doubleValue else { throw FetchError(message: "rate missing in response") }
        guard rate > 5_000, rate < 200_000 else { throw FetchError(message: "implausible rate \(rate)") }
        return rate
    }
}

// MARK: - Money text with hover conversion

/// Shows an amount in the display currency. While the pointer is over it, the text switches to the
/// other currency (USD → VND, or VND → USD) and a tooltip shows the rate and its source.
struct MoneyText: View {
    let usd: Double
    var prefix: String = ""
    var suffix: String = ""
    /// Extra lines appended to the tooltip (e.g. how an estimate was made).
    var extraHelp: String? = nil

    @AppStorage(Prefs.currency) private var currency = "USD"
    // Observed so the view refreshes when a rate arrives or settings change.
    @AppStorage(Prefs.vndRate) private var manualRate = 0.0
    @AppStorage(Prefs.vndAutoRate) private var autoRate = 0.0
    @AppStorage(Prefs.vndRateMode) private var rateMode = "auto"
    @State private var hovering = false

    private var rate: Double? { _ = (manualRate, autoRate, rateMode); return Prefs.vndRateValue }
    private var primary: String { Formatters.money(usd, currency: currency, vndRate: rate) }
    /// The other currency, or nil when no rate is known.
    private var alternate: String? {
        guard let r = rate else { return nil }
        return currency == "VND" ? Formatters.money(usd) : Formatters.money(usd, currency: "VND", vndRate: r)
    }

    var body: some View {
        let showAlt = hovering && alternate != nil
        Text(prefix + (showAlt ? alternate! : primary) + suffix)
            .modifier(HoverTint(active: showAlt))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .help(tooltip)
            .animation(.easeOut(duration: 0.12), value: showAlt)
    }

    private var tooltip: String {
        var lines: [String] = []
        if let alt = alternate {
            lines.append("\(prefix)\(primary) = \(prefix)\(alt)")
            if let line = Prefs.vndRateLine { lines.append(line) }
        } else {
            lines.append("No USD→VND rate yet. AI Meter fetches it automatically when online, or enter one in Settings › Costs.")
        }
        if let extraHelp { lines.append(extraHelp) }
        return lines.joined(separator: "\n")
    }
}

private struct HoverTint: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active { content.foregroundStyle(Theme.accent) } else { content }
    }
}
