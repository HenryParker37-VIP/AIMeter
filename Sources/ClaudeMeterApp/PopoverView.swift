import SwiftUI
import AppKit
import ClaudeMeterCore

struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @AppStorage(Prefs.menuBarMode) private var mode = MenuBarMode.both.rawValue
    @AppStorage(Prefs.hidePercentages) private var hide = false

    var body: some View {
        // Reading `mode`/`hide` makes the label re-render when settings change.
        let _ = mode
        let text = hide ? "" : model.menuBarText
        HStack(spacing: 4) {
            Image(systemName: model.menuBarSymbol)
            if !text.isEmpty { Text(text).monospacedDigit() }
        }
        .accessibilityLabel("Claude Meter \(text)")
    }
}

enum PopoverTab: String, CaseIterable, Identifiable {
    case overview, models, activity
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct PopoverView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(Prefs.popoverTab) private var tabRaw = PopoverTab.overview.rawValue

    var tab: Binding<PopoverTab> {
        Binding(get: { PopoverTab(rawValue: tabRaw) ?? .overview }, set: { tabRaw = $0.rawValue })
    }

    var body: some View {
        VStack(spacing: 10) {
            HeaderView()
            ProviderSwitcher()
            if model.provider == .claude {
                Picker("", selection: tab) {
                    ForEach(PopoverTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            ScrollView {
                VStack(spacing: 10) {
                    if model.provider == .codex {
                        CodexDashboard()
                    } else {
                        switch tab.wrappedValue {
                        case .overview: OverviewTab()
                        case .models: ModelsTab()
                        case .activity: ActivityTab()
                        }
                    }
                }
                .padding(.bottom, 4)
            }
            .frame(height: 470)

            FooterView()
        }
        .padding(14)
        .frame(width: 380)
    }
}

struct HeaderView: View {
    @EnvironmentObject var model: AppModel

    var statusText: String {
        if model.provider == .codex {
            if model.codexError != nil { return "Codex data unavailable" }
            if let c = model.codexSnapshot?.capturedAt {
                return "Codex quota reported \(Formatters.age(of: c, now: model.now)) · tokens \(model.codexLastUpdate.map { Formatters.age(of: $0, now: model.now) } ?? "--")"
            }
            return model.isRefreshingCodex ? "Reading Codex logs…" : "Waiting for Codex data"
        }
        if let err = model.engineError, !err.isEmpty { return "Problem reading data" }
        if let q = model.quota.latestCapture {
            return "Connected · Last synced \(Formatters.age(of: q, now: model.now))"
        }
        if let l = model.lastLocalUpdate {
            return "Local logs · updated \(Formatters.age(of: l, now: model.now))"
        }
        return model.roots.isEmpty ? "No Claude Code data found yet" : "Reading local logs…"
    }

    var statusColor: Color {
        if model.provider == .codex {
            if model.codexError != nil { return Theme.danger }
            if model.codexQuota.fiveHour.isStale || model.codexQuota.sevenDay.isStale { return Theme.warn }
            return model.codexSnapshot != nil ? Theme.calm : .secondary
        }
        if model.engineError != nil { return Theme.danger }
        if model.quota.latestCapture != nil {
            return (model.quota.fiveHour.isStale || model.quota.sevenDay.isStale) ? Theme.warn : Theme.calm
        }
        return model.lastLocalUpdate != nil ? Theme.warn : .secondary
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.12)], startPoint: .top, endPoint: .bottom))
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("AI Meter").font(.system(size: 14, weight: .semibold))
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(statusText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            let spinning = model.provider == .codex ? model.isRefreshingCodex : model.isRefreshing
            Button {
                model.refreshSelected()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(spinning ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default,
                               value: spinning)
            }
            .buttonStyle(.borderless)
            .help("Refresh now")
        }
    }
}

// MARK: - Overview

struct OverviewTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            QuotaCard(title: "5-Hour", state: model.quota.fiveHour, now: model.now)
            QuotaCard(title: "Weekly", state: model.quota.sevenDay, now: model.now)
        }
        ForEach(model.quota.others) { item in
            OtherWindowRow(window: item.window, state: item.state, now: model.now)
        }
        WebUsageStatusRow()
        if !model.hasQuotaSource {
            if case .installed = model.integration {
                Card(padding: 10) {
                    Label("Integration enabled — waiting for Claude Code's next response (Pro/Max).", systemImage: "hourglass")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                QuotaSetupHint()
            }
        }
        CurrentModelCard()
        UsageSummaryCard()
        BilledSpendingCard()
    }
}

