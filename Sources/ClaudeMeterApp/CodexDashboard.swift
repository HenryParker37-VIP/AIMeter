import SwiftUI
import AppKit
import ClaudeMeterCore

/// Benny's (OpenAI Codex) dashboard. Data comes only from the Codex provider —
/// never from Claude numbers.
struct CodexDashboard: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(Prefs.codexEnabled) private var enabled = true
    @State private var sourcesOpen = false
    @State private var quotaOpen = false

    var body: some View {
        if !enabled {
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Codex provider is off").font(.callout.weight(.semibold))
                    Text("Turn it on in Settings › General › Providers.").font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            HStack(spacing: 10) {
                QuotaCard(title: "5-Hour", state: model.codexQuota.fiveHour, now: model.now)
                QuotaCard(title: "Weekly", state: model.codexQuota.sevenDay, now: model.now)
            }
            ForEach(model.codexQuota.others) { item in
                OtherWindowRow(window: item.window, state: item.state, now: model.now)
            }
            HStack(spacing: 5) {
                Circle().fill(model.codexSnapshot?.sourceFile?.hasPrefix("live") == true ? Theme.calm : Theme.warn).frame(width: 6, height: 6)
                Text(model.codexSnapshot?.sourceFile?.hasPrefix("live") == true ? "Live quota · Codex App Server" : "Quota from local Codex logs")
                Spacer()
            }
            .font(.caption2).foregroundStyle(.secondary)
            Text("Showing % remaining (100 − used). Switch to % used in Settings › General › Menu bar.")
                .font(.caption2).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
            if let err = model.codexError {
                Card(padding: 10) { Label(err, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warn) }
            }
            tokensCard
            modelsCard
            sourcesCard
        }
    }

    // MARK: tokens

    var tokensCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Tokens on this Mac").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Pill(text: "LOCAL LIVE", color: Theme.accent)
                }
                tokenRow("Today", model.codexToday)
                tokenRow("Last 7 days", model.codex7d)
                tokenRow("Session logs on disk", model.codexAll)
                if let l = model.codexLedger {
                    let est = model.codexLedgerEstimate
                    HStack {
                        Text("All Codex threads").foregroundStyle(.secondary)
                        Spacer()
                        Text(l.totalTokens.formatted()).monospacedDigit()
                            .help("Sum of tokens_used over \(l.threads) threads in \((l.file as NSString).lastPathComponent) — the figure Codex Meter shows as 'All local logs'.")
                        Group {
                            if let est, est.pricedTokens > 0 {
                                MoneyText(usd: est.estimatedUSD, prefix: "≈ ", suffix: est.unpricedTokens > 0 ? "*" : "",
                                          extraHelp: ledgerHelp(l, est))
                            } else {
                                Text("no price").font(.caption2).foregroundStyle(.tertiary)
                                    .help(est.map { ledgerHelp(l, $0) } ?? "Waiting for session logs.")
                            }
                        }
                        .monospacedDigit().frame(minWidth: 86, alignment: .trailing)
                    }
                    .font(.callout)
                }
                Text("≈ USD = OpenAI standard API list price, not actual charges. Hover an amount for VND.").font(.caption2).foregroundStyle(.secondary)
                if let all = model.codexAll, all.cost.unpricedEvents > 0 {
                    Text("\(all.cost.unpricedEvents.formatted()) responses use a model with no known price. USD includes priced tokens only.")
                        .font(.caption2).foregroundStyle(Theme.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let est = model.codexLedgerEstimate, est.pricedTokens > 0 {
                    Text(ledgerNote(est))
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    func tokenRow(_ label: String, _ row: UsageRow?) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(row.map { $0.tokens.total.formatted() } ?? "--").monospacedDigit()
            Group {
                if let row {
                    MoneyText(usd: row.cost.estimatedUSD, prefix: "≈ ", suffix: row.cost.unpricedEvents > 0 ? "*" : "")
                } else {
                    Text("")
                }
            }
            .monospacedDigit().frame(minWidth: 86, alignment: .trailing)
        }
        .font(.callout)
    }

    func ledgerNote(_ est: CodexLedgerEstimate) -> String {
        var s = "All threads ≈ USD is an estimate: Codex keeps one total per thread, so the input/cached/output split is taken from your session logs."
        if est.unpricedTokens > 0 {
            let names = est.unpricedModels.prefix(3).map(\.model).joined(separator: ", ") + (est.unpricedModels.count > 3 ? ", …" : "")
            s += " \(Formatters.tokens(est.unpricedTokens)) tokens from models with no known price (\(names)) are not included (*)."
        }
        return s
    }

    func ledgerHelp(_ l: CodexLedger, _ est: CodexLedgerEstimate) -> String {
        var s = "Estimate for \(l.threads) Codex threads (\((l.file as NSString).lastPathComponent)). Codex stores one token total per thread, so the input / cached / output split is borrowed from this Mac's session logs for the same model, then priced at the OpenAI list price in force on the thread's last-update day."
        if est.averageMixTokens > 0 {
            s += " \(Formatters.tokens(est.averageMixTokens)) tokens use the all-models split (model has no session logs left)."
        }
        if !est.unpricedModels.isEmpty {
            s += "\nNot priced (no known price): " + est.unpricedModels.map { "\($0.model) \(Formatters.tokens($0.tokens))" }.joined(separator: ", ")
        }
        return s
    }

    // MARK: models

    var modelsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Usage by model").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                }
                RangePicker(range: $model.codexModelsRange)
                if model.codexModels.isEmpty {
                    Text("No Codex responses in this period.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(model.codexModels) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(row.title).font(.callout.weight(.semibold))
                            Spacer()
                            Group {
                                if row.cost.unpricedEvents == row.cost.events && row.cost.events > 0 {
                                    Text("price unknown")
                                } else {
                                    MoneyText(usd: row.cost.estimatedUSD, prefix: "≈ ")
                                }
                            }
                            .font(.callout).monospacedDigit()
                        }
                        Text("In \(Formatters.tokens(row.tokens.input)) · Cached \(Formatters.tokens(row.tokens.cacheRead)) · Out \(Formatters.tokens(row.tokens.output)) · \(row.cost.events) responses")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: sources & quota details

    var sourcesCard: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                DisclosureGroup("Quota status & source", isExpanded: $quotaOpen) {
                    let s_source = model.codexSnapshot?.sourceFile?.hasPrefix("live") == true ? "Codex App Server (live)" : "Local Codex logs"
                    VStack(alignment: .leading, spacing: 4) {
                        if let s = model.codexSnapshot {
                            InfoRow(label: "Reported", value: s.capturedAt.formatted(date: .abbreviated, time: .standard))
                            InfoRow(label: "Plan", value: s.planType ?? "--")
                            InfoRow(label: "Limit id", value: s.limitId ?? "--")
                        } else {
                            Text("No quota snapshot in local Codex logs yet.").font(.caption)
                        }
                        InfoRow(label: "Source", value: s_source)
                        InfoRow(label: "Live check", value: model.codexLiveStatus)
                        Text("Live: official `codex app-server` → account/rateLimits/read every 60 s (paused while Codex Meter runs, unless set to Always). Fallback: rate_limits Codex writes into its logs after each response. The newest snapshot wins.")
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                }
                DisclosureGroup("Sources & details", isExpanded: $sourcesOpen) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.codexRoots, id: \.self) { InfoRow(label: "Logs", value: ($0 as NSString).abbreviatingWithTildeInPath) }
                        if let s = model.codexStats {
                            InfoRow(label: "Files tracked", value: "\(s.files)")
                            InfoRow(label: "Responses", value: "\(s.events)")
                            InfoRow(label: "Malformed lines", value: "\(s.malformedLines)")
                        }
                        if let r = model.codexReport, let at = model.codexLastUpdate {
                            InfoRow(label: "Last import", value: "\(at.formatted(date: .omitted, time: .standard)) · \(String(format: "%.0f ms", r.duration * 1000))")
                        }
                        if let l = model.codexLedger {
                            InfoRow(label: "Thread ledger", value: "\((l.file as NSString).lastPathComponent) · \(l.threads) threads")
                        }
                        InfoRow(label: "Pricing", value: model.codexPrices.version)
                        Text("Cached input counted once (OpenAI input includes cached). Output includes reasoning. auth.json is never read.")
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                }
            }
            .font(.callout)
        }
    }
}
