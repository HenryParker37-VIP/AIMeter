import Foundation

/// Official live quota via `codex app-server --stdio` (newline-delimited JSON, verified by Benny on
/// codex-cli 0.154.0): initialize → initialized → account/rateLimits/read. Never reads auth files;
/// the Codex CLI uses its own sign-in. One short-lived process per check; stdin close ends it (exit 0).
public enum CodexLiveClient {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notFound
        case launch(String)
        case timeout
        case server(code: Int, message: String)
        case malformed
        public var description: String {
            switch self {
            case .notFound: return "Official Codex CLI not found."
            case .launch(let m): return "Could not start codex app-server: \(m)"
            case .timeout: return "codex app-server did not answer in time."
            case .server(_, let m): return m.contains("authentication") ? "Codex sign-in required (open Codex and sign in)." : "Codex: \(m)"
            case .malformed: return "Unexpected answer from codex app-server."
            }
        }
    }

    /// Native binaries first (GUI apps have no PATH/node for the npm launcher).
    public static func candidates(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        let h = home.path
        return [
            "/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "\(h)/.npm-global/lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex",
            "/opt/homebrew/lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(h)/.npm-global/bin/codex",
        ]
    }

    public static func locate(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        candidates(home: home).first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    final class LineBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var lines: [Data] = []
        let signal = DispatchSemaphore(value: 0)
        func append(_ d: Data) {
            lock.lock()
            data.append(d)
            var got = 0
            while let nl = data.firstIndex(of: 0x0A) {
                lines.append(Data(data[data.startIndex..<nl]))
                data = Data(data[data.index(after: nl)...])
                got += 1
            }
            lock.unlock()
            for _ in 0..<got { signal.signal() }
        }
        func pop() -> Data? { lock.lock(); defer { lock.unlock() }; return lines.isEmpty ? nil : lines.removeFirst() }
    }

    public static func fetch(executable: String, arguments: [String] = ["app-server", "--stdio"],
                             timeout: TimeInterval = 15, now: @escaping () -> Date = Date.init) -> Result<CodexQuotaSnapshot, Failure> {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return .failure(.notFound) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        let extraPath = ["/opt/homebrew/bin", "/usr/local/bin", FileManager.default.homeDirectoryForCurrentUser.path + "/.npm-global/bin"]
        env["PATH"] = (extraPath + [(env["PATH"] ?? "/usr/bin:/bin")]).joined(separator: ":")
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe; p.standardOutput = outPipe; p.standardError = errPipe
        let buffer = LineBuffer()
        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { buffer.append(d) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in _ = h.availableData }  // drain, never parse stderr
        do { try p.run() } catch { return .failure(.launch(error.localizedDescription)) }
        defer {
            try? inPipe.fileHandleForWriting.close()
            let deadline = Date().addingTimeInterval(2)
            while p.isRunning && Date() < deadline { usleep(20_000) }
            if p.isRunning { p.terminate() }
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
        }
        func send(_ obj: [String: Any]) {
            if let d = try? JSONSerialization.data(withJSONObject: obj) { inPipe.fileHandleForWriting.write(d + Data([0x0A])) }
        }
        let deadline = Date().addingTimeInterval(timeout)
        func waitFor(id: Int) -> Result<[String: Any], Failure> {
            while true {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { return .failure(.timeout) }
                if buffer.signal.wait(timeout: .now() + remaining) == .timedOut { return .failure(.timeout) }
                guard let line = buffer.pop(),
                      let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                guard (obj["id"] as? Int) == id else { continue }  // ignore notifications / other ids
                if let err = obj["error"] as? [String: Any] {
                    return .failure(.server(code: err["code"] as? Int ?? 0, message: err["message"] as? String ?? "error"))
                }
                return .success(obj["result"] as? [String: Any] ?? [:])
            }
        }
        send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "ai_meter", "version": "2.1.0"]]])
        if case .failure(let f) = waitFor(id: 1) { return .failure(f) }
        send(["method": "initialized"])
        send(["id": 2, "method": "account/rateLimits/read", "params": ["excludeResetCreditDetails": true]])
        switch waitFor(id: 2) {
        case .failure(let f): return .failure(f)
        case .success(let result):
            guard let snap = parse(result: result, now: now()) else { return .failure(.malformed) }
            return .success(snap)
        }
    }

    /// Prefers the ordinary `codex` limit from rateLimitsByLimitId, falling back to rateLimits.
    public static func parse(result: [String: Any], now: Date) -> CodexQuotaSnapshot? {
        let byId = result["rateLimitsByLimitId"] as? [String: Any]
        guard let rl = (byId?["codex"] as? [String: Any]) ?? (result["rateLimits"] as? [String: Any]) else { return nil }
        func w(_ any: Any?) -> CodexQuotaWindow? {
            guard let d = any as? [String: Any], let used = TelemetrySanitizer.double(d["usedPercent"]) else { return nil }
            return CodexQuotaWindow(usedPercent: used, windowMinutes: TranscriptLineParser.int(d["windowDurationMins"]),
                                    resetsAt: TelemetrySanitizer.double(d["resetsAt"]).map { Date(timeIntervalSince1970: $0) })
        }
        let snap = CodexQuotaSnapshot(capturedAt: now, limitId: (rl["limitId"] as? String) ?? "codex",
                                      planType: rl["planType"] as? String, primary: w(rl["primary"]), secondary: w(rl["secondary"]),
                                      sourceFile: "live: codex app-server")
        return (snap.primary == nil && snap.secondary == nil) ? nil : snap
    }
}
