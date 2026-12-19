import SwiftUI
import Charts
import UniformTypeIdentifiers

struct InsightsView: View {
    enum Section: String, CaseIterable, Identifiable {
        case models, week, sessions, subscriptions
        var id: Self { self }
        var title: String {
            switch self {
            case .models: L("模型")
            case .week: L("周报")
            case .sessions: L("会话")
            case .subscriptions: L("订阅")
            }
        }
    }

    @ObservedObject var store: Store
    var fixture: InsightData?
    @State var section = Section.models
    @State private var payload: InsightData?
    @State private var loading = false
    @State private var failed = false
    @State private var days = 7
    @State private var start = Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date()
    @State private var end = Date()
    @State private var tool = ""
    @State private var model = ""
    @State private var exportMessage: String?

    private var devices: Set<String> {
        var ids = Set(store.scopedPeers.map(\.deviceId))
        if store.effectiveDeviceScope.includesLocal { ids.insert(DeviceScope.localLedgerKey) }
        return ids
    }

    private var range: ClosedRange<String> {
        if days > 0 { return InsightDates.last(days, through: Date()) }
        let low = InsightDates.key(start)
        return low...max(low, InsightDates.key(end))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SegmentedTabs(selection: $section, items: Section.allCases, title: \.title)
                if section == .models || section == .sessions {
                    if days != 0 { dateControls }
                }
            }
            if (section == .models || section == .sessions) && days == 0 { dateControls }
            if failed {
                HStack {
                    Text(payload == nil ? L("加载失败") : L("刷新失败，显示上次分析结果"))
                    Button(L("重试"), action: load).buttonStyle(PopoverButtonStyle())
                }
            }
            if let data = fixture ?? payload {
                content(data)
            } else if !failed {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding()
            }
        }
        .onAppear(perform: load)
        .onChange(of: store.lastUpdated) { _ in load() }
        .onChange(of: devices) { _ in tool = ""; model = ""; exportMessage = nil }
    }

    private func load() {
        guard !loading, fixture == nil else { return }
        loading = true
        failed = false
        DispatchQueue.global(qos: .utility).async {
            let result = DataLoader.runScriptRaw(args: ["--insights"], timeout: 45)
            let data = result.exitCode == 0 && !result.timedOut
                ? try? JSONDecoder().decode(InsightData.self, from: Data(result.stdout.utf8)) : nil
            DispatchQueue.main.async {
                if let data { payload = data }
                failed = data == nil
                loading = false
            }
        }
    }

    @ViewBuilder private func content(_ data: InsightData) -> some View {
        let scope = devices
        let rows = data.rows.filter { scope.contains($0.device) }
        let interval = range
        let filtered = rows.filter { interval.contains($0.date) }
        let spikes = data.spikes.filter { scope.contains($0.device) }
        if !spikes.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Label(L("近 5 分钟用量激增"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                ForEach(spikes.indices, id: \.self) { index in
                    let event = spikes[index]
                    Text([event.tool, event.model, event.project, Fmt.human(event.tokens) + " Token"]
                        .compactMap { $0 }.joined(separator: " · "))
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).modifier(InsetSurface())
        }
        switch section {
        case .models:
            modelPanel(filtered, interval: interval)
        case .week:
            InsightWeeklyReport(rows: rows)
        case .sessions:
            InsightSessions(sessions: data.sessions.filter { scope.contains($0.device) && interval.contains($0.date) })
        case .subscriptions:
            InsightSubscriptions(rows: rows)
        }
        if section != .sessions && (section == .models ? filtered : rows).contains(where: { $0.costMismatch == true }) {
            Text(L("部分日账本费用与模型明细不一致，采用模型明细"))
                .font(.system(size: Theme.fontSize(11))).foregroundStyle(.secondary)
        }
        if !data.warnings.isEmpty {
            Text(data.warnings.map { L10n.data($0) }.joined(separator: " · "))
                .font(.system(size: Theme.fontSize(11))).foregroundStyle(.secondary)
        }
    }

    private var dateControls: some View {
        HStack {
            Picker(L("时间范围"), selection: $days) {
                ForEach([7, 30, 90], id: \.self) { Text(L("近 %@ 天", $0)).tag($0) }
                Text(L("自定义")).tag(0)
            }.labelsHidden().fixedSize()
            if days == 0 {
                DatePicker(L("起始日期"), selection: $start, in: ...end, displayedComponents: .date)
                    .labelsHidden().fixedSize()
                Text("–")
                DatePicker(L("结束日期"), selection: $end, in: start...max(Date(), start), displayedComponents: .date)
                    .labelsHidden().fixedSize()
            }
        }.controlSize(.small)
    }

    @ViewBuilder private func modelPanel(_ rows: [InsightData.Row], interval: ClosedRange<String>) -> some View {
        let tools = Set(rows.map(\.tool)).sorted()
        let byTool = rows.filter { tool.isEmpty || tool == $0.tool }
        let models = Set(byTool.map(\.model)).sorted()
        let visible = byTool.filter { model.isEmpty || model == $0.model }
        HStack {
            Picker(L("工具"), selection: $tool) {
                Text(L("全部工具")).tag("")
                ForEach(tools, id: \.self) { Text($0.capitalized).tag($0) }
            }.labelsHidden().frame(maxWidth: 150).onChange(of: tool) { _ in model = "" }
            Picker(L("模型"), selection: $model) {
                Text(L("全部模型")).tag("")
                ForEach(models, id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(maxWidth: 185)
            Spacer()
            Text(Fmt.human(visible.reduce(0) { $0 + $1.tokens }) + " Token").fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.75)
            Button(L("导出 CSV")) { export(visible) }
                .buttonStyle(PopoverButtonStyle()).disabled(visible.isEmpty)
        }
        .controlSize(.small)
        .onChange(of: tools) { current in if !current.contains(tool) { tool = "" } }
        .onChange(of: models) { current in if !current.contains(model) { model = "" } }
        if let exportMessage { Text(exportMessage).foregroundStyle(.secondary) }
        if visible.isEmpty {
            Text(L("所选范围没有模型记录")).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding()
        } else {
            InsightModels(rows: visible, interval: interval)
        }
    }

    private func export(_ rows: [InsightData.Row]) {
        exportMessage = nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Meterly-\(range.lowerBound)-\(range.upperBound).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try InsightData.csv(rows).write(to: url, atomically: true, encoding: .utf8)
            exportMessage = L("已导出 %@", url.lastPathComponent)
        } catch {
            exportMessage = L("导出失败：%@", error.localizedDescription)
        }
    }
}

