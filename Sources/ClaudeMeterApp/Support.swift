import SwiftUI
import AppKit
import ServiceManagement
import ClaudeMeterCore

// MARK: - Visual identity

enum Theme {
    /// Warm "ember" accent — Claude Meter's own identity, not a copy of Claude's palette.
    static let accent = Color(red: 0.90, green: 0.53, blue: 0.36)
    static let accentDeep = Color(red: 0.78, green: 0.40, blue: 0.27)
    static let calm = Color(red: 0.42, green: 0.72, blue: 0.58)
    static let warn = Color(red: 0.93, green: 0.70, blue: 0.30)
    static let danger = Color(red: 0.89, green: 0.37, blue: 0.34)

    static func color(for severity: QuotaSeverity) -> Color {
        switch severity {
        case .normal: return calm
        case .warning: return warn
        case .critical: return danger
        }
    }

    static func color(percent: Double?) -> Color {
        guard let p = percent else { return .secondary }
        return color(for: QuotaEvaluator.severity(p))
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            )
    }
}

struct MeterBar: View {
    var fraction: Double?
    var color: Color
    var height: CGFloat = 7

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                if let f = fraction {
                    Capsule()
                        .fill(LinearGradient(colors: [color.opacity(0.75), color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(height, geo.size.width * min(max(f, 0), 1)))
                        .animation(.easeOut(duration: 0.4), value: f)
                }
            }
        }
        .frame(height: height)
        .accessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "unavailable")
    }
}

struct Pill: View {
    var text: String
    var color: Color = .secondary
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
    }
}

struct InfoRow: View {
    var label: String
    var value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.callout)
    }
}

// MARK: - Windows (managed manually so nothing opens at launch unexpectedly)

@MainActor
final class WindowManager {
    static let shared = WindowManager()
    private var windows: [String: NSWindow] = [:]

    func show<V: View>(id: String, title: String, size: NSSize, minSize: NSSize, @ViewBuilder content: () -> V) {
        if let w = windows[id] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let root = content().environmentObject(AppModel.shared)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = title
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.minSize = minSize
        w.contentView = NSHostingView(rootView: root)
        w.setContentSize(size)
        w.center()
        w.setFrameAutosaveName("ClaudeMeter.\(id)")
        windows[id] = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showAnalytics() {
        show(id: "analytics", title: "AI Meter — Analytics", size: NSSize(width: 1040, height: 720),
             minSize: NSSize(width: 820, height: 560)) { AnalyticsView() }
    }

    func showSettings() {
        show(id: "settings", title: "AI Meter Settings", size: NSSize(width: 640, height: 560),
             minSize: NSSize(width: 560, height: 480)) { SettingsView() }
    }
}

// MARK: - Launch at login (SMAppService, macOS 13+)

enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static var statusText: String {
        switch status {
        case .enabled: return "Enabled"
        case .requiresApproval: return "Needs approval in System Settings › General › Login Items"
        case .notRegistered: return "Off"
        case .notFound: return "Unavailable (move the app to Applications first)"
        @unknown default: return "Unknown"
        }
    }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

// MARK: - Process diagnostics (measured, not estimated)

enum ProcessMetrics {
    /// Physical memory footprint — the number Activity Monitor shows as "Memory".
    static func footprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let u = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
        let s = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        return u + s
    }

    static func megabytes(_ b: UInt64) -> String { String(format: "%.1f MB", Double(b) / 1_048_576) }
}

enum AppInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev" }
}
