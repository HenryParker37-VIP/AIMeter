import Foundation
import XCTest
@testable import ClaudeMeterCore

/// Builds transcript lines in the shape Claude Code writes them (metadata + placeholder content).
enum Fixture {
    static func assistant(id: String?, request: String? = "req_1", session: String = "sess-A",
                          cwd: String = "/Users/dev/alpha", model: String = "claude-opus-5-5",
                          ts: String = "2026-11-14T10:00:00.000Z", input: Int? = 10, output: Int? = 100,
                          cacheRead: Int? = 1000, cacheCreate: Int? = 500, w5: Int? = nil, w1h: Int? = nil,
                          speed: String? = nil, sidechain: Bool = false, apiError: Bool = false,
                          uuid: String = UUID().uuidString) -> String {
        var usage: [String: Any] = [:]
        if let input { usage["input_tokens"] = input }
        if let output { usage["output_tokens"] = output }
        if let cacheRead { usage["cache_read_input_tokens"] = cacheRead }
        if let cacheCreate { usage["cache_creation_input_tokens"] = cacheCreate }
        if w5 != nil || w1h != nil {
            usage["cache_creation"] = ["ephemeral_5m_input_tokens": w5 ?? 0, "ephemeral_1h_input_tokens": w1h ?? 0]
        }
        if let speed { usage["speed"] = speed }
        usage["service_tier"] = "standard"
        var message: [String: Any] = ["type": "message", "role": "assistant", "model": model,
                                      "content": [["type": "text", "text": "SECRET CONVERSATION TEXT"]],
                                      "usage": usage]
        if let id { message["id"] = id }
        var obj: [String: Any] = ["type": "assistant", "sessionId": session, "cwd": cwd, "timestamp": ts,
                                  "uuid": uuid, "parentUuid": NSNull(), "isSidechain": sidechain,
                                  "version": "2.1.300", "message": message]
        if let request { obj["requestId"] = request }
        if apiError { obj["isApiErrorMessage"] = true }
        let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }

    static func user(session: String = "sess-A", text: String = "hello") -> String {
        let obj: [String: Any] = ["type": "user", "sessionId": session, "timestamp": "2026-11-14T09:59:00.000Z",
                                  "message": ["role": "user", "content": text]]
        return String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
    }
}

final class TempDir {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("cm-test-" + UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func paths() -> MeterPaths {
        let claude = url.appendingPathComponent("dot-claude", isDirectory: true)
        try? FileManager.default.createDirectory(at: claude.appendingPathComponent("projects"), withIntermediateDirectories: true)
        return MeterPaths(home: url, appSupport: url.appendingPathComponent("app", isDirectory: true), claudeConfigDirs: [claude])
    }

    @discardableResult
    func write(_ relative: String, lines: [String], trailingNewline: Bool = true) -> URL {
        let file = url.appendingPathComponent(relative)
        try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var text = lines.joined(separator: "\n")
        if trailingNewline { text += "\n" }
        try! text.data(using: .utf8)!.write(to: file)
        return file
    }

    func append(_ file: URL, _ text: String) {
        let fh = try! FileHandle(forWritingTo: file)
        fh.seekToEndOfFile()
        fh.write(text.data(using: .utf8)!)
        try! fh.close()
    }
}

func XCTAssertMoney(_ a: Double, _ b: Double, accuracy: Double = 1e-9, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a, b, accuracy: accuracy, file: file, line: line)
}
