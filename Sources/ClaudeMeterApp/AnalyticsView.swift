import SwiftUI
import Charts
import ClaudeMeterCore

enum AnalyticsSection: String, CaseIterable, Identifiable, Hashable {
    case overview, models, projects, sessions
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .overview: return "chart.bar.xaxis"
        case .models: return "cpu"
        case .projects: return "folder"
        case .sessions: return "terminal"
        }
    }
}

/// Overview → Model → Project → Session drill-down over local usage history.
struct AnalyticsView: View {
    @EnvironmentObject var model: AppModel
    @State private var section: AnalyticsSection? = .overview
    @State private var preset: RangePreset = .last7d
    @State private var customStart = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
    @State private var customEnd = Date()
    @State private var bucket: Bucket = .day
    @State private var modelKey: String?
    @State private var modelTitle: String?
    @State private var project: String?
    @State private var data = AnalyticsData()
    @State private var loading = false

    var filter: Filter {
        let custom = DateRange(start: Calendar.current.startOfDay(for: customStart),
                               end: Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: customEnd)))
        return Filter(range: preset.range(now: Date(), custom: custom), modelKey: modelKey, project: project, claudeOnly: Prefs.claudeOnly)
    }

    var body: some View {
        NavigationSplitView {
            List(AnalyticsSection.allCases, selection: $section) { s in
                Label(s.title, systemImage: s.icon).tag(s)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        } detail: {
            VStack(alignment: .leading, spacing: 12) {
                controls
                breadcrumb
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch section ?? .overview {
                        case .overview: overview
                        case .models: modelsTable
                        case .projects: projectsTable
                        case .sessions: sessionsTable
                        }
                    }
                    .padding(.bottom, 20)
                }
            }
            .padding(18)
        }
        .frame(minWidth: 820, minHeight: 560)
        .task(id: reloadKey) { await reload() }
        .onReceive(model.$lastLocalUpdate) { _ in Task { @MainActor in await reload() } }
        .onReceive(model.$codexLastUpdate) { _ in Task { @MainActor in await reload() } }
    }

    var reloadKey: String {
        "\(model.provider.rawValue)|\(preset.rawValue)|\(customStart.timeIntervalSince1970)|\(customEnd.timeIntervalSince1970)|\(bucket.rawValue)|\(modelKey ?? "")|\(project ?? "")"
    }

    @MainActor func reload() async {
        loading = true
        let f = filter
        let b = bucket
        let d: AnalyticsData
        if model.provider == .codex {
            d = await model.codexEngine.analytics(f, bucket: b)
        } else {
            d = await model.engine.analytics(f, bucket: b)
        }
        data = d
        loading = false
    }

    // MARK: controls

    var controls: some View {
        HStack(spacing: 12) {
            Picker("", selection: Binding(get: { model.provider }, set: { model.provider = $0; modelKey = nil; modelTitle = nil; project = nil })) {
                ForEach(Provider.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 160)
            Picker("Range", selection: $preset) {
                ForEach(RangePreset.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 440)
            if preset == .custom {
                DatePicker("From", selection: $customStart, displayedComponents: .date).labelsHidden()
                DatePicker("To", selection: $customEnd, in: customStart..., displayedComponents: .date).labelsHidden()
            }
            Spacer()
            Picker("Group by", selection: $bucket) {
                Text("Hour").tag(Bucket.hour)
                Text("Day").tag(Bucket.day)
                Text("Week").tag(Bucket.week)
                Text("Month").tag(Bucket.month)
            }
            .frame(width: 170)
            if loading { ProgressView().controlSize(.small) }
        }
    }

    @ViewBuilder var breadcrumb: some View {
        if modelKey != nil || project != nil {
            HStack(spacing: 6) {
                Button("All usage") { modelKey = nil; modelTitle = nil; project = nil; section = .overview }
                    .buttonStyle(.link)
                if let t = modelTitle {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    Button(t) { project = nil; section = .projects }.buttonStyle(.link)
                }
                if let p = project {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    Text((p as NSString).lastPathComponent).fontWeight(.medium)
                }
                Spacer()
            }
            .font(.callout)
        }
    }

    // MARK: overview

    @ViewBuilder var overview: some View {
        let t = data.totals
        HStack(spacing: 12) {
            KPI(title: "Total tokens", value: Formatters.tokens(t?.tokens.total ?? 0),
                detail: "In \(Formatters.tokens(t?.tokens.input ?? 0)) · Out \(Formatters.tokens(t?.tokens.output ?? 0))")
            KPI(title: "Estimated API value", value: Prefs.money(t?.cost.estimatedUSD ?? 0),
                detail: (t?.cost.isComplete ?? true) ? "Not a bill" : "\(t?.cost.unpricedEvents ?? 0) unpriced responses excluded",
                usd: t?.cost.estimatedUSD ?? 0)
            KPI(title: "Cache hit ratio", value: (t?.tokens.cacheHitRatio).map { String(format: "%.0f%%", $0 * 100) } ?? "--",
                detail: "Cache reads / input-side tokens")
            KPI(title: "Sessions", value: "\(t?.sessions ?? 0)", detail: "\(t?.cost.events ?? 0) responses")
        }

        ChartCard(title: "Tokens by model") {
            Chart(data.byModelSeries) { p in
                BarMark(x: .value("Time", p.bucketStart, unit: bucket.calendarUnit),
                        y: .value("Tokens", p.tokens.total))
                    .foregroundStyle(by: .value("Model", p.groupTitle))
            }
            .chartLegend(position: .bottom, alignment: .leading)
        }

        HStack(spacing: 12) {
            ChartCard(title: "Estimated API value") {
                Chart(data.overallSeries) { p in
                    BarMark(x: .value("Time", p.bucketStart, unit: bucket.calendarUnit),
                            y: .value("USD", p.costUSD))
                        .foregroundStyle(Theme.accent.gradient)
                }
            }
            ChartCard(title: "Cache efficiency") {
                Chart(data.overallSeries.filter { $0.tokens.cacheHitRatio != nil }) { p in
                    LineMark(x: .value("Time", p.bucketStart, unit: bucket.calendarUnit),
                             y: .value("Hit ratio", (p.tokens.cacheHitRatio ?? 0) * 100))
                        .foregroundStyle(Theme.calm)
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Time", p.bucketStart, unit: bucket.calendarUnit),
                              y: .value("Hit ratio", (p.tokens.cacheHitRatio ?? 0) * 100))
                        .foregroundStyle(Theme.calm)
                }
                .chartYScale(domain: 0...100)
                .chartYAxisLabel("%")
            }
        }

        ChartCard(title: "Top projects (estimated API value)", height: 200) {
            Chart(Array(data.projects.prefix(8))) { r in
                BarMark(x: .value("USD", r.cost.estimatedUSD), y: .value("Project", r.title))
                    .foregroundStyle(Theme.accentDeep.gradient)
            }
        }

        Text(model.provider == .codex
             ? "Estimated API value applies OpenAI's published standard prices (\(model.codexPrices.version)) to tokens in local Codex logs. Not a bill."
             : "Estimated API value applies Anthropic's published per-token prices (\(model.claudePrices.version)) to tokens recorded in local Claude Code logs. It is not your subscription charge and not a bill.")
            .font(.caption).foregroundStyle(.secondary)
    }

    // MARK: tables

    var modelsTable: some View {
        UsageTable(rows: data.models, firstColumn: "Model", showModels: false) { row in
            modelKey = row.id
            modelTitle = row.title
            project = nil
            section = .projects
        }
    }

    var projectsTable: some View {
        UsageTable(rows: data.projects, firstColumn: "Project", showModels: true) { row in
            project = row.id
            section = .sessions
        }
    }

    var sessionsTable: some View {
        UsageTable(rows: data.sessions, firstColumn: "Session (project)", showModels: true, onSelect: nil)
    }
}

