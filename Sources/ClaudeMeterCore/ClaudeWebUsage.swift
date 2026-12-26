import Foundation

/// Parses the visible text of claude.ai/settings/usage (which the user opened and signed into
/// themselves inside AI Meter) into quota windows. Only numbers and reset labels are kept.
public enum ClaudeUsagePageParser {
    public struct Window: Equatable, Sendable {
        public var title: String
        public var usedPercent: Double
        public var resetText: String?
        public var resetsAt: Date?
    }

    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> [Window] {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out: [Window] = []
        var title: String?
        var reset: String?
        // "23% used", "23 % used", "Used 23%", "23% used · Resets in 2 hr" — and the same with the
        // section title on the same line ("Current session 23% used").
        let pct = try! NSRegularExpression(pattern: #"^(.*?)\s*(\d{1,3}(?:[.,]\d+)?)\s*%\s*used\b(.*)$"#, options: [.caseInsensitive])
        let usedFirst = try! NSRegularExpression(pattern: #"^(.*?)\s*used\s*(\d{1,3}(?:[.,]\d+)?)\s*%(.*)$"#, options: [.caseInsensitive])
        // The December layout separates each heading from a bare percentage with
        // promotional badges, icons and elapsed time. Ignore unrelated discounts.
        var section: String?
        for line in lines {
            let lower = line.lowercased()
            if ["current session", "this week", "fable"].contains(lower) {
                section = line
                title = line
                reset = nil
            } else if let heading = section, lower.hasSuffix("%"), let label = reset,
                      let value = Double(line.dropLast().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
                      (0...100).contains(value) {
                out.append(Window(title: heading, usedPercent: value, resetText: label,
                                  resetsAt: resetDate(label, now: now, calendar: calendar)))
                section = nil; title = nil; reset = nil
                continue
            } else if lower.hasPrefix("usage credits") || lower.hasPrefix("usage we") {
                section = nil
            }
            let range = NSRange(line.startIndex..., in: line)
            if line.count <= 90, let m = pct.firstMatch(in: line, range: range) ?? usedFirst.firstMatch(in: line, range: range),
               let r = Range(m.range(at: 2), in: line),
               let v = Double(line[r].replacingOccurrences(of: ",", with: ".")) {
                let lead = Range(m.range(at: 1), in: line).map { String(line[$0]).trimmingCharacters(in: CharacterSet(charactersIn: " ·•:-–—|")) } ?? ""
                let tail = Range(m.range(at: 3), in: line).map { String(line[$0]).trimmingCharacters(in: CharacterSet(charactersIn: " ·•:-–—|()")) } ?? ""
                if !tail.isEmpty, tail.lowercased().hasPrefix("resets") { reset = tail }
                let leadIsTitle = !lead.isEmpty && lead.count <= 60 && !lead.lowercased().contains("you")
                if let t = leadIsTitle ? lead : title {
                    out.append(Window(title: t, usedPercent: v, resetText: reset, resetsAt: reset.flatMap { resetDate($0, now: now, calendar: calendar) }))
                }
                section = nil; title = nil; reset = nil
            } else if line.lowercased().hasPrefix("resets") {
                reset = line
            } else if section != nil || lower.hasPrefix("up to") || line.count > 60 {
                continue  // descriptions / sentences
            } else {
                title = line; reset = nil
            }
        }
        return out
    }

    /// True when the visible text is claude.ai's sign-in / sign-out screen rather than the usage page.
    public static func looksSignedOut(text: String, path: String) -> Bool {
        let p = path.lowercased()
        if p.contains("login") || p.contains("logout") || p.contains("signin") || p.contains("magic-link") || p.contains("oauth") { return true }
        let t = text.lowercased()
        return t.contains("continue with google") || t.contains("continue with email") || t.contains("log in to claude")
            || t.contains("sign in to continue") || t.contains("your session has expired")
    }

    /// "Resets at 3:00 AM", "Resets Monday 9:00 PM", "Resets in 2 hr 5 min" → next matching moment.
    public static func resetDate(_ s: String, now: Date, calendar: Calendar = .current) -> Date? {
        var body = s.replacingOccurrences(of: "Resets", with: "", options: [.caseInsensitive]).trimmingCharacters(in: .whitespaces)
        if body.lowercased().hasPrefix("in ") {
            let nums = body.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init)
            let lower = body.lowercased()
            var secs = 0
            if lower.contains("hr") || lower.contains("hour"), let h = nums.first { secs += h * 3600; if nums.count > 1 { secs += nums[1] * 60 } }
            else if lower.contains("min"), let m = nums.first { secs += m * 60 }
            else if lower.contains("day"), let d = nums.first { secs += d * 86_400 }
            return secs > 0 ? now.addingTimeInterval(TimeInterval(secs)) : nil
        }
        if body.lowercased().hasPrefix("at ") { body = String(body.dropFirst(3)) }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone
        var weekday: Int?
        // claude.ai renders these labels in English; fixed names keep parsing locale-independent.
        let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        let shortMonths = months.map { String($0.prefix(3)) }
        for (i, name) in weekdays.enumerated() where body.lowercased().hasPrefix(name.lowercased()) {
            weekday = i + 1; body = String(body.dropFirst(name.count)).trimmingCharacters(in: .whitespaces)
        }
        for (i, name) in months.enumerated() where body.lowercased().hasPrefix(name.lowercased()) || body.lowercased().hasPrefix(shortMonths[i].lowercased() + " ") {
            // "Nov 16 9:00 PM" / "November 16 at 9:00 PM"
            f.dateFormat = "MMM d h:mm a"
            let cleaned = body.replacingOccurrences(of: " at ", with: " ").replacingOccurrences(of: name, with: shortMonths[i])
            if let d = f.date(from: cleaned) {
                var c = calendar.dateComponents([.month, .day, .hour, .minute], from: d)
                c.year = calendar.component(.year, from: now)
                if let x = calendar.date(from: c) { return x < now ? calendar.date(byAdding: .year, value: 1, to: x) : x }
            }
            return nil
        }
        f.dateFormat = "h:mm a"
        guard let t = f.date(from: body.uppercased()) else { return nil }
        let hm = calendar.dateComponents([.hour, .minute], from: t)
        var comps = DateComponents(); comps.hour = hm.hour; comps.minute = hm.minute
        if let w = weekday { comps.weekday = w }
        return calendar.nextDate(after: now, matching: comps, matchingPolicy: .nextTime)
    }

    /// Maps page sections to the shared quota shape.
    public static func snapshot(from windows: [Window], now: Date) -> TelemetrySnapshot? {
        guard !windows.isEmpty else { return nil }
        let rw: [RateWindow] = windows.map { w in
            let lower = w.title.lowercased()
            let id = lower.contains("session") ? "five_hour" : (lower.contains("week") ? "seven_day" : "model_scoped:\(w.title)")
            let label = id == "five_hour" ? "5-hour session" : (id == "seven_day" ? "Weekly (all models)" : "Weekly · \(w.title)")
            return RateWindow(id: id, label: label, usedPercentage: w.usedPercent, resetsAt: w.resetsAt)
        }
        return TelemetrySnapshot(capturedAt: now, sessionId: "claude-web-usage", modelDisplayName: nil, windows: rw, hasRateLimits: true)
    }
}
