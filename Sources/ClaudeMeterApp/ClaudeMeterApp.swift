import SwiftUI
import AppKit
import ClaudeMeterCore

@main
enum Entry {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--self-test") {
            let out = i + 1 < args.count ? args[i + 1] : nil
            exit(SelfTest.run(outputPath: out))
        }
        ClaudeMeterApp.main()
    }
}

struct ClaudeMeterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.shared.start()
        AppDelegate.applyHotKey()
        if UserDefaults.standard.bool(forKey: Prefs.openAnalyticsAtLaunch) {
            WindowManager.shared.showAnalytics()
        }
    }

    static func applyHotKey() {
        if UserDefaults.standard.bool(forKey: Prefs.hotKeyEnabled) {
            let ok = GlobalHotKey.shared.register { Task { @MainActor in PopoverToggle.toggle() } }
            AppModel.shared.hotKeyStatus = ok ? "⌃⇧X active · press it to test" : "⌃⇧X could not be registered (used by another app?)"
        } else {
            GlobalHotKey.shared.unregister()
            AppModel.shared.hotKeyStatus = "Off"
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.stop()
    }
}