struct QuotaCard: View {
    var title: String
    var state: QuotaState
    var now: Date
    @AppStorage(Prefs.quotaDisplay) private var display = "remaining"
    var remainingMode: Bool { display != "used" }
    var shown: Double? { state.percent.map { remainingMode ? max(0, 100 - $0) : $0 } }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(title + (remainingMode ? " · left" : " · used")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if state.isStale { Pill(text: "STALE", color: Theme.warn) }
                }
                Text(Formatters.percent(shown))
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(state.percent == nil ? Color.secondary : Theme.color(percent: state.percent))
                MeterBar(fraction: shown.map { $0 / 100 }, color: Theme.color(percent: state.percent))
                Group {
                    switch state {
                    case .current(let p, let r, _), .stale(let p, let r, _):
                        Text(remainingMode ? "Used \(Formatters.percent(p))" : "Remaining \(Formatters.percent(max(0, 100 - p)))")
                        if let r {
                            Text("Resets in \(Formatters.countdown(to: r, now: now))")
                                .help(r.formatted(date: .abbreviated, time: .shortened))
                            Text(r.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.tertiary)
                        } else {
                            Text("Reset time not reported")
                        }
                    case .reset(let at, _):
                        Text("Reset at \(at.formatted(date: .omitted, time: .shortened))")
                        Text("Waiting for next Claude Code response").foregroundStyle(.tertiary)
                    case .unavailable:
                        Text("No data yet")
                        Text("Waiting for Claude Code").foregroundStyle(.tertiary)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if let c = state.capturedAt {
                    Text("Updated \(Formatters.age(of: c, now: now))")
                        .font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

struct OtherWindowRow: View {
    var window: RateWindow
    var state: QuotaState
    var now: Date
    @AppStorage(Prefs.quotaDisplay) private var display = "remaining"
    var shown: Double? { state.percent.map { display != "used" ? max(0, 100 - $0) : $0 } }

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(window.label).font(.caption.weight(.semibold))
                    Spacer()
                    Text(Formatters.percent(shown) + (display != "used" ? " left" : " used")).font(.callout.weight(.semibold)).monospacedDigit()
                }
                MeterBar(fraction: shown.map { $0 / 100 }, color: Theme.color(percent: state.percent), height: 5)
                HStack {
                    if let used = window.usedUSD, let limit = window.limitUSD {
                        HStack(spacing: 3) {
                            MoneyText(usd: used)
                            Text("of")
                            MoneyText(usd: limit)
                            Text("\(window.period ?? "") (gateway estimate)")
                        }
                    }
                    Spacer()
                    if let r = state.resetsAt { Text("Resets in \(Formatters.countdown(to: r, now: now))") }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct QuotaSetupHint: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Quota needs Claude Code's status line", systemImage: "info.circle")
                    .font(.caption.weight(.semibold))
                Text("Claude Code only shares 5-hour and weekly limits with status-line commands (Pro/Max, after the first response). Enable the integration to see them here. Your existing status line keeps working.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Set up in Settings…") { WindowManager.shared.showSettings() }
                    .controlSize(.small)
            }
        }
    }
}

struct CurrentModelCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Current model").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    let live = model.liveSnapshots.count
                    let active = max(live, model.activeSessions.count)
                    if active > 0 {
                        Pill(text: "\(active) active session\(active == 1 ? "" : "s")", color: Theme.calm)
                    } else {
                        Pill(text: "idle")
                    }
                }
                if let s = model.latestSnapshot, let id = s.modelId {
                    Text(s.modelDisplayName ?? ModelNormalizer.identify(id).displayName)
                        .font(.system(size: 17, weight: .semibold))
                    Text(id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    if let dir = s.projectDir ?? s.cwd {
                        InfoRow(label: "Project", value: (dir as NSString).lastPathComponent)
                    }
                    if let c = s.contextUsedPercentage {
                        HStack {
                            Text("Context").foregroundStyle(.secondary)
                            MeterBar(fraction: c / 100, color: Theme.accent, height: 5)
                            Text(Formatters.percent(c)).monospacedDigit()
                        }
                        .font(.callout)
                    }
                    InfoRow(label: "Last activity", value: Formatters.age(of: max(s.capturedAt, model.latestEvent?.timestamp ?? .distantPast), now: model.now))
                    Text("Source: status line snapshot").font(.system(size: 10)).foregroundStyle(.tertiary)
                } else if let e = model.latestEvent {
                    Text(ModelNormalizer.identify(e.model).displayName).font(.system(size: 17, weight: .semibold))
                    Text(e.model).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    InfoRow(label: "Project", value: (e.project as NSString).lastPathComponent)
                    InfoRow(label: "Last activity", value: Formatters.age(of: e.timestamp, now: model.now))
                    Text("Source: most recent response in local logs").font(.system(size: 10)).foregroundStyle(.tertiary)
                } else {
                    Text("No Claude Code activity found yet").foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct RangePicker: View {
    @Binding var range: RangePreset
    var body: some View {
        Picker("", selection: $range) {
            ForEach([RangePreset.today, .last24h, .last7d, .last30d, .all]) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
    }
}

struct UsageSummaryCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Token usage").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Pill(text: "LOCAL LIVE", color: Theme.accent)
                }
                RangePicker(range: $model.popoverRange)
                if let t = model.totals, t.cost.events > 0 {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Formatters.tokens(t.tokens.total)).font(.system(size: 22, weight: .semibold, design: .rounded))
                        Text("tokens").foregroundStyle(.secondary)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 0) {
                            MoneyText(usd: t.cost.estimatedUSD).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                            Text("Estimated API value").font(.caption2).foregroundStyle(.secondary)
                        }
                        .help("What these tokens would cost at Anthropic's published API prices. This is not what your subscription charges.")
                    }
                    HStack(spacing: 12) {
                        Stat(label: "Input", value: t.tokens.input)
                        Stat(label: "Output", value: t.tokens.output)
                        Stat(label: "Cache read", value: t.tokens.cacheRead)
                        Stat(label: "Cache write", value: t.tokens.cacheWrite)
                    }
                    if !t.cost.isComplete {
                        Text("\(t.cost.unpricedEvents) responses use a model without a known price and are excluded from the estimate.")
                            .font(.caption2).foregroundStyle(Theme.warn)
                    }
                } else {
                    Text("No responses recorded in this period.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct Stat: View {
    var label: String
    var value: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(Formatters.tokens(value)).font(.callout.weight(.medium)).monospacedDigit()
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct BilledSpendingCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Actual billed spending").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Text("Not available").font(.callout.weight(.medium))
                }
                Text("Claude Code does not expose billed usage or usage credits to local tools. Check Claude › Settings › Usage.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Claude Usage settings") {
                    if let url = URL(string: "https://claude.ai/settings/usage") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(.link).font(.caption)
            }
        }
    }
}

