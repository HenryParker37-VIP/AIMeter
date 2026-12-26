import AppKit
import SwiftUI
import WebKit
import ClaudeMeterCore

/// Reads claude.ai/settings/usage in AI Meter's own web view, after the user signs in there themselves.
/// No cookie or token is ever read, copied or exported: WebKit keeps the session in AI Meter's own
/// website data store; we only read the page's visible text and parse the numbers.
@MainActor
final class ClaudeWebUsageController: NSObject, WKNavigationDelegate {
    static let shared = ClaudeWebUsageController()
    static let usageURL = URL(string: "https://claude.ai/settings/usage")!

    enum State: Equatable { case off, signedOut, loading, ok(Date), unreadable(String) }
    private(set) var state: State = .off { didSet { AppModel.shared.webUsageStateChanged() } }

    private var background: WKWebView?
    private var timer: Timer?
    private var attempts = 0
    var onSnapshot: ((TelemetrySnapshot) -> Void)?

    var enabled: Bool { UserDefaults.standard.bool(forKey: Prefs.claudeWebUsage) }

    func start() {
        guard enabled else { stop(); return }
        timer?.invalidate()
        let t = Timer(timeInterval: 300, repeats: true) { _ in Task { @MainActor in ClaudeWebUsageController.shared.refresh() } }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    func stop() {
        timer?.invalidate(); timer = nil
        background?.stopLoading(); background = nil
        state = .off
    }

    func refresh() {
        guard enabled else { return }
        let wv = background ?? makeWebView()
        background = wv
        attempts = 0
        state = .loading
        wv.load(URLRequest(url: Self.usageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
    }

    private func makeWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()   // AI Meter's own store, separate from Safari/Chrome
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 900), configuration: cfg)
        wv.navigationDelegate = self
        return wv
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.scheduleRead(webView) }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.loadFailed(webView, error) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.loadFailed(webView, error) }
    }

    /// Redirects (e.g. an expired session bouncing to /logout → /login) cancel the first load with
    /// NSURLErrorCancelled / "frame load interrupted". That is not a failure: the next load reports in.
    private func loadFailed(_ wv: WKWebView, _ error: Error) {
        let ns = error as NSError
        if (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled) || (ns.domain == "WebKitErrorDomain" && ns.code == 102) { return }
        if ClaudeUsagePageParser.looksSignedOut(text: "", path: wv.url?.path ?? "") { state = .signedOut; return }
        state = .unreadable("Could not load claude.ai usage page: \(ns.localizedDescription) (\(ns.domain) \(ns.code))")
    }

    /// The page is a single-page app: wait for it to render, retry for ~20 s.
    private func scheduleRead(_ wv: WKWebView) {
        if ClaudeUsagePageParser.looksSignedOut(text: "", path: wv.url?.path ?? "") {
            state = .signedOut
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            wv.evaluateJavaScript("document.body ? document.body.innerText : ''") { result, error in
                let text = result as? String ?? ""
                Task { @MainActor in self?.handle(text: text, error: error, wv: wv) }
            }
        }
    }

    private func handle(text: String, error: Error?, wv: WKWebView) {
        let now = Date()
        let path = wv.url?.path ?? ""
        if ClaudeUsagePageParser.looksSignedOut(text: text, path: path) {
            state = .signedOut
            return
        }
        let windows = ClaudeUsagePageParser.parse(text, now: now)
        if let snap = ClaudeUsagePageParser.snapshot(from: windows, now: now) {
            state = .ok(now)
            onSnapshot?(snap)
            return
        }
        attempts += 1
        if attempts < 8 {
            scheduleRead(wv)
        } else {
            state = .unreadable("Could not find usage numbers on \(path.isEmpty ? "the page" : path) (layout may have changed).")
        }
    }

    // MARK: sign-in window (the user types their own credentials into claude.ai)

    func showSignIn() {
        WindowManager.shared.show(id: "claude-signin", title: "Sign in to claude.ai — AI Meter", size: NSSize(width: 980, height: 760),
                                  minSize: NSSize(width: 720, height: 560)) {
            SignInWebView()
        }
    }

    func signOut() {
        let store = WKWebsiteDataStore.default()
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let claude = records.filter { $0.displayName.contains("claude") || $0.displayName.contains("anthropic") }
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: claude) {
                Task { @MainActor in
                    ClaudeWebUsageController.shared.background = nil
                    ClaudeWebUsageController.shared.state = .signedOut
                }
            }
        }
    }
}

struct SignInWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = context.coordinator
        wv.load(URLRequest(url: ClaudeWebUsageController.usageURL))
        return wv
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }

    /// As soon as the user lands on the usage page after signing in, sync right away.
    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView.url?.path.hasPrefix("/settings/usage") == true else { return }
            Task { @MainActor in ClaudeWebUsageController.shared.refresh() }
        }
    }
}
