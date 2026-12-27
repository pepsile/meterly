import SwiftUI
import UniformTypeIdentifiers

struct InsightsView: View {
    @Environment(\.displayMoney) private var money
    enum Section: String, CaseIterable, Identifiable {
        case models, week, sessions, subscriptions
        var id: Self { self }
        var symbol: String {
            switch self {
            case .models: "square.3.layers.3d"
            case .week: "chart.bar"
            case .sessions: "text.bubble"
            case .subscriptions: "creditcard"
            }
        }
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
    @State private var showFilters = false
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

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
            let data = fixture ?? payload
            let scope = devices
            let rows = data?.rows.filter { scope.contains($0.device) } ?? []
            let interval = range
            let filtered = rows.filter { interval.contains($0.date) }
            let tools = Set(filtered.map(\.tool)).sorted()
            let byTool = filtered.filter { tool.isEmpty || tool == $0.tool }
            let models = Set(byTool.map(\.model)).sorted()
            let visible = byTool.filter { model.isEmpty || model == $0.model }
            toolbar(visible)
                .onChange(of: tools) { if !$0.contains(tool) { tool = "" } }
                .onChange(of: models) { if !$0.contains(model) { model = "" } }
                .onChange(of: tool) { _ in model = "" }
            if days == 0 && (section == .models || section == .sessions) { customDates }
            if section == .models {
                if showFilters { filters(tools, models) }
                if let exportMessage { Text(exportMessage).foregroundStyle(.secondary) }
            }
            if failed {
                HStack {
                    Text(payload == nil ? L("加载失败") : L("刷新失败，显示上次分析结果"))
                    Button(L("重试"), action: load).buttonStyle(PopoverButtonStyle())
                }
            }
            if let data {
                content(data, rows: rows, visible: visible, interval: interval)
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

    @ViewBuilder private func content(_ data: InsightData, rows: [InsightData.Row],
                                      visible: [InsightData.Row], interval: ClosedRange<String>) -> some View {
        let scope = devices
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
            if visible.isEmpty {
                Text(L("所选范围没有模型记录")).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding()
            } else {
                let groups = InsightMetric.speed.rank(InsightModel.groups(visible), money: money)
                InsightModels(all: groups, interval: interval)
            }
        case .week:
            InsightWeeklyReport(rows: rows)
        case .sessions:
            InsightSessions(sessions: data.sessions.filter { scope.contains($0.device) && interval.contains($0.date) })
        case .subscriptions:
            InsightSubscriptions(rows: rows)
        }
        if section != .sessions && (section == .models ? visible : rows).contains(where: { $0.costMismatch == true }) {
            Text(L("部分日账本费用与模型明细不一致，采用模型明细"))
                .font(.system(size: Theme.fontSize(11))).foregroundStyle(.secondary)
        }
        if !data.warnings.isEmpty {
            Text(data.warnings.map { L10n.data($0) }.joined(separator: " · "))
                .font(.system(size: Theme.fontSize(11))).foregroundStyle(.secondary)
        }
    }

    private func sectionTabs(icons: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(Section.allCases) { item in
                let active = section == item
                Button { section = item } label: {
                    HStack(spacing: 5) {
                        if icons { Image(systemName: item.symbol) }
                        Text(item.title).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .font(.system(size: Theme.fontSize(12), weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? palette.accent : palette.secondary)
                    .padding(.horizontal, icons ? 9 : 6).frame(height: 30)
                    .background(active ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(item.title)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    private func toolbar(_ rows: [InsightData.Row]) -> some View {
        HStack(spacing: 4) {
            ViewThatFits(in: .horizontal) {
                sectionTabs(icons: true)
                sectionTabs(icons: false)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if section == .models {
                Text(Fmt.human(rows.reduce(0) { $0 + $1.tokens }) + " Token")
                    .fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.7)
                Divider().frame(height: 16).padding(.horizontal, 5)
            }
            if section == .models || section == .sessions {
                Menu {
                    Picker(L("时间范围"), selection: $days) {
                        ForEach([7, 30, 90], id: \.self) { Text(L("近 %@ 天", $0)).tag($0) }
                        Text(L("自定义")).tag(0)
                    }
                } label: {
                    Text(days == 0 ? L("自定义") : String(range.lowerBound.suffix(5)) + " – " + range.upperBound.suffix(5))
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize().help(L("时间范围"))
            }
            if section == .models {
                let active = showFilters || !tool.isEmpty || !model.isEmpty
                Button { showFilters.toggle() } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 28, height: 28)
                        .foregroundStyle(active ? palette.accent : palette.secondary)
                        .background(active ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain).help(L("筛选")).accessibilityLabel(L("筛选"))
                Button { export(rows) } label: {
                    Image(systemName: "square.and.arrow.down").frame(width: 28, height: 28)
                }.buttonStyle(.plain).disabled(rows.isEmpty).help(L("导出 CSV")).accessibilityLabel(L("导出 CSV"))
            }
        }
        .font(.system(size: Theme.fontSize(12)))
    }

    private var customDates: some View {
        HStack {
            Spacer()
            DatePicker(L("起始日期"), selection: $start, in: ...end, displayedComponents: .date)
            Text("–")
            DatePicker(L("结束日期"), selection: $end, in: start...max(Date(), start), displayedComponents: .date)
        }.controlSize(.small).labelsHidden()
    }

    private func filters(_ tools: [String], _ models: [String]) -> some View {
        HStack {
            Picker(L("工具"), selection: $tool) {
                Text(L("全部工具")).tag("")
                ForEach(tools, id: \.self) { Text(reportTool($0)).tag($0) }
            }.frame(maxWidth: 180)
            Picker(L("模型"), selection: $model) {
                Text(L("全部模型")).tag("")
                ForEach(models, id: \.self) { Text($0).tag($0) }
            }.frame(maxWidth: 280)
        }.controlSize(.small).labelsHidden()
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