// MARK: - Models

struct ModelsTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        RangePicker(range: $model.popoverRange)
        ForEach(model.claudePrices.featured, id: \.key) { m in
            if let row = model.models.first(where: { $0.id == m.key }) {
                ModelRowCard(row: row)
            } else {
                LineupPlaceholderCard(key: m.key, id: m.id, name: m.name)
            }
        }
        let featuredKeys = Set(model.claudePrices.featured.map(\.key))
        let others = model.models.filter { !featuredKeys.contains($0.id) }
        if !others.isEmpty {
            Text("Other models").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(others) { row in ModelRowCard(row: row) }
        }
        Text("Token counts per model are not per-model subscription quota. Costs are API-equivalent estimates.")
            .font(.caption2).foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ModelRowCard: View {
    var row: UsageRow
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.title).font(.callout.weight(.semibold))
                    Spacer()
                    Group {
                        if row.cost.unpricedEvents == row.cost.events && row.cost.events > 0 {
                            Text("price unknown")
                        } else {
                            MoneyText(usd: row.cost.estimatedUSD)
                        }
                    }
                    .font(.callout.weight(.semibold)).monospacedDigit()
                }
                Text(row.modelIds.joined(separator: ", ")).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 12) {
                    Stat(label: "Input", value: row.tokens.input)
                    Stat(label: "Output", value: row.tokens.output)
                    Stat(label: "Cache R", value: row.tokens.cacheRead)
                    Stat(label: "Cache W", value: row.tokens.cacheWrite)
                    Stat(label: "Total", value: row.tokens.total)
                }
                HStack {
                    Text("\(row.sessions) session\(row.sessions == 1 ? "" : "s")")
                    Spacer()
                    if let l = row.lastSeen { Text("Last used \(Formatters.age(of: l, now: model.now))") }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct LineupPlaceholderCard: View {
    @EnvironmentObject var model: AppModel
    var key: String
    var id: String
    var name: String

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(name).font(.callout.weight(.semibold))
                    Spacer()
                    Text("$0.00").font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                }
                Text(id).font(.caption2.monospaced()).foregroundStyle(.secondary)
                Text("No Claude Code usage of this model on this Mac in this period.")
                    .font(.caption2).foregroundStyle(.secondary)
                if let r = model.claudePrices.rule(forKey: key, at: Date())?.standard {
                    Text(String(format: "API price: $%g in / $%g out per 1M tokens", r.input, r.output))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

// MARK: - Activity

struct ActivityTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text("Active in the last 10 minutes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if model.activeSessions.isEmpty {
                    Text("No recent Claude Code activity.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(model.activeSessions) { s in SessionLine(row: s, snapshot: model.snapshots.first(where: { $0.sessionId == s.id })) }
            }
        }
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text("Recent sessions").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(model.recentSessions) { s in SessionLine(row: s, snapshot: nil) }
                if model.recentSessions.isEmpty { Text("None yet.").foregroundStyle(.secondary) }
            }
        }
    }
}