private struct InsightModels: View {
    enum Metric: String, CaseIterable, Identifiable {
        case speed, latency, cache
        var id: Self { self }
        var title: String {
            switch self {
            case .speed: L("输出速度")
            case .latency: "TTFT"
            case .cache: L("缓存命中率")
            }
        }
        func value(_ stats: InsightSummary) -> Double? {
            switch self {
            case .speed: stats.perf?.tps
            case .latency: stats.perf?.ttft
            case .cache: stats.hit
            }
        }
    }

    struct Group: Identifiable {
        let id: String
        let name: String
        let tool: String
        let rows: [InsightData.Row]
        let stats: InsightSummary
    }

    let rows: [InsightData.Row]
    let interval: ClosedRange<String>
    @State private var sorting = Metric.speed
    @State private var selected: [String] = []
    @State private var expanded = false
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

    private var ranking: [Group] {
        Dictionary(grouping: rows, by: { $0.tool + "/" + $0.model }).compactMap { key, entries -> Group? in
            guard let first = entries.first else { return nil }
            return Group(id: key, name: first.model, tool: first.tool, rows: entries, stats: InsightSummary(entries))
        }.sorted {
            let a = sorting.value($0.stats), b = sorting.value($1.stats)
            if a == b { return $0.id < $1.id }
            guard let a else { return false }
            guard let b else { return true }
            return sorting == .latency ? a < b : a > b
        }
    }

    private func color(_ tool: String) -> Color {
        switch tool {
        case "gemini": Theme.gemini
        case "claude": Theme.claude
        case "codex", "codex_reserve": Theme.codex
        case "opencode": Theme.opencode
        case "zcode": Theme.zcode
        case "pi": Theme.pi
        case "deepseek_harness": Theme.deepseekHarness
        default: palette.accent
        }
    }

    private func percent(_ value: Double?) -> String { value.map { String(format: "%.1f%%", $0) } ?? "—" }
    private func time(_ value: Double?) -> String { value.map { String(format: "%.2f s", $0) } ?? "—" }

