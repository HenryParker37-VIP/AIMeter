import Foundation
import UserNotifications
import ClaudeMeterCore

/// Native notifications for quota thresholds and window resets.
/// Fires only on fresh, official data and never repeats within one quota cycle.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private let announcedKey = "announcedThresholds"   // [cycleKey: threshold]
    private let resetsKey = "announcedResets"          // [cycleKey: epoch]
    private var authorized: Bool?

    func setUp() {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            let ok = status == .authorized || status == .provisional
            Task { @MainActor in
                Notifier.shared.authorized = ok
                if status == .notDetermined && UserDefaults.standard.bool(forKey: Prefs.notificationsEnabled) {
                    Notifier.shared.requestAuthorization()
                }
            }
        }
    }

    func requestAuthorization(_ done: (@Sendable (Bool) -> Void)? = nil) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in
                Notifier.shared.authorized = granted
                done?(granted)
            }
        }
    }

    func evaluate(quota: QuotaSummary, now: Date, provider: Provider) {
        let d = UserDefaults.standard
        guard d.bool(forKey: Prefs.notificationsEnabled), !d.bool(forKey: Prefs.quietMode) else { return }
        guard d.bool(forKey: provider == .codex ? Prefs.notifyCodex : Prefs.notifyClaude) else { return }
        let name = provider.title
        let cooldown = TimeInterval(max(0, d.integer(forKey: Prefs.notifyCooldownMinutes))) * 60
        var lastPosted = (d.dictionary(forKey: "lastPostedAt") as? [String: Double]) ?? [:]
        let thresholds = Prefs.thresholdList
        var announced = (d.dictionary(forKey: announcedKey) as? [String: Int]) ?? [:]
        var resets = (d.dictionary(forKey: resetsKey) as? [String: Double]) ?? [:]
        var changed = false

        var windows: [(String, String, QuotaState, Bool)] = [
            ("five_hour", "5-hour", quota.fiveHour, d.bool(forKey: Prefs.notifyFiveHour)),
            ("seven_day", "Weekly", quota.sevenDay, d.bool(forKey: Prefs.notifyWeekly)),
        ]
        for o in quota.others {
            windows.append((o.window.id, o.window.label, o.state, d.bool(forKey: Prefs.notifyOtherWindows)))
        }

        for (id, label, state, enabled) in windows where enabled {
            switch state {
            case .current(let pct, let resetsAt, _):
                // Thresholds only on fresh data; stale snapshots never alert.
                let key = provider.rawValue + ":" + AlertPlanner.cycleKey(windowId: id, resetsAt: resetsAt)
                if let t = AlertPlanner.thresholdToAnnounce(percent: pct, thresholds: thresholds, alreadyAnnounced: announced[key]) {
                    announced[key] = t
                    changed = true
                    // Cooldown per provider+window (the 100% alert always goes through).
                    let cdKey = provider.rawValue + ":" + id
                    if t < 100, let last = lastPosted[cdKey], now.timeIntervalSince1970 - last < cooldown { continue }
                    lastPosted[cdKey] = now.timeIntervalSince1970
                    let remaining = max(0, 100 - pct)
                    var body = "\(name) \(label.lowercased()) usage: \(Formatters.percent(pct)) used · \(Formatters.percent(remaining)) remaining."
                    if let r = resetsAt { body += " Resets in \(Formatters.countdown(to: r, now: now))." }
                    post(id: "threshold-\(key)-\(t)", title: t >= 100 ? "\(name) limit reached" : "\(name) \(label.lowercased()): \(Formatters.percent(remaining)) left", body: body)
                }
            case .reset(let at, _):
                guard d.bool(forKey: Prefs.notifyReset) else { continue }
                // Evidence: Claude's own resets_at timestamp has passed. Only announce recent resets.
                let key = provider.rawValue + ":" + AlertPlanner.cycleKey(windowId: id, resetsAt: at)
                if resets[key] == nil && now.timeIntervalSince(at) < 30 * 60 {
                    resets[key] = at.timeIntervalSince1970
                    changed = true
                    post(id: "reset-\(key)", title: "\(name) usage window has reset.",
                         body: "\(label) reset at \(at.formatted(date: .omitted, time: .shortened)) (official reset time). New values appear after \(name)'s next response.")
                }
            default:
                break
            }
        }
        if changed {
            // Keep the stores small.
            if announced.count > 200 { announced = Dictionary(uniqueKeysWithValues: announced.sorted { $0.key > $1.key }.prefix(100).map { ($0.key, $0.value) }) }
            if resets.count > 200 { resets = Dictionary(uniqueKeysWithValues: resets.sorted { $0.value > $1.value }.prefix(100).map { ($0.key, $0.value) }) }
            d.set(announced, forKey: announcedKey)
            d.set(lastPosted, forKey: "lastPostedAt")
            d.set(resets, forKey: resetsKey)
        }
    }

    func post(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    func sendTest() {
        requestAuthorization { granted in
            Task { @MainActor in
                if granted {
                    Notifier.shared.post(id: "test-\(UUID().uuidString)", title: "Claude Meter",
                                         body: "Notifications are working. This is a test, not real usage data.")
                }
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
