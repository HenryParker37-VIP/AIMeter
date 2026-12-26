import Foundation
import ClaudeMeterCore

/// UserDefaults keys and defaults. Views bind with @AppStorage(Prefs.x).
enum Prefs {
    static let menuBarMode = "menuBarMode"
    static let hidePercentages = "hidePercentages"
    static let theme = "theme"
    static let openAnalyticsAtLaunch = "openAnalyticsAtLaunch"
    static let notificationsEnabled = "notificationsEnabled"
    static let notifyFiveHour = "notifyFiveHour"
    static let notifyWeekly = "notifyWeekly"
    static let notifyOtherWindows = "notifyOtherWindows"
    static let notifyReset = "notifyReset"
    static let thresholds = "thresholds"
    static let autoRefresh = "autoRefresh"
    static let reconcileSeconds = "reconcileSeconds"
    static let staleMinutes = "staleMinutes"
    static let retentionDays = "retentionDays"
    static let currency = "currency"
    static let vndRate = "vndRate"
    static let vndRateSetAt = "vndRateSetAt"
    static let vndRateMode = "vndRateMode"        // auto (online, default) | manual
    static let vndAutoRate = "vndAutoRate"
    static let vndAutoRateAt = "vndAutoRateAt"
    static let vndAutoSource = "vndAutoSource"
    static let extraClaudeDir = "extraClaudeDir"
    static let popoverRange = "popoverRange"
    static let popoverTab = "popoverTab"
    static let includeNonClaude = "includeNonClaude"
    static let provider = "provider"
    static let codexEnabled = "codexEnabled"
    static let quotaDisplay = "quotaDisplay"          // "used" | "remaining" (menu bar)
    static let notifyCodex = "notifyCodex"
    static let notifyClaude = "notifyClaude"
    static let quietMode = "quietMode"
    static let notifyCooldownMinutes = "notifyCooldownMinutes"
    static let codexModelsRange = "codexModelsRange"
    static let codexLiveMode = "codexLiveMode"   // auto | always | off
    static let hotKeyEnabled = "hotKeyEnabled"
    static let claudeWebUsage = "claudeWebUsage"
    static var claudeOnly: Bool { !UserDefaults.standard.bool(forKey: includeNonClaude) }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            menuBarMode: MenuBarMode.followTab.rawValue,
            hidePercentages: false,
            theme: AppTheme.system.rawValue,
            openAnalyticsAtLaunch: false,
            notificationsEnabled: true,
            notifyFiveHour: true,
            notifyWeekly: true,
            notifyOtherWindows: true,
            notifyReset: true,
            thresholds: "75,90,100",
            autoRefresh: true,
            reconcileSeconds: 60,
            staleMinutes: 15,
            retentionDays: 0,
            currency: "USD",
            vndRate: 0.0,
            vndRateSetAt: 0.0,
            vndRateMode: "auto",
            vndAutoRate: 0.0,
            vndAutoRateAt: 0.0,
            vndAutoSource: "",
            extraClaudeDir: "",
            popoverRange: RangePreset.today.rawValue,
            popoverTab: "overview",
            includeNonClaude: false,
            provider: Provider.claude.rawValue,
            codexEnabled: true,
            quotaDisplay: "remaining",
            notifyCodex: true,
            notifyClaude: true,
            quietMode: false,
            notifyCooldownMinutes: 30,
            codexModelsRange: RangePreset.last7d.rawValue,
            codexLiveMode: "auto",
            hotKeyEnabled: true,
            claudeWebUsage: false,
        ])
    }

    static var d: UserDefaults { .standard }

    static var thresholdList: [Int] {
        (d.string(forKey: thresholds) ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.sorted()
    }

    static var showRemaining: Bool { d.string(forKey: quotaDisplay) != "used" }

    /// 2.5: switch everyone to "remaining" once (Codex-style), keeping later manual choices.
    static func migrate() {
        if !d.bool(forKey: "migrated_remaining_2_5") {
            d.set("remaining", forKey: quotaDisplay)
            d.set(true, forKey: "migrated_remaining_2_5")
        }
    }

    static var codexEnabledValue: Bool { d.bool(forKey: codexEnabled) }

    static var staleAfter: TimeInterval { Double(max(1, d.integer(forKey: staleMinutes))) * 60 }

    /// VND per 1 USD. Auto mode: last online rate (manual rate as fallback). Manual mode: manual rate only.
    static var vndRateValue: Double? {
        let manual = d.double(forKey: vndRate)
        if d.string(forKey: vndRateMode) == "manual" { return manual > 0 ? manual : nil }
        let auto = d.double(forKey: vndAutoRate)
        if auto > 0 { return auto }
        return manual > 0 ? manual : nil
    }

    /// "1 USD = 26.312 ₫ · open.er-api.com · 21 Nov 2026 11:20", or nil when no rate is known.
    static var vndRateLine: String? {
        guard let r = vndRateValue else { return nil }
        let rate = "1 USD = " + Formatters.money(1, currency: "VND", vndRate: r)
        let usingAuto = d.string(forKey: vndRateMode) != "manual" && d.double(forKey: vndAutoRate) > 0
        if usingAuto {
            let at = Date(timeIntervalSince1970: d.double(forKey: vndAutoRateAt)).formatted(date: .abbreviated, time: .shortened)
            return "\(rate) · \(d.string(forKey: vndAutoSource) ?? "online") · \(at)"
        }
        return "\(rate) · entered manually"
    }

    static func money(_ usd: Double) -> String {
        Formatters.money(usd, currency: d.string(forKey: currency) ?? "USD", vndRate: vndRateValue)
    }
}

enum Provider: String, CaseIterable, Identifiable, Sendable {
    case codex, claude
    var id: String { rawValue }
    var title: String { self == .codex ? "Codex" : "Claude" }
    var agent: String { self == .codex ? "Benny" : "Clarry" }
}

enum MenuBarMode: String, CaseIterable, Identifiable {
    case followTab, aiCompact, codexFocus, claudeFocus, dual
    case iconOnly, fiveHour, weekly, both, model, compact   // Claude-only styles (v1.x)
    var id: String { rawValue }
    var title: String {
        switch self {
        case .followTab: return "Follow selected tab"
        case .aiCompact: return "Compact (AI Meter)"
        case .codexFocus: return "Codex focus (Codex · 5h · W)"
        case .claudeFocus: return "Claude focus (Claude · 5h · W)"
        case .dual: return "Dual (Codex + Claude)"
        case .iconOnly: return "Icon only"
        case .fiveHour: return "Claude: 5-hour usage"
        case .weekly: return "Claude: weekly usage"
        case .both: return "Claude: 5-hour + weekly"
        case .model: return "Claude: current model"
        case .compact: return "Claude: compact (42|26)"
        }
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}
