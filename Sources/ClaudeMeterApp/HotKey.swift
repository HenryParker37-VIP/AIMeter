import AppKit
import SwiftUI
import Carbon.HIToolbox

/// System-wide shortcut via Carbon RegisterEventHotKey.
/// Needs no Accessibility or Input Monitoring permission, and never sees other keystrokes.
final class GlobalHotKey {
    static let shared = GlobalHotKey()
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    fileprivate static var onPress: (() -> Void)?

    /// Default: ⌃⇧X
    @discardableResult
    func register(keyCode: UInt32 = UInt32(kVK_ANSI_X), modifiers: UInt32 = UInt32(controlKey | shiftKey),
                  action: @escaping () -> Void) -> Bool {
        unregister()
        GlobalHotKey.onPress = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetEventDispatcherTarget(), { _, _, _ in
            DispatchQueue.main.async { GlobalHotKey.onPress?() }
            return noErr
        }, 1, &spec, nil, &handlerRef)
        guard installed == noErr else { return false }
        let id = EventHotKeyID(signature: OSType(0x41494D54), id: 1)  // 'AIMT'
        return RegisterEventHotKey(keyCode, modifiers, id, GetEventDispatcherTarget(), 0, &hotKeyRef) == noErr
    }

    func unregister() {
        if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
        if let h = handlerRef { RemoveEventHandler(h); handlerRef = nil }
    }
}

/// Opens/closes the dashboard: first by clicking our own menu-bar button (real popover),
/// and if that can't be found or doesn't open, by showing the same dashboard in a floating panel.
@MainActor
enum PopoverToggle {
    static var presses = 0
    static var lastResult = "not pressed yet"
    private static var panel: NSPanel?

    static func toggle() {
        presses += 1
        if let p = panel, p.isVisible { p.orderOut(nil); report("closed panel"); return }
        if let button = statusButton() {
            let before = visibleExtraWindows()
            NSApp.activate(ignoringOtherApps: true)
            button.performClick(nil)
            // Verify the popover really changed; otherwise fall back to the panel.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 250_000_000)
                if visibleExtraWindows() != before { report("menu bar popover") } else { showPanel(); report("panel (popover did not open)") }
            }
            return
        }
        showPanel()
        report("panel (menu bar button not found)")
    }

    private static func report(_ s: String) {
        lastResult = s
        AppModel.shared.hotKeyStatus = "⌃⇧X active · pressed \(presses)× · last: \(s)"
    }

    private static func statusButton() -> NSStatusBarButton? {
        for window in NSApp.windows where String(describing: type(of: window)).contains("StatusBar") {
            if let b = findButton(in: window.contentView) { return b }
        }
        return nil
    }

    /// Visible windows other than the status-bar item itself (the popover adds one when it opens).
    private static func visibleExtraWindows() -> Int {
        NSApp.windows.filter { $0.isVisible && $0 !== panel && !String(describing: type(of: $0)).contains("StatusBar") }.count
    }

    private static func showPanel() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 640),
                            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            p.isFloatingPanel = true
            p.level = .statusBar
            p.hidesOnDeactivate = true
            p.isReleasedWhenClosed = false
            p.contentView = NSHostingView(rootView: PopoverView().environmentObject(AppModel.shared))
            panel = p
        }
        guard let p = panel else { return }
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameTopLeftPoint(NSPoint(x: f.maxX - p.frame.width - 12, y: f.maxY - 6))
        }
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    private static func findButton(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let b = view as? NSStatusBarButton { return b }
        for sub in view.subviews { if let b = findButton(in: sub) { return b } }
        return nil
    }
}
