import Foundation
import ClaudeMeterCore

/// `ClaudeMeter --self-test [output.json]`
/// Headless validation against the real Claude Code data on this Mac. Imports into a throwaway
/// database (the app's own database is untouched) and writes aggregate numbers only — no content,
/// no prompts, no file contents.
enum SelfTest {
    static func run(outputPath: String?) -> Int32 {
        let started = Date()
        let paths = MeterPaths.current()
        let tmpDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-meter-selftest-\(ProcessInfo.processInfo.processIdentifier).sqlite").path
        defer {
            for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: tmpDB + s) }
        }
        var doc: [String: Any] = [
            "generated_at": ISO8601DateFormatter().string(from: started),
            "app_version": (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev",
            "transcript_roots": paths.transcriptRoots.map(\.path),
            "claude_settings_exists": FileManager.default.fileExists(atPath: paths.claudeSettingsURL.path),
            "pricing_version": PricingCatalog.bundled.version,
        ]
        var ok = true
        do {
            let engine = try ImportEngine(paths: paths, databasePath: tmpDB)
            let files = paths.discoverTranscripts()
            doc["transcript_files"] = files.count
            doc["transcript_bytes"] = files.reduce(Int64(0)) { $0 + (FileStat.of($1)?.size ?? 0) }
            let r1 = engine.importNew()
            let r2 = engine.importNew()  // must be a no-op: proves incremental reading
            doc["import"] = [
                "files_read": r1.filesRead, "lines_read": r1.linesRead, "responses": r1.eventsUpserted,
                "malformed_lines": r1.malformedLines, "incomplete_records": r1.incompleteRecords,
                "errors": r1.errors.prefix(5).map { $0 }, "seconds": r1.duration,
                "second_pass_files_read": r2.filesRead, "second_pass_seconds": r2.duration,
            ] as [String: Any]
            func row(_ r: UsageRow) -> [String: Any] {
                ["key": r.id, "name": r.title, "ids": r.modelIds, "input": r.tokens.input, "output": r.tokens.output,
                 "cache_read": r.tokens.cacheRead, "cache_write": r.tokens.cacheWrite, "sessions": r.sessions,
                 "responses": r.cost.events, "estimated_api_usd": (r.cost.estimatedUSD * 100).rounded() / 100,
                 "unpriced_responses": r.cost.unpricedEvents, "assumed_price_responses": r.cost.assumedEvents,
                 "last_used": r.lastSeen.map { ISO8601DateFormatter().string(from: $0) as Any } ?? NSNull()]
            }
            doc["all_time_by_model"] = engine.store.byModel(Filter()).map(row)
            doc["today_total"] = row(engine.store.totals(Filter(range: RangePreset.today.range())))
            doc["last_7d_total"] = row(engine.store.totals(Filter(range: RangePreset.last7d.range())))
            doc["sessions_all_time"] = engine.store.totals(Filter()).sessions
            doc["projects_all_time"] = engine.store.byProject(Filter(), limit: 10_000).count
            let s = engine.store.stats()
            doc["store"] = ["events": s.events, "files": s.files, "malformed": s.malformedLines, "incomplete": s.incompleteRecords]
        } catch {
            ok = false
            doc["error"] = "\(error)"
        }

        let snaps = TelemetryStore(directory: paths.telemetryDir).loadAll()
        let q = QuotaEvaluator.summarize(snaps, now: Date())
        func describe(_ s: QuotaState) -> String {
            switch s {
            case .unavailable: return "unavailable"
            case .current(let p, let r, let c): return "current \(p)% resets \(r.map { "\($0)" } ?? "?") captured \(c)"
            case .stale(let p, let r, let c): return "stale \(p)% resets \(r.map { "\($0)" } ?? "?") captured \(c)"
            case .reset(let at, let c): return "reset at \(at) (captured \(c))"
            }
        }
        doc["quota"] = [
            "snapshots": snaps.count,
            "five_hour": describe(q.fiveHour),
            "seven_day": describe(q.sevenDay),
            "other_windows": q.others.map { "\($0.window.id): \(describe($0.state))" },
            "claude_code_version": snaps.first?.claudeCodeVersion ?? "unknown (no status-line snapshot yet)",
        ] as [String: Any]
        doc["statusline_integration"] = String(describing: StatusLineIntegration(paths: paths).status())

        // Why is Claude quota stale? Metadata only: commands, times, versions, flags.
        var diag: [String: Any] = [:]
        diag["profiles"] = paths.existingConfigDirs.map { dir -> [String: Any] in
            let url = dir.appendingPathComponent("settings.json")
            var row: [String: Any] = ["dir": dir.path]
            if let data = try? Data(contentsOf: url), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let cmd = (obj["statusLine"] as? [String: Any])?["command"] as? String
                row["status_line_command"] = cmd ?? "none"
                row["status_line_is_ai_meter"] = cmd?.contains(StatusLineIntegration.marker) ?? false
                row["settings_modified"] = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date).map { ISO8601DateFormatter().string(from: $0) } ?? "?"
                row["env_base_url_set"] = ((obj["env"] as? [String: Any])?["ANTHROPIC_BASE_URL"]) != nil
            } else {
                row["settings"] = "missing or unreadable"
            }
            row["status"] = String(describing: StatusLineIntegration(paths: paths, configDir: dir).status())
            return row
        }
        let iso = ISO8601DateFormatter()
        let statusLine = snaps.filter { $0.sessionId != "claude-web-usage" }
        let week = Date().addingTimeInterval(-7 * 86_400)
        diag["status_line_newest"] = statusLine.first.map { s -> [String: Any] in
            ["captured": iso.string(from: s.capturedAt), "version": s.claudeCodeVersion ?? "?", "has_rate_limits": s.hasRateLimits,
             "model": s.modelId ?? "?"]
        } ?? "none"
        diag["status_line_newest_with_limits"] = statusLine.first { $0.hasRateLimits }.map { iso.string(from: $0.capturedAt) } ?? "none"
        diag["status_line_last_7d"] = ["with_limits": statusLine.filter { $0.capturedAt > week && $0.hasRateLimits }.count,
                                       "without_limits": statusLine.filter { $0.capturedAt > week && !$0.hasRateLimits }.count]
        diag["web_sync_enabled"] = UserDefaults.standard.bool(forKey: Prefs.claudeWebUsage)
        diag["web_newest"] = snaps.first { $0.sessionId == "claude-web-usage" }.map { iso.string(from: $0.capturedAt) } ?? "none"
        let webDiag = paths.diagnosticsDir.appendingPathComponent("claude-web-usage-last.txt")
        diag["web_last_unreadable_page"] = (try? String(contentsOf: webDiag, encoding: .utf8)).map { String($0.prefix(2500)) } ?? "none"
        doc["claude_quota_diagnostics"] = diag

        // Codex provider (read-only, throwaway database)
        let codexDB = FileManager.default.temporaryDirectory.appendingPathComponent("claude-meter-selftest-codex-\(ProcessInfo.processInfo.processIdentifier).sqlite").path
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: codexDB + s) } }
        let cp = CodexPaths.current()
        do {
            let ce = try CodexImportEngine(paths: cp, databasePath: codexDB)
            let r1 = ce.importNew(); let r2 = ce.importNew()
            func crow(_ r: UsageRow) -> [String: Any] {
                ["key": r.id, "input_fresh": r.tokens.input, "cached": r.tokens.cacheRead, "cache_write": r.tokens.cacheWrite,
                 "output": r.tokens.output, "total": r.tokens.total, "responses": r.cost.events,
                 "estimated_api_usd": (r.cost.estimatedUSD * 100).rounded() / 100, "unpriced_responses": r.cost.unpricedEvents]
            }
            var codex: [String: Any] = [
                "roots": cp.roots.map(\.path), "files": cp.discoverTranscripts().count,
                "import_seconds": r1.duration, "lines_read": r1.linesRead, "responses": r1.eventsUpserted,
                "malformed": r1.malformedLines, "errors": r1.errors.prefix(5).map { $0 },
                "second_pass_files_read": r2.filesRead,
                "by_model_all": ce.store.byModel(Filter()).map(crow),
                "today": crow(ce.store.totals(Filter(range: RangePreset.today.range()))),
                "last_7d": crow(ce.store.totals(Filter(range: RangePreset.last7d.range()))),
                "all": crow(ce.store.totals(Filter())),
            ]
            if let q = ce.latestQuota {
                let s = QuotaEvaluator.summarize([q.asTelemetry()], now: Date())
                codex["quota"] = ["captured_at": "\(q.capturedAt)", "plan": q.planType ?? "?",
                                  "primary_used_percent": q.primary?.usedPercent ?? -1, "secondary_used_percent": q.secondary?.usedPercent ?? -1,
                                  "five_hour_state": describe(s.fiveHour), "weekly_state": describe(s.sevenDay)] as [String: Any]
            }
            if let l = try? CodexLedger.read(codexHome: cp.codexHome) {
                codex["ledger"] = ["file": (l.file as NSString).lastPathComponent, "threads": l.threads, "total_tokens": l.totalTokens,
                                   "by_model": l.byModel.map { "\($0.model): \($0.tokens) (\($0.threads) threads)" }] as [String: Any]
                var mix: [String: TokenTotals] = [:]
                for row in ce.store.byModel(Filter()) { mix[row.id.lowercased(), default: TokenTotals()] = mix[row.id.lowercased(), default: TokenTotals()] + row.tokens }
                let est = CodexLedgerEstimate.compute(ledger: l, logMix: mix, overallMix: ce.store.totals(Filter()).tokens, catalog: ce.catalog)
                codex["ledger_estimate"] = ["estimated_usd": (est.estimatedUSD * 100).rounded() / 100, "priced_tokens": est.pricedTokens,
                                            "unpriced_tokens": est.unpricedTokens, "average_mix_tokens": est.averageMixTokens,
                                            "unpriced_models": est.unpricedModels.map { "\($0.model): \($0.tokens)" },
                                            "buckets": l.buckets.count] as [String: Any]
            }
            if let exe = CodexLiveClient.locate() {
                let t0 = Date()
                switch CodexLiveClient.fetch(executable: exe) {
                case .success(let q):
                    codex["live"] = ["executable": exe, "seconds": Date().timeIntervalSince(t0), "plan": q.planType ?? "?",
                                     "primary_used_percent": q.primary?.usedPercent ?? -1, "primary_window_min": q.primary?.windowMinutes ?? -1,
                                     "secondary_used_percent": q.secondary?.usedPercent ?? -1, "secondary_window_min": q.secondary?.windowMinutes ?? -1,
                                     "primary_resets_at": "\(q.primary?.resetsAt.map { "\($0)" } ?? "?")",
                                     "secondary_resets_at": "\(q.secondary?.resetsAt.map { "\($0)" } ?? "?")"] as [String: Any]
                case .failure(let f):
                    codex["live"] = ["executable": exe, "error": f.description]
                }
            } else {
                codex["live"] = ["error": "codex CLI not found"]
            }
            doc["codex"] = codex
        } catch {
            doc["codex"] = ["error": "\(error)"]
        }

        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        doc["peak_rss_mb"] = Double(usage.ru_maxrss) / 1_048_576  // bytes on macOS
        doc["cpu_seconds"] = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        doc["wall_seconds"] = Date().timeIntervalSince(started)
        doc["ok"] = ok

        let data = (try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        if let outputPath {
            try? data.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        }
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
        return ok ? 0 : 1
    }
}
