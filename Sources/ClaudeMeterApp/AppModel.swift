import Foundation
import AppKit
import SwiftUI
import ClaudeMeterCore

/// UI state. All mutation happens on the main actor; heavy work goes to `MeterEngine`.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // Account quota (from Claude Code status-line snapshots)
    @Published private(set) var quota: QuotaSummary = .empty
    @Published private(set) var snapshots: [TelemetrySnapshot] = []
    // Local activity (from transcripts)
    @Published private(set) var totals: UsageRow?
    @Published private(set) var models: [UsageRow] = []
    @Published private(set) var activeSessions: [UsageRow] = []
    @Published private(set) var recentSessions: [UsageRow] = []
    @Published private(set) var latestEvent: UsageStore.LatestEvent?
    @Published private(set) var stats: UsageStore.Stats?
    @Published private(set) var lastReport: ImportReport?
    @Published private(set) var lastLocalUpdate: Date?
    @Published private(set) var roots: [String] = []
    @Published private(set) var engineError: String?
    @Published private(set) var isRefreshing = false
    @Published private(set) var integration: IntegrationStatus = .notInstalled(existingCommand: nil)
    @Published private(set) var now = Date()
    @Published var popoverRange: RangePreset {
        didSet { UserDefaults.standard.set(popoverRange.rawValue, forKey: Prefs.popoverRange); refresh() }
    }
    @Published var statusMessage: String?
    @Published var hotKeyStatus: String = ""
    /// Latest snapshot read from claude.ai/settings/usage (account-wide: includes app/web usage and Fable).
    @Published private(set) var webSnapshot: TelemetrySnapshot?
    @Published private(set) var webUsageState: ClaudeWebUsageController.State = .off

    func webUsageStateChanged() { webUsageState = ClaudeWebUsageController.shared.state }

    /// Claude Code is running the status line but sends no rate_limits (API key / gateway login,
    /// or a Claude Code build that dropped the field). nil when that is not the case.
    var statusLineWithoutLimitsSince: Date? {
        let sl = snapshots.filter { $0.sessionId != "claude-web-usage" }
        guard let newest = sl.first, !newest.hasRateLimits, now.timeIntervalSince(newest.capturedAt) < 86_400 else { return nil }
        return sl.first { $0.hasRateLimits }?.capturedAt ?? newest.capturedAt
    }

    // Selected dashboard (Codex = Benny, Claude = Clarry)
    @Published var provider: Provider {
        didSet { UserDefaults.standard.set(provider.rawValue, forKey: Prefs.provider) }
    }
    // Codex provider state — fully independent of the Claude state above.
    @Published private(set) var codexQuota: QuotaSummary = .empty
    @Published private(set) var codexSnapshot: CodexQuotaSnapshot?
    @Published private(set) var codexToday: UsageRow?
    @Published private(set) var codex7d: UsageRow?
    @Published private(set) var codexAll: UsageRow?
    @Published private(set) var codexModels: [UsageRow] = []
    @Published private(set) var codexSessions: [UsageRow] = []
    @Published private(set) var codexStats: UsageStore.Stats?
    @Published private(set) var codexReport: ImportReport?
    @Published private(set) var codexLastUpdate: Date?
    @Published private(set) var codexError: String?
    @Published private(set) var codexRoots: [String] = []
    @Published private(set) var codexLedger: CodexLedger?
    @Published private(set) var codexLedgerEstimate: CodexLedgerEstimate?
    @Published private(set) var codexLiveSnapshot: CodexQuotaSnapshot?
    @Published private(set) var codexLogSnapshot: CodexQuotaSnapshot?
    @Published private(set) var codexLiveStatus: String = "Live check not run yet"
    private var liveTimer: Timer?
    private var liveInFlight = false
    @Published private(set) var isRefreshingCodex = false
    @Published var codexModelsRange: RangePreset {
        didSet { UserDefaults.standard.set(codexModelsRange.rawValue, forKey: Prefs.codexModelsRange); refreshCodex() }
    }
    let codexPaths = CodexPaths.current()
    let codexEngine: CodexEngine
    private var codexQueued = false
    private var codexFullQueued = false
    private var pendingCodexPaths = Set<String>()

    private(set) var paths: MeterPaths
    let engine: MeterEngine
    private var watcher: FileWatcher?
    private var timer: Timer?
    private var clockTimer: Timer?
    private var pendingPaths = Set<String>()
    private var debounceTask: Task<Void, Never>?
    private var codexDebounce: Task<Void, Never>?
    private var refreshQueued = false
    private var fullPassQueued = false
    private var wakeObserver: NSObjectProtocol?
    private var started = false
    let launchedAt = Date()

    static let activeWindow: TimeInterval = 10 * 60

    private init() {
        Prefs.registerDefaults()
        Prefs.migrate()
        let extra = UserDefaults.standard.string(forKey: Prefs.extraClaudeDir) ?? ""
        let p = MeterPaths.current(extraConfigDirs: extra.isEmpty ? [] : [extra])
        paths = p
        engine = MeterEngine(paths: p)
        popoverRange = RangePreset(rawValue: UserDefaults.standard.string(forKey: Prefs.popoverRange) ?? "") ?? .today
        provider = Provider(rawValue: UserDefaults.standard.string(forKey: Prefs.provider) ?? "") ?? .claude
        codexModelsRange = RangePreset(rawValue: UserDefaults.standard.string(forKey: Prefs.codexModelsRange) ?? "") ?? .last7d
        codexEngine = CodexEngine(paths: CodexPaths.current(), dbPath: p.appSupport.appendingPathComponent("codex-usage.sqlite").path)
    }

    @Published private(set) var claudePrices = PricingCatalog.bundled
    @Published private(set) var codexPrices = PricingCatalog.openAI
    @Published private(set) var priceFailures = Set<PriceFeed>()
    @Published private(set) var checkingPrices = false
    private var retryAfter = Date.distantPast

    private func priceFile(_ feed: PriceFeed) -> URL {
        paths.appSupport.appendingPathComponent("prices-\(feed.rawValue).json")
    }

    private func setPrices(_ prices: PricingCatalog, for feed: PriceFeed) {
        if feed == .claude { claudePrices = prices } else { codexPrices = prices }
    }

    func checkPrices(force: Bool = false) {
        guard !checkingPrices, force || (Date() >= retryAfter && UserDefaults.standard.bool(forKey: "autoPrices")) else { return }
        retryAfter = Date().addingTimeInterval(3600)
        let feeds = PriceFeed.allCases.filter { feed in
            let last = feed == .claude ? claudePrices.retrievedAt : codexPrices.retrievedAt
            return force || Date().timeIntervalSince(ISO8601DateFormatter().date(from: last) ?? .distantPast) >= 86400
        }
        guard !feeds.isEmpty else { return }
        checkingPrices = true
        Task {
            defer { checkingPrices = false }
            for feed in feeds {
                do {
                    let rules = try await feed.fetch()
                    let old = feed == .claude ? claudePrices : codexPrices
                    let updated = old.merging(rules, now: Date())
                    try JSONEncoder().encode(updated).write(to: priceFile(feed), options: .atomic)
                    setPrices(updated, for: feed)
                    priceFailures.remove(feed)
                    if old.version != updated.version {
                        if feed == .claude { refresh(full: true) } else { refreshCodex(full: true) }
                    }
                } catch { priceFailures.insert(feed) }
            }
        }
    }

    // MARK: lifecycle

    func start() {
        guard !started else { return }
        started = true
        UserDefaults.standard.register(defaults: ["autoPrices": true])
        for feed in PriceFeed.allCases {
            if let data = try? Data(contentsOf: priceFile(feed)),
               let cached = try? JSONDecoder().decode(PricingCatalog.self, from: data),
               cached.sourceURL == feed.base.sourceURL, !cached.rules.isEmpty {
                setPrices(cached, for: feed)
            }
        }
        applyTheme()
        Notifier.shared.setUp()
        updateIntegrationStatus()
        startWatching()
        scheduleTimers()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh(full: true); self?.refreshCodex(full: true); self?.checkCodexLive() }
        }
        refresh(full: true)
        refreshCodex(full: true)
        ClaudeWebUsageController.shared.onSnapshot = { [weak self] snap in
            guard let self else { return }
            self.webSnapshot = snap
            try? TelemetryStore(directory: self.paths.telemetryDir).write(snap)   // last-known-valid across restarts
            self.now = Date()
            self.recomputeQuota()
        }
        ClaudeWebUsageController.shared.start()
        FXRate.shared.start()
        checkPrices()
        scheduleLiveTimer()
        checkCodexLive()
        Task { await engine.pruneTelemetry() }
    }

    func stop() {
        watcher?.stop()
        timer?.invalidate()
        clockTimer?.invalidate()
        liveTimer?.invalidate()
    }

    private func startWatching() {
        watcher?.stop()
        var watchPaths = paths.transcriptRoots.map(\.path)
        try? FileManager.default.createDirectory(at: paths.telemetryDir, withIntermediateDirectories: true)
        watchPaths.append(paths.telemetryDir.path)
        if Prefs.codexEnabledValue { watchPaths.append(contentsOf: codexPaths.roots.map(\.path)) }
        // If Claude Code has never run, watch its config dir so the first session is noticed.
        for dir in paths.claudeConfigDirs where FileManager.default.fileExists(atPath: dir.path) {
            if !watchPaths.contains(where: { $0.hasPrefix(dir.path) }) { watchPaths.append(dir.path) }
        }
        let w = FileWatcher(paths: watchPaths, latency: 1.0) { [weak self] changed in
            Task { @MainActor in self?.filesChanged(changed) }
        }
        w.start()
        watcher = w
    }

    func scheduleTimers() {
        timer?.invalidate()
        let auto = UserDefaults.standard.bool(forKey: Prefs.autoRefresh)
        if auto {
            let interval = TimeInterval(max(15, UserDefaults.standard.integer(forKey: Prefs.reconcileSeconds)))
            let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh(full: true); self?.refreshCodex(full: true) }
            }
            t.tolerance = interval * 0.25  // let macOS coalesce wake-ups
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        if clockTimer == nil {
            // Re-evaluates countdowns, staleness and resets without touching disk.
            let c = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            c.tolerance = 10
            RunLoop.main.add(c, forMode: .common)
            clockTimer = c
        }
    }

    private func tick() {
        checkPrices()
        now = Date()
        recomputeQuota()
    }

    // MARK: refresh

    private func filesChanged(_ changed: [String]) {
        let telemetryPrefix = paths.telemetryDir.path
        let codexPrefix = codexPaths.codexHome.path
        let codexChanged = changed.filter { $0.hasPrefix(codexPrefix) && $0.hasSuffix(".jsonl") }
        if !codexChanged.isEmpty {
            pendingCodexPaths.formUnion(codexChanged)
            codexDebounce?.cancel()
            codexDebounce = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                let paths = Array(self.pendingCodexPaths); self.pendingCodexPaths.removeAll()
                self.refreshCodex(changed: paths)
            }
        }
        let changed = changed.filter { !$0.hasPrefix(codexPrefix) }
        if changed.isEmpty { return }
        var transcriptChanged = false
        var telemetryChanged = false
        for p in changed {
            if p.hasPrefix(telemetryPrefix) { telemetryChanged = true }
            else if p.hasSuffix(".jsonl") { pendingPaths.insert(p); transcriptChanged = true }
            else { fullPassQueued = true }  // new folder or unknown event → reconcile
        }
        if telemetryChanged || transcriptChanged || fullPassQueued {
            debounceTask?.cancel()
            debounceTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled else { return }
                self.flushPending()
            }
        }
    }

    private func flushPending() {
        if fullPassQueued {
            fullPassQueued = false
            pendingPaths.removeAll()
            refresh(full: true)
        } else {
            let paths = Array(pendingPaths)
            pendingPaths.removeAll()
            refresh(changed: paths)
        }
    }

    /// Manual or periodic refresh. `full` stats every transcript; otherwise only `changed`.
    func refresh(full: Bool = false, changed: [String] = []) {
        if full {
            let extra = UserDefaults.standard.string(forKey: Prefs.extraClaudeDir) ?? ""
            let fresh = MeterPaths.current(extraConfigDirs: extra.isEmpty ? [] : [extra])
            if fresh.claudeConfigDirs != paths.claudeConfigDirs {
                paths = fresh
                let p = fresh
                Task { await engine.updatePaths(p); self.startWatching(); self.updateIntegrationStatus() }
            }
        }
        if isRefreshing { refreshQueued = true; if full { fullPassQueued = true }; return }
        isRefreshing = true
        let filter = Filter(range: popoverRange.range(now: Date()), claudeOnly: Prefs.claudeOnly)
        let retention = UserDefaults.standard.integer(forKey: Prefs.retentionDays)
        let changedArg: [String]? = full ? nil : changed
        Task {
            let r = await engine.refresh(catalog: claudePrices, changed: changedArg, popover: filter,
                                         activeWindow: Self.activeWindow, retentionDays: retention)
            self.apply(r)
            self.isRefreshing = false
            if self.refreshQueued {
                self.refreshQueued = false
                let full = self.fullPassQueued
                self.fullPassQueued = false
                self.refresh(full: full)
            }
        }
    }

    private func apply(_ r: RefreshResult) {
        engineError = r.error ?? r.report.flatMap { $0.errors.isEmpty ? nil : $0.errors.prefix(3).joined(separator: "\n") }
        totals = r.totals
        models = r.models
        activeSessions = r.activeSessions
        recentSessions = r.recentSessions
        latestEvent = r.latestEvent
        stats = r.stats
        roots = r.roots
        if let report = r.report { lastReport = report; lastLocalUpdate = r.finishedAt }
        snapshots = r.snapshots
        now = Date()
        recomputeQuota()
    }

    private func recomputeQuota() {
        // Status-line snapshots and the claude.ai usage page measure the same account limits: newest wins per window.
        let all = snapshots + (webSnapshot.map { [$0] } ?? [])
        let q = QuotaEvaluator.summarize(all, now: now, staleAfter: Prefs.staleAfter)
        if q != quota { quota = q }
        Notifier.shared.evaluate(quota: q, now: now, provider: .claude)
        recomputeCodexQuota()
    }

    private func recomputeCodexQuota() {
        let cq = codexSnapshot.map { QuotaEvaluator.summarize([$0.asTelemetry()], now: now, staleAfter: Prefs.staleAfter) } ?? .empty
        if cq != codexQuota { codexQuota = cq }
        if Prefs.codexEnabledValue { Notifier.shared.evaluate(quota: cq, now: now, provider: .codex) }
    }

    // MARK: Codex refresh (independent lifecycle; errors never block the Claude side)

    func refreshCodex(full: Bool = false, changed: [String] = []) {
        guard Prefs.codexEnabledValue else { return }
        if isRefreshingCodex { codexQueued = true; if full { codexFullQueued = true }; return }
        isRefreshingCodex = true
        let range = codexModelsRange.range(now: Date())
        let arg: [String]? = full ? nil : changed
        Task {
            let r = await codexEngine.refresh(catalog: codexPrices, changed: arg, modelsRange: range)
            self.codexError = r.error ?? r.report.flatMap { $0.errors.isEmpty ? nil : $0.errors.prefix(3).joined(separator: "\n") }
            self.codexRoots = r.roots
            if r.error == nil {
                if let q = r.quota { self.codexLogSnapshot = q }   // keep last-known-valid snapshot
                self.mergeCodexSnapshots()
                self.codexToday = r.today; self.codex7d = r.last7d; self.codexAll = r.allTime
                self.codexModels = r.models; self.codexSessions = r.recentSessions; self.codexStats = r.stats
                if let l = r.ledger { self.codexLedger = l; self.codexLedgerEstimate = r.ledgerEstimate }   // keep last-known-valid if DB is busy
                if let rep = r.report { self.codexReport = rep; self.codexLastUpdate = r.finishedAt }
            }
            self.now = Date()
            self.recomputeCodexQuota()
            self.isRefreshingCodex = false
            if self.codexQueued {
                self.codexQueued = false
                let f = self.codexFullQueued; self.codexFullQueued = false
                self.refreshCodex(full: f)
            }
        }
    }

    /// Newest official snapshot wins (live App Server vs provider-reported log entry).
    private func mergeCodexSnapshots() {
        let all = [codexLiveSnapshot, codexLogSnapshot].compactMap { $0 }
        codexSnapshot = all.max { $0.capturedAt < $1.capturedAt }
    }

    var codexLiveAllowed: Bool {
        switch UserDefaults.standard.string(forKey: Prefs.codexLiveMode) ?? "auto" {
        case "off": return false
        case "always": return true
        default: return !codexMeterRunning   // avoid two apps polling the same server
        }
    }

    func checkCodexLive(force: Bool = false) {
        guard Prefs.codexEnabledValue, !liveInFlight, force || codexLiveAllowed else {
            if !codexLiveAllowed && !force {
                codexLiveStatus = (UserDefaults.standard.string(forKey: Prefs.codexLiveMode) == "off")
                    ? "Live check off (Settings)" : "Live check paused: Codex Meter is running and already polls the server"
            }
            return
        }
        liveInFlight = true
        Task {
            let r = await codexEngine.fetchLive()
            switch r {
            case .success(let s):
                self.codexLiveSnapshot = s
                self.codexLiveStatus = "Live · Codex App Server · \(s.capturedAt.formatted(date: .omitted, time: .standard))"
            case .failure(let f):
                self.codexLiveStatus = f.description
            }
            self.liveInFlight = false
            self.mergeCodexSnapshots()
            self.now = Date()
            self.recomputeCodexQuota()
        }
    }

    func scheduleLiveTimer() {
        liveTimer?.invalidate()
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkCodexLive() }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        liveTimer = t
    }

    func refreshSelected() {
        switch provider {
        case .claude: refresh(full: true); ClaudeWebUsageController.shared.refresh()
        case .codex: refreshCodex(full: true); checkCodexLive(force: true)
        }
    }

    var codexMeterRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "local.henry.codexmeter" }
    }

    // MARK: derived state for views

    /// Newest status-line snapshot (any session).
    var latestSnapshot: TelemetrySnapshot? { snapshots.first }

    /// Sessions whose status line reported within the active window.
    var liveSnapshots: [TelemetrySnapshot] {
        snapshots.filter { now.timeIntervalSince($0.capturedAt) < Self.activeWindow }
    }

    var hasQuotaSource: Bool { quota.latestCapture != nil }

    var menuBarText: String {
        let d = UserDefaults.standard
        if d.bool(forKey: Prefs.hidePercentages) { return "" }
        let mode = MenuBarMode(rawValue: d.string(forKey: Prefs.menuBarMode) ?? "") ?? .followTab
        let remaining = d.string(forKey: Prefs.quotaDisplay) == "remaining"
        func fmt(_ s: QuotaState) -> String {
            let suffix = remaining ? " left" : ""
            switch s {
            case .current(let p, _, _): return Formatters.percent(remaining ? max(0, 100 - p) : p) + suffix
            case .stale(let p, _, _): return "~" + Formatters.percent(remaining ? max(0, 100 - p) : p) + suffix
            default: return "--"
            }
        }
        func line(_ name: String, _ q: QuotaSummary) -> String { "\(name) · 5h \(fmt(q.fiveHour)) · W \(fmt(q.sevenDay))" }
        func short(_ q: QuotaSummary) -> String {
            let a = fmt(q.fiveHour).replacingOccurrences(of: " left", with: "")
            let b = fmt(q.sevenDay).replacingOccurrences(of: " left", with: "")
            return "\(a)/\(b)"
        }
        switch mode {
        case .followTab: return provider == .codex ? line("Codex", codexQuota) : line("Claude", quota)
        case .aiCompact: return "AI Meter"
        case .codexFocus: return line("Codex", codexQuota)
        case .claudeFocus: return line("Claude", quota)
        case .dual: return "Cx \(short(codexQuota)) · Cl \(short(quota))" + (remaining ? " left" : "")
        case .iconOnly: return ""
        case .fiveHour: return "5h \(fmt(quota.fiveHour))"
        case .weekly: return "7d \(fmt(quota.sevenDay))"
        case .both: return "5h \(fmt(quota.fiveHour)) · 7d \(fmt(quota.sevenDay))"
        case .compact:
            let a = fmt(quota.fiveHour).replacingOccurrences(of: "%", with: "")
            let b = fmt(quota.sevenDay).replacingOccurrences(of: "%", with: "")
            return "\(a)|\(b)"
        case .model:
            if let m = latestSnapshot?.modelId ?? latestEvent?.model { return ModelNormalizer.shortName(m) }
            return "--"
        }
    }

    var menuBarSymbol: String {
        let q = provider == .codex ? codexQuota : quota
        guard let p = q.fiveHour.percent ?? q.sevenDay.percent else { return "gauge.with.dots.needle.0percent" }
        switch p {
        case ..<20: return "gauge.with.dots.needle.0percent"
        case ..<45: return "gauge.with.dots.needle.33percent"
        case ..<60: return "gauge.with.dots.needle.50percent"
        case ..<85: return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }

    // MARK: settings actions

    func applyTheme() {
        let theme = AppTheme(rawValue: UserDefaults.standard.string(forKey: Prefs.theme) ?? "") ?? .system
        switch theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func reloadPaths() {
        let extra = UserDefaults.standard.string(forKey: Prefs.extraClaudeDir) ?? ""
        paths = MeterPaths.current(extraConfigDirs: extra.isEmpty ? [] : [extra])
        let p = paths
        Task {
            await engine.updatePaths(p)
            self.startWatching()
            self.updateIntegrationStatus()
            self.refresh(full: true)
        }
    }

    var integrations: [StatusLineIntegration] {
        let dirs = paths.existingConfigDirs
        return dirs.isEmpty ? [StatusLineIntegration(paths: paths)] : dirs.map { StatusLineIntegration(paths: paths, configDir: $0) }
    }

    /// Profiles (e.g. ~/.claude, ~/.claude-pro) and whether each has the integration.
    @Published private(set) var profileStatus: [(String, Bool)] = []

    func updateIntegrationStatus() {
        let all = integrations.map { ($0, $0.status()) }
        profileStatus = all.map { (i, s) in
            let installed: Bool = { if case .installed = s { return true }; return false }()
            return ((i.settingsURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath, installed)
        }
        // Report "installed" only when every profile has it, so the Enable button stays usable.
        if let missing = all.first(where: { if case .installed = $0.1 { return false }; return true }) {
            integration = missing.1
        } else {
            integration = all.first?.1 ?? .notInstalled(existingCommand: nil)
        }
    }

    var bundledHelperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/claude-meter-statusline")
    }

    func installIntegration() {
        do {
            for i in integrations { try i.install(helperSource: bundledHelperURL) }
            statusMessage = "Integration enabled for \(integrations.count) Claude profile(s). Quota appears after Claude Code's next response."
        } catch {
            statusMessage = "Could not enable integration: \(error)"
        }
        updateIntegrationStatus()
    }

    func uninstallIntegration() {
        do {
            var outcome: StatusLineIntegration.UninstallOutcome = .nothingToDo
            for i in integrations { let o = try i.uninstall(); if o != .nothingToDo { outcome = o } }
            switch outcome {
            case .restored: statusMessage = "Integration removed. Your previous status line was restored."
            case .removedOurs: statusMessage = "Integration removed. Claude Code has no custom status line now (as before)."
            case .leftUserChangeAlone: statusMessage = "Your status line was changed after install, so it was left untouched."
            case .nothingToDo: statusMessage = "Integration was not installed."
            }
        } catch {
            statusMessage = "Could not remove integration: \(error)"
        }
        updateIntegrationStatus()
    }

    func runMaintenance(_ action: @escaping @Sendable (MeterEngine) async -> String) {
        statusMessage = "Working…"
        Task {
            let msg = await action(engine)
            self.statusMessage = msg
            self.refresh(full: true)
        }
    }
}