struct SessionLine: View {
    var row: UsageRow
    var snapshot: TelemetrySnapshot?
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(row.title.isEmpty ? "Session" : row.title).font(.callout.weight(.medium)).lineLimit(1)
                Spacer()
                Text(Formatters.tokens(row.tokens.total)).monospacedDigit().font(.callout)
            }
            HStack {
                Text(row.modelIds.map { ModelNormalizer.shortName("claude-" + $0) }.joined(separator: ", "))
                if let c = snapshot?.contextUsedPercentage { Text("· ctx \(Formatters.percent(c))") }
                Spacer()
                if let l = row.lastSeen { Text(Formatters.age(of: l, now: model.now)) }
            }
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Footer

struct FooterView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 6) {
            if let msg = model.statusMessage {
                Text(msg).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack {
                Button { WindowManager.shared.showAnalytics() } label: { Label("Analytics", systemImage: "chart.bar.xaxis") }
                Spacer()
                Button { WindowManager.shared.showSettings() } label: { Label("Settings", systemImage: "gearshape") }
                Button { NSApp.terminate(nil) } label: { Label("Quit", systemImage: "power") }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
    }
}


// MARK: - Provider switcher

struct ProviderSwitcher: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Provider.allCases) { p in
                let selected = model.provider == p
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { model.provider = p }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: p == .codex ? "chevron.left.forwardslash.chevron.right" : "sparkle")
                        Text("\(p.title) Meter").fontWeight(.semibold)
                        Text(p.agent).font(.caption2).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(selected ? Theme.accent.opacity(0.22) : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(selected ? Theme.accent.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}


struct WebUsageStatusRow: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(Prefs.claudeWebUsage) private var on = false

    var body: some View {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
            switch model.webUsageState {
            case .ok(let at):
                Circle().fill(Theme.calm).frame(width: 6, height: 6)
                Text("Synced with claude.ai usage page · \(Formatters.age(of: at, now: model.now))")
            case .loading:
                ProgressView().controlSize(.mini)
                Text("Reading claude.ai usage page…")
            case .signedOut:
                Circle().fill(Theme.warn).frame(width: 6, height: 6)
                Text("claude.ai session expired — sign in again")
                Button("Sign in…") { ClaudeWebUsageController.shared.showSignIn() }.buttonStyle(.link)
            case .unreadable(let why):
                Circle().fill(Theme.danger).frame(width: 6, height: 6)
                Text("claude.ai sync: not readable").help(why)
                Button("Retry") { ClaudeWebUsageController.shared.refresh() }.buttonStyle(.link).help(why)
                Button("Sign in…") { ClaudeWebUsageController.shared.showSignIn() }.buttonStyle(.link)
            case .off:
                Circle().fill(Color.secondary).frame(width: 6, height: 6)
                Text("Quota from Claude Code only")
                if !on { Button("Sync with claude.ai…") { on = true; ClaudeWebUsageController.shared.start(); ClaudeWebUsageController.shared.showSignIn() }.buttonStyle(.link) }
            }
            Spacer()
        }
        if let since = model.statusLineWithoutLimitsSince {
            Text("Claude Code is running, but its status line has sent no quota since \(since.formatted(date: .abbreviated, time: .shortened)) (Claude Code only sends it when signed in with a claude.ai plan, not via API key or a gateway).")
                .fixedSize(horizontal: false, vertical: true)
        }
      }
      .font(.caption2).foregroundStyle(.secondary)
    }
}
