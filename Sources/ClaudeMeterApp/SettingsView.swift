import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ClaudeMeterCore

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            MonitoringSettings().tabItem { Label("Monitoring", systemImage: "waveform.path.ecg") }
            CostSettings().tabItem { Label("Costs", systemImage: "dollarsign.circle") }
            DataSettings().tabItem { Label("Data", systemImage: "externaldrive") }
            AboutSettings().tabItem { Label("About", systemImage: "info.circle") }
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 480)
    }
}

// MARK: General

struct GeneralSettings: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(Prefs.menuBarMode) private var mode = MenuBarMode.both.rawValue
    @AppStorage(Prefs.hidePercentages) private var hide = false
    @AppStorage(Prefs.theme) private var theme = AppTheme.system.rawValue
    @AppStorage(Prefs.openAnalyticsAtLaunch) private var openAtLaunch = false
    @AppStorage(Prefs.notificationsEnabled) private var notifications = true
    @AppStorage(Prefs.notifyFiveHour) private var n5 = true
    @AppStorage(Prefs.notifyWeekly) private var n7 = true
    @AppStorage(Prefs.notifyOtherWindows) private var nOther = true
    @AppStorage(Prefs.notifyReset) private var nReset = true
    @AppStorage(Prefs.thresholds) private var thresholds = "75,90,100"
    @AppStorage(Prefs.codexEnabled) private var codexEnabled = true
    @AppStorage(Prefs.codexLiveMode) private var codexLiveMode = "auto"
    @AppStorage(Prefs.hotKeyEnabled) private var hotKeyEnabled = true
    @AppStorage(Prefs.claudeWebUsage) private var claudeWebUsage = false
    @AppStorage(Prefs.quotaDisplay) private var quotaDisplay = "used"
    @AppStorage(Prefs.notifyCodex) private var notifyCodex = true
    @AppStorage(Prefs.notifyClaude) private var notifyClaude = true
    @AppStorage(Prefs.quietMode) private var quietMode = false
    @AppStorage(Prefs.notifyCooldownMinutes) private var cooldown = 30
    @State private var codexMeterRunning = false
    @State private var loginOn = LoginItem.status == .enabled
    @State private var loginText = LoginItem.statusText
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Launch at login", isOn: $loginOn)
                    .onChange(of: loginOn) { _, on in
                        do { try LoginItem.set(on); loginError = nil } catch { loginError = error.localizedDescription }
                        loginText = LoginItem.statusText
                        loginOn = LoginItem.status == .enabled || LoginItem.status == .requiresApproval
                    }
                Text(loginError ?? loginText).font(.caption).foregroundStyle(.secondary)
                Toggle("Global shortcut ⌃⇧X opens AI Meter", isOn: $hotKeyEnabled)
                    .onChange(of: hotKeyEnabled) { _, _ in AppDelegate.applyHotKey() }
                Text(model.hotKeyStatus).font(.caption).foregroundStyle(.secondary)
                Toggle("Start minimized (menu bar only)", isOn: Binding(get: { !openAtLaunch }, set: { openAtLaunch = !$0 }))
            }
            Section("Providers") {
                Toggle("Codex (Benny) — read local Codex logs in ~/.codex", isOn: $codexEnabled)
                    .onChange(of: codexEnabled) { _, on in if on { model.refreshCodex(full: true) } }
                Picker("Codex live quota (codex app-server)", selection: $codexLiveMode) {
                    Text("Auto — only when Codex Meter isn't running").tag("auto")
                    Text("Always").tag("always")
                    Text("Off — local logs only").tag("off")
                }
                .onChange(of: codexLiveMode) { _, _ in model.checkCodexLive() }
                Text("Claude (Clarry) is always on. Each provider has its own engine, database and refresh cycle.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("Codex Meter app")
                    Spacer()
                    Text(codexMeterRunning ? "running" : "not running").foregroundStyle(.secondary)
                    Button("Open") {
                        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/Codex Meter.app"),
                                                           configuration: NSWorkspace.OpenConfiguration())
                    }
                }
                Text("AI Meter never modifies Codex Meter. If you see two icons, quit Codex Meter yourself (its menu › Quit) and turn off its own login item; you can reopen it any time.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .onAppear { codexMeterRunning = model.codexMeterRunning }
            Section("Claude account sync (claude.ai usage page)") {
                Toggle("Sync quota with claude.ai/settings/usage (includes app & web usage, Fable)", isOn: $claudeWebUsage)
                    .onChange(of: claudeWebUsage) { _, on in
                        if on { ClaudeWebUsageController.shared.start() } else { ClaudeWebUsageController.shared.stop() }
                    }
                HStack {
                    Button("Sign in to claude.ai…") { ClaudeWebUsageController.shared.showSignIn() }
                    Button("Refresh now") { ClaudeWebUsageController.shared.refresh() }
                    Button("Sign out", role: .destructive) { ClaudeWebUsageController.shared.signOut() }
                }
                .disabled(!claudeWebUsage)
                Text("You sign in yourself inside AI Meter's own browser window. AI Meter reads only the numbers shown on the usage page every 5 minutes; it never reads, copies or sends your cookies or tokens. If Anthropic changes the page, AI Meter shows \"not readable\" instead of guessing.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Menu bar") {
                Picker("Display", selection: $mode) {
                    ForEach(MenuBarMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Hide percentages (icon only, e.g. while screen sharing)", isOn: $hide)
                Picker("Show quota as (popover & menu bar)", selection: $quotaDisplay) {
                    Text("% used").tag("used"); Text("% remaining (\"left\")").tag("remaining")
                }
                Picker("Theme", selection: $theme) {
                    ForEach(AppTheme.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .onChange(of: theme) { _, _ in model.applyTheme() }
            }
            Section("Notifications") {
                Toggle("Enable notifications", isOn: $notifications)
                    .onChange(of: notifications) { _, on in if on { Notifier.shared.requestAuthorization() } }
                Group {
                    Toggle("Quiet mode (pause all alerts)", isOn: $quietMode)
                    Toggle("Codex (Benny) alerts", isOn: $notifyCodex)
                    Toggle("Claude (Clarry) alerts", isOn: $notifyClaude)
                    Picker("Cooldown per window", selection: $cooldown) {
                        Text("None").tag(0); Text("15 min").tag(15); Text("30 min").tag(30); Text("1 hour").tag(60)
                    }
                    Toggle("5-hour usage", isOn: $n5)
                    Toggle("Weekly usage", isOn: $n7)
                    Toggle("Other reported windows (gateway spend limit, model-specific limits)", isOn: $nOther)
                    Toggle("Notify when a window resets", isOn: $nReset)
                    HStack {
                        Text("Alert when remaining drops to")
                        ForEach([50, 75, 90, 95, 100], id: \.self) { t in
                            Toggle("\(100 - t)%", isOn: thresholdBinding(t)).toggleStyle(.checkbox)
                        }
                    }
                    Button("Send test notification") { Notifier.shared.sendTest() }
                }
                .disabled(!notifications)
                Text("Messages always state both remaining and used. Alerts use fresh snapshots only (never stale data) and fire once per threshold per quota cycle.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    func thresholdBinding(_ t: Int) -> Binding<Bool> {
        Binding(get: { Prefs.thresholdList.contains(t) || thresholds.split(separator: ",").contains(Substring("\(t)")) },
                set: { on in
                    var set = Set(thresholds.split(separator: ",").compactMap { Int($0) })
                    if on { set.insert(t) } else { set.remove(t) }
                    thresholds = set.sorted().map(String.init).joined(separator: ",")
                })
    }
}

// MARK: Monitoring

struct MonitoringSettings: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(Prefs.autoRefresh) private var autoRefresh = true
    @AppStorage(Prefs.reconcileSeconds) private var reconcile = 60
    @AppStorage(Prefs.staleMinutes) private var staleMinutes = 15
    @AppStorage(Prefs.retentionDays) private var retention = 0
    @AppStorage(Prefs.extraClaudeDir) private var extraDir = ""
    @AppStorage(Prefs.includeNonClaude) private var includeNonClaude = false
    @State private var confirmUninstall = false

    var body: some View {
        Form {
            Section("Status line integration (5-hour & weekly quota)") {
                integrationStatus
                Text("Claude Code shares rate limits only with its status-line command. Claude Meter installs a tiny helper as that command. It saves a metadata-only snapshot and then runs your existing status line unchanged. settings.json is backed up first and restored exactly on removal.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Enable integration") { model.installIntegration() }
                        .disabled(isInstalled)
                    Button("Remove integration") { confirmUninstall = true }
                        .disabled(!isInstalled && !isModified)
                }
                .confirmationDialog("Remove the Claude Meter status line?", isPresented: $confirmUninstall) {
                    Button("Remove and restore my previous status line", role: .destructive) { model.uninstallIntegration() }
                }
                ForEach(model.profileStatus.indices, id: \.self) { i in
                    InfoRow(label: "Profile \(model.profileStatus[i].0)", value: model.profileStatus[i].1 ? "✓ installed" : "not installed")
                }
                if let last = model.quota.latestCapture {
                    InfoRow(label: "Last quota snapshot", value: last.formatted(date: .abbreviated, time: .standard))
                } else {
                    InfoRow(label: "Last quota snapshot", value: "None yet")
                }
            }
            Section("Refresh") {
                Toggle("Watch Claude Code logs and refresh automatically", isOn: $autoRefresh)
                    .onChange(of: autoRefresh) { _, _ in model.scheduleTimers() }
                Picker("Reconciliation pass every", selection: $reconcile) {
                    Text("30 seconds").tag(30); Text("1 minute").tag(60); Text("2 minutes").tag(120); Text("5 minutes").tag(300)
                }
                .onChange(of: reconcile) { _, _ in model.scheduleTimers() }
                Picker("Mark quota stale after", selection: $staleMinutes) {
                    Text("5 minutes").tag(5); Text("15 minutes").tag(15); Text("30 minutes").tag(30); Text("1 hour").tag(60)
                }
                Text("File changes are picked up within ~2 seconds via FSEvents. The periodic pass only checks file sizes; it never re-reads history.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Data source health") {
                if model.roots.isEmpty {
                    Text("No Claude Code projects folder found.").foregroundStyle(Theme.warn)
                }
                ForEach(model.roots, id: \.self) { InfoRow(label: "Transcripts", value: $0) }
                if let s = model.stats {
                    InfoRow(label: "Files tracked", value: "\(s.files)")
                    InfoRow(label: "Responses recorded", value: "\(s.events)")
                    InfoRow(label: "Malformed lines skipped", value: "\(s.malformedLines)")
                    InfoRow(label: "Incomplete records", value: "\(s.incompleteRecords)")
                    InfoRow(label: "File restarts (truncation/rotation)", value: "\(s.restarts)")
                }
                if let r = model.lastReport, let at = model.lastLocalUpdate {
                    InfoRow(label: "Last local import", value: "\(at.formatted(date: .omitted, time: .standard)) · \(String(format: "%.0f ms", r.duration * 1000))")
                }
                if let e = model.engineError { Text(e).font(.caption).foregroundStyle(Theme.danger) }
                HStack {
                    Text("Extra config folder")
                    TextField("", text: $extraDir, prompt: Text("~/.claude-something"))
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 220)
                    Button("Apply") { model.reloadPaths() }
                }
                Text("Folders named ~/.claude-* (e.g. ~/.claude-pro) are found automatically. Use this only for other locations.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Models") {
                Toggle("Include non-Claude models (e.g. routed through a gateway)", isOn: $includeNonClaude)
                    .onChange(of: includeNonClaude) { _, _ in model.refresh(full: true) }
                Text("Off by default: Claude Meter tracks Opus, Fable, Sonnet and Haiku.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Retention") {
                Picker("Keep usage history", selection: $retention) {
                    Text("Forever").tag(0); Text("30 days").tag(30); Text("90 days").tag(90); Text("180 days").tag(180); Text("1 year").tag(365)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.updateIntegrationStatus() }
    }

    var isInstalled: Bool { if case .installed = model.integration { return true }; return false }
    var isModified: Bool { if case .modifiedByUser = model.integration { return true }; return false }

    @ViewBuilder var integrationStatus: some View {
        switch model.integration {
        case .installed(let chained):
            Label("Enabled for all Claude profiles", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.calm)
            InfoRow(label: "Your status line", value: chained ?? "none (Claude Meter prints a compact line)")
        case .notInstalled(let existing):
            Label("Not enabled", systemImage: "circle").foregroundStyle(.secondary)
            InfoRow(label: "Current status line", value: existing ?? "none")
        case .modifiedByUser(let current):
            Label("Changed outside Claude Meter", systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warn)
            InfoRow(label: "Current status line", value: current ?? "none")
        case .settingsUnreadable(let err):
            Label("Can't read Claude settings", systemImage: "xmark.octagon").foregroundStyle(Theme.danger)
            Text(err).font(.caption)
        }
        if let msg = model.statusMessage { Text(msg).font(.caption).foregroundStyle(.secondary) }
    }
}

// MARK: Costs

struct CostSettings: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("autoPrices") private var autoPrices = true
    @State private var showCodex = false
    private var prices: PricingCatalog { showCodex ? model.codexPrices : model.claudePrices }
    @AppStorage(Prefs.currency) private var currency = "USD"
    @AppStorage(Prefs.vndRate) private var vndRate = 0.0
    @AppStorage(Prefs.vndRateSetAt) private var vndRateSetAt = 0.0
    @AppStorage(Prefs.vndRateMode) private var rateMode = "auto"
    @AppStorage(Prefs.vndAutoRate) private var autoRate = 0.0
    @AppStorage(Prefs.vndAutoRateAt) private var autoRateAt = 0.0
    @ObservedObject private var fx = FXRate.shared

    var body: some View {
        Form {
            Section("Models and pricing") {
                Toggle("Check official prices daily", isOn: $autoPrices)
                HStack {
                    Button(model.checkingPrices ? "Checking…" : "Check now") { model.checkPrices(force: true) }
                        .disabled(model.checkingPrices)
                    Text("OpenAI and Anthropic receive no usage logs.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(PriceFeed.allCases, id: \.self) { feed in
                    let catalog = feed == .claude ? model.claudePrices : model.codexPrices
                    let checked = ISO8601DateFormatter().date(from: catalog.retrievedAt)
                    InfoRow(label: feed == .claude ? "Claude" : "Codex",
                            value: (model.priceFailures.contains(feed) ? "Check failed · " : "") +
                                (checked?.formatted(date: .abbreviated, time: .shortened) ?? "Bundled rates"))
                }
            }
            Section("Currency") {
                Picker("Display currency", selection: $currency) {
                    Text("USD").tag("USD"); Text("VND").tag("VND")
                }
                Picker("USD → VND rate", selection: $rateMode) {
                    Text("Automatic (online)").tag("auto"); Text("Manual").tag("manual")
                }
                .onChange(of: rateMode) { _, mode in if mode == "auto" { FXRate.shared.refreshIfStale() } }
                if rateMode == "auto" {
                    HStack {
                        Text(autoRate > 0 ? (Prefs.vndRateLine ?? "--") : "No rate fetched yet")
                            .monospacedDigit()
                        Spacer()
                        if fx.isFetching { ProgressView().controlSize(.small) }
                        Button("Refresh now") { FXRate.shared.refresh() }.disabled(fx.isFetching)
                    }
                    Text("Public reference rate from open.er-api.com (fallback: currency-api on jsDelivr), refreshed every 6 hours. Only the rate is downloaded; no usage data leaves this Mac. If it can't be reached, the manual rate below is used.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let err = fx.lastError {
                        Text(err).font(.caption).foregroundStyle(Theme.warn)
                    }
                }
                HStack {
                    Text(rateMode == "auto" ? "Manual rate (fallback)" : "Rate (VND per 1 USD)")
                    TextField("e.g. 26000", value: $vndRate, format: .number)
                        .onSubmit { vndRateSetAt = Date().timeIntervalSince1970 }
                    Button("Save") { vndRateSetAt = Date().timeIntervalSince1970 }
                }
                if rateMode == "manual" {
                    Text(vndRate > 0
                         ? "Source: entered manually · set \(Date(timeIntervalSince1970: vndRateSetAt).formatted(date: .abbreviated, time: .shortened)). No rate is fetched online in Manual mode."
                         : "No rate set — amounts stay in USD and hover shows no conversion.")
                        .font(.caption).foregroundStyle(vndRate > 0 ? Color.secondary : Theme.warn)
                }
                Text("Hover any amount to see it in the other currency (VND when showing USD, USD when showing VND).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Estimated API value vs. actual spending") {
                Text("Estimated API value = tokens from local Claude Code logs × Anthropic's published API prices, including cache reads, 5-minute and 1-hour cache writes, long-context tiers, fast mode and US data residency when the logs say so. It shows what the work would cost on the API. It is not a bill, and subscription fees are never added to it.")
                Text("Actual billed spending (usage credits, extra usage, spending caps) is not exposed to local tools for claude.ai subscriptions, so Claude Meter shows it as Not available. See Claude › Settings › Usage.")
                Text("Claude Code's own session cost (status line cost.total_cost_usd) is also a client-side estimate.")
            }
            .font(.callout)
            Section("Pricing table") {
                Picker("Provider", selection: $showCodex) {
                    Text("Claude").tag(false)
                    Text("Codex").tag(true)
                }.pickerStyle(.segmented)
                Link("Official pricing", destination: URL(string: prices.sourceURL)!)
                Table(prices.rules.filter { $0.effectiveUntil == nil }.sorted { $0.key < $1.key }.map(PricingRow.init)) {
                    TableColumn("Model", value: \.key)
                    TableColumn("Input") { Text(String(format: "$%.3g", $0.rule.standard.input)) }
                    TableColumn("Output") { Text(String(format: "$%.3g", $0.rule.standard.output)) }
                    TableColumn(showCodex ? "Write 30m" : "Write 5m") { Text($0.rule.standard.cacheWrite5m == 0 ? "—" : String(format: "$%.3g", $0.rule.standard.cacheWrite5m)) }
                    TableColumn(showCodex ? "Write 12h" : "Write 1h") { Text($0.rule.standard.cacheWrite1h == 0 ? "—" : String(format: "$%.3g", $0.rule.standard.cacheWrite1h)) }
                    TableColumn("Read") { Text(String(format: "$%.3g", $0.rule.standard.cacheRead)) }
                }
                .frame(minHeight: 220)
                Text("USD per million tokens. Models not in this table are shown as \"price unknown\" and excluded from totals rather than guessed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct PricingRow: Identifiable {
    var rule: PricingRule
    var id: String { rule.key + (rule.effectiveFrom.map { "\($0.timeIntervalSince1970)" } ?? "") }
    var key: String { rule.key }
    init(_ r: PricingRule) { rule = r }
}

// MARK: Data

struct DataSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmClear = false
    @State private var confirmReimport = false

    var body: some View {
        Form {
            Section("Storage") {
                InfoRow(label: "Database", value: model.paths.databaseURL.path)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([model.paths.appSupport])
                }
                Text("Only usage metadata is stored (model, token counts, timestamps, session id, project path). No prompts, responses or code.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Export") {
                HStack {
                    Button("Export responses as CSV…") { export(csv: true) }
                    Button("Export summary as JSON…") { export(csv: false) }
                }
            }
            Section("Maintenance") {
                Button("Rebuild aggregates (re-price history)") {
                    model.runMaintenance { await $0.rebuildCosts() }
                }
                Button("Re-import history from Claude Code logs") { confirmReimport = true }
                Button("Re-import Codex history (reads ~/.codex logs again)") {
                    let ce = model.codexEngine
                    model.statusMessage = "Working…"
                    Task { @MainActor in
                        model.statusMessage = await ce.reimportAll()
                        model.refreshCodex(full: true)
                    }
                }
                Button("Clear Claude Meter cache", role: .destructive) { confirmClear = true }
                if let msg = model.statusMessage { Text(msg).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Re-import all history?", isPresented: $confirmReimport) {
            Button("Re-import") { model.runMaintenance { await $0.reimportAll() } }
        } message: { Text("Claude Meter's database is rebuilt from your Claude Code logs. Claude Code files are only read, never changed.") }
        .confirmationDialog("Clear Claude Meter's database?", isPresented: $confirmClear) {
            Button("Clear and rebuild", role: .destructive) { model.runMaintenance { await $0.clearCache() } }
        } message: { Text("Deletes Claude Meter's own database only. Claude Code data is not touched. History older than what Claude Code still keeps on disk cannot be recovered.") }
    }

    @MainActor func export(csv: Bool) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [csv ? UTType.commaSeparatedText : UTType.json]
        panel.nameFieldStringValue = csv ? "claude-meter-responses.csv" : "claude-meter-summary.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let engine = model.engine
        Task { @MainActor in
            do {
                if csv {
                    let n = try await engine.exportCSV(Filter(), to: url)
                    model.statusMessage = "Exported \(n) rows to \(url.lastPathComponent)."
                } else {
                    try await engine.exportJSON(Filter(), to: url)
                    model.statusMessage = "Exported summary to \(url.lastPathComponent)."
                }
            } catch {
                model.statusMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }
}

// MARK: About

struct AboutSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var memory = ProcessMetrics.footprintBytes()
    @State private var cpu = ProcessMetrics.cpuSeconds()

    var diagnostics: String {
        var lines = [
            "AI Meter \(AppInfo.version) (\(AppInfo.build))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Memory footprint: \(ProcessMetrics.megabytes(memory))",
            String(format: "CPU time since launch: %.2fs over %.0f min", cpu, Date().timeIntervalSince(model.launchedAt) / 60),
            "Transcript roots: \(model.roots.joined(separator: ", "))",
            "Pricing: \(model.claudePrices.version)",
            "Integration: \(String(describing: model.integration))",
            "Quota snapshot: \(model.quota.latestCapture.map { "\($0)" } ?? "none")",
        ]
        if let s = model.stats {
            lines.append("Events: \(s.events), files: \(s.files), malformed: \(s.malformedLines), incomplete: \(s.incompleteRecords), restarts: \(s.restarts)")
        }
        if let r = model.lastReport { lines.append(String(format: "Last import: %d files read, %.0f ms", r.filesRead, r.duration * 1000)) }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading) {
                        Text("AI Meter").font(.title2.weight(.semibold))
                        Text("Version \(AppInfo.version) · Build \(AppInfo.build)").foregroundStyle(.secondary)
                        Text("Local-first usage monitor for Claude Code").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("How it works") {
                Text("• Two independent providers render into one dashboard: Codex (reads ~/.codex session logs: token_usage_record + rate_limits) and Claude (below). Each has its own actor, SQLite file and refresh cycle; one failing never stops the other.\n• Local activity: FSEvents watches ~/.claude/projects; new JSONL lines are parsed incrementally (byte offsets), de-duplicated by message/request id, and stored in a local SQLite database.\n• Account quota: Claude Code's status-line JSON (rate_limits) captured by an opt-in helper.\n• Costs: bundled, versioned Anthropic price list applied per response.")
                    .font(.callout)
                Link("Status line docs", destination: URL(string: "https://code.claude.com/docs/en/statusline")!)
                Link("Usage limits (Claude Help Center)", destination: URL(string: "https://support.claude.com/en/articles/11647753-how-do-usage-and-length-limits-work")!)
                Link("API pricing", destination: URL(string: "https://platform.claude.com/docs/en/about-claude/pricing")!)
            }
            Section("Diagnostics") {
                Text(diagnostics).font(.caption.monospaced()).textSelection(.enabled)
                HStack {
                    Button("Refresh") { memory = ProcessMetrics.footprintBytes(); cpu = ProcessMetrics.cpuSeconds() }
                    Button("Copy diagnostics") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(diagnostics, forType: .string)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