extension Bucket {
    var calendarUnit: Calendar.Component {
        switch self {
        case .hour: return .hour
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        }
    }
}

struct KPI: View {
    var title: String
    var value: String
    var detail: String
    /// When set, the value is a money amount and converts on hover.
    var usd: Double? = nil
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Group {
                    if let usd { MoneyText(usd: usd) } else { Text(value) }
                }
                .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

struct ChartCard<C: View>: View {
    var title: String
    var height: CGFloat = 220
    @ViewBuilder var content: C
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.callout.weight(.semibold))
                content.frame(height: height)
            }
        }
    }
}

struct UsageTable: View {
    var rows: [UsageRow]
    var firstColumn: String
    var showModels: Bool
    var onSelect: ((UsageRow) -> Void)?
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if rows.isEmpty {
                Text("No usage for this selection.").foregroundStyle(.secondary).padding()
            } else {
                Table(rows, selection: $selection) {
                    TableColumn(firstColumn) { r in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.title.isEmpty ? r.id : r.title).fontWeight(.medium)
                            Text(showModels ? r.modelIds.joined(separator: ", ") : (r.subtitle ?? ""))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .width(min: 180, ideal: 260)
                    TableColumn("Input") { r in Text(Formatters.tokens(r.tokens.input)).monospacedDigit() }
                    TableColumn("Output") { r in Text(Formatters.tokens(r.tokens.output)).monospacedDigit() }
                    TableColumn("Cache read") { r in Text(Formatters.tokens(r.tokens.cacheRead)).monospacedDigit() }
                    TableColumn("Cache write") { r in Text(Formatters.tokens(r.tokens.cacheWrite)).monospacedDigit() }
                    TableColumn("Sessions") { r in Text("\(r.sessions)").monospacedDigit() }
                    TableColumn("Est. API value") { r in
                        MoneyText(usd: r.cost.estimatedUSD, suffix: r.cost.unpricedEvents > 0 ? "*" : "")
                            .monospacedDigit()
                    }
                    TableColumn("Last used") { r in
                        Text(r.lastSeen.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "--")
                    }
                }
                .frame(minHeight: 380)
                .onChange(of: selection) { _, newValue in
                    guard let id = newValue, let row = rows.first(where: { $0.id == id }) else { return }
                    onSelect?(row)
                }
                if onSelect != nil {
                    Text("Select a row to drill down. * = includes responses from models without a known price.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
