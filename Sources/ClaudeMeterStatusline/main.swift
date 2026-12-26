// claude-meter-statusline
//
// Configured as Claude Code's `statusLine.command` by Claude Meter (opt-in).
// 1. Reads the status-line JSON Claude Code pipes on stdin.
// 2. Saves a sanitised, metadata-only snapshot for the Claude Meter app (atomic write).
// 3. Runs the user's previous status-line command with the same stdin and prints its output,
//    so the user's existing status line keeps working. Without one, prints a compact default.
// It never makes network requests and never reads credentials.

import Foundation
import ClaudeMeterCore

let input = FileHandle.standardInput.readDataToEndOfFile()
let paths = MeterPaths.current()
let snapshot = TelemetrySanitizer.snapshot(fromStatusLineJSON: input)
if let snapshot {
    try? TelemetryStore(directory: paths.telemetryDir).write(snapshot)
}

func runChained(_ command: String, stdin data: Data) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", command]
    let inPipe = Pipe()
    p.standardInput = inPipe
    p.standardOutput = FileHandle.standardOutput
    p.standardError = FileHandle.standardError
    do { try p.run() } catch { return 127 }
    inPipe.fileHandleForWriting.write(data)
    try? inPipe.fileHandleForWriting.close()
    p.waitUntilExit()
    return p.terminationStatus
}

var stateURL = paths.integrationStateURL
if let i = CommandLine.arguments.firstIndex(of: "--state"), i + 1 < CommandLine.arguments.count {
    stateURL = URL(fileURLWithPath: CommandLine.arguments[i + 1])
}
if let chained = IntegrationState.load(from: stateURL)?.originalCommand,
   !chained.contains(StatusLineIntegration.marker) {
    exit(runChained(chained, stdin: input))
} else {
    print(DefaultStatusLine.render(snapshot))
}