    var body: some View {
        let groups = ranking
        let chosen = selected.compactMap { key in groups.first { $0.id == key } }
        let shown = chosen.isEmpty ? Array(groups.prefix(2)) : chosen
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 9) {
                HStack {
                    Text(L("模型表现")).fontWeight(.semibold)
                    Spacer()
                    Picker(L("排序"), selection: $sorting) {
                        ForEach(Metric.allCases) { Text($0.title).tag($0) }
                    }.fixedSize().controlSize(.small)
                    Button(L("清除选择")) { selected = [] }
                        .disabled(chosen.isEmpty).buttonStyle(PopoverButtonStyle())
                }
                HStack {
                    Text(L("选择最多 4 个模型对比"))
                    Spacer()
                    columns("TTFT", "tok/s", L("缓存"), L("花费"))
                }.font(.system(size: Theme.fontSize(11))).foregroundStyle(palette.tertiary)
                ForEach(groups.prefix(expanded ? groups.count : 5)) { item in
                    let checked = selected.contains(item.id)
                    Button {
                        if checked { selected.removeAll { $0 == item.id } }
                        else if selected.count < 4 { selected.append(item.id) }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(checked ? palette.accent : palette.tertiary)
                            Circle().fill(color(item.tool)).frame(width: 8, height: 8)
                            Text(item.name).fontWeight(.medium).lineLimit(1).help(item.id)
                            Text(item.tool.capitalized).font(.system(size: Theme.fontSize(10))).foregroundStyle(palette.tertiary).lineLimit(1)
                            Spacer(minLength: 0)
                            columns(time(item.stats.perf?.ttft), item.stats.perf.map { String(format: "%.1f", $0.tps) } ?? "—",
                                    percent(item.stats.hit), nativeMoney(item.stats.usd, item.stats.cny))
                        }.frame(minHeight: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(checked ? .isSelected : [])
                    .disabled(!checked && chosen.count >= 4)
                }
                if groups.count > 5 {
                    Button(expanded ? L("收起") : L("全部 %@ 个模型", groups.count)) { expanded.toggle() }
                        .buttonStyle(.plain).foregroundStyle(palette.accent)
                }
            }.padding(14).modifier(InsetSurface())
            trend(shown)
            ForEach(shown) { detail($0) }
        }
        .onChange(of: groups.map(\.id)) { ids in selected.removeAll { !ids.contains($0) } }
    }

    @ViewBuilder private func columns(_ latency: String, _ speed: String, _ cache: String, _ cost: String) -> some View {
        Text(latency).frame(width: 76, alignment: .trailing)
        Text(speed).frame(width: 64, alignment: .trailing)
        Text(cache).frame(width: 68, alignment: .trailing)
        Text(cost).lineLimit(1).minimumScaleFactor(0.65).frame(width: 105, alignment: .trailing).help(cost)
    }

    struct Sample: Identifiable {
        var id: String { series + day }
        let series, day: String
        let date: Date
        let value: Double
        let color: Color
    }

    private func samples(_ groups: [Group]) -> [Sample] {
        var points: [Sample] = []
        for (index, item) in groups.enumerated() {
            let daily = Dictionary(grouping: item.rows, by: \.date)
            var last: Date?
            var segment = 0
            for day in daily.keys.sorted() {
                guard let date = InsightDates.parse(day), let entries = daily[day],
                      let value = sorting.value(InsightSummary(entries)) else { continue }
                if let last, InsightDates.calendar.dateComponents([.day], from: last, to: date).day != 1 { segment += 1 }
                points.append(Sample(series: "\(item.id)-\(segment)", day: day, date: date, value: value,
                                     color: lineColor(index)))
                last = date
            }
        }
        return points
    }

    private func lineColor(_ index: Int) -> Color {
        [Theme.gemini, Theme.codex, Theme.claude, Theme.zcode][index % 4]
    }

    private func trend(_ items: [Group]) -> some View {
        let points = samples(items)
        let first = InsightDates.parse(interval.lowerBound) ?? Date()
        let last = InsightDates.parse(interval.upperBound) ?? first
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(sorting.title).fontWeight(.semibold)
                Text(sorting == .speed ? "tok/s" : sorting == .latency ? "s" : "%").foregroundStyle(palette.tertiary)
                Spacer()
                Text(interval.lowerBound + " – " + interval.upperBound)
                    .font(.system(size: Theme.fontSize(11))).foregroundStyle(palette.secondary)
            }
            if points.isEmpty {
                Text(L("缺少有效样本，请检查采集器版本和日志计时字段")).foregroundStyle(palette.secondary)
            } else {
                Chart(points) { point in
                    LineMark(x: .value(L("日期"), point.date), y: .value(sorting.title, point.value),
                             series: .value(L("模型"), point.series))
                        .foregroundStyle(point.color)
                    PointMark(x: .value(L("日期"), point.date), y: .value(sorting.title, point.value))
                        .foregroundStyle(point.color).symbolSize(points.count > 90 ? 5 : 15)
                }
                .chartXScale(domain: first...max(last, first.addingTimeInterval(1)))
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { AxisValueLabel(format: .dateTime.month().day()) } }
                .frame(height: 110)
                HStack {
                    ForEach(items.indices, id: \.self) { i in
                        Circle().fill(lineColor(i)).frame(width: 7, height: 7)
                        Text(items[i].name).lineLimit(1).help(items[i].id)
                    }
                }.font(.system(size: Theme.fontSize(11)))
            }
        }.padding(14).modifier(InsetSurface())
    }

    private func detail(_ group: Group) -> some View {
        let stats = group.stats
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(group.name).fontWeight(.semibold)
                Text(group.tool.capitalized).foregroundStyle(palette.secondary)
                Spacer()
                Text(Fmt.human(stats.tokens) + " Token")
            }
            HStack {
                tile("TTFT · P50", time(stats.perf?.ttft))
                tile("P90", time(stats.p90))
                tile("P95", time(stats.p95))
                tile(L("思考占比"), percent(stats.thinkingShare))
            }
            HStack {
                Text(L("未命中输入"))
                Text(stats.uncached.map(Fmt.human) ?? "—")
                Spacer()
                Text(L("未命中输入估价"))
                Text(stats.uncachedCost.map { nativeMoney($0) } ?? "—")
            }.font(.system(size: Theme.fontSize(12))).foregroundStyle(palette.secondary)
        }.padding(14).modifier(InsetSurface())
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(palette.secondary).font(.system(size: Theme.fontSize(11)))
            Text(value).font(.system(size: Theme.fontSize(19), weight: .semibold))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
