import SwiftUI

private func reportTool(_ tool: String) -> String {
    switch tool {
    case "codex_reserve": "Luna Reserve"
    case "deepseek_harness": "DeepSeek"
    case "opencode": "OpenCode"
    case "zcode": "ZCode"
    default: tool.capitalized
    }
}

private func reportValue(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(title).foregroundStyle(Theme.panelTertiary)
        Text(value).font(.system(size: Theme.fontSize(16), weight: .semibold)).monospacedDigit()
            .minimumScaleFactor(0.8)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
}

struct InsightWeeklyReport: View {
    let rows: [InsightData.Row]
    @State private var selection = RangeKey.week

    var body: some View {
        TimelineView(.everyMinute) { context in
            let dates = ReportDates(context.date)
            let period = selection == .week ? dates.week : dates.lastWeek
            let summary = ReportSummary(rows, period)
            VStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(period.current.lowerBound + " – " + period.current.upperBound).fontWeight(.semibold)
                        Spacer()
                        SegmentedTabs(selection: $selection, items: [.week, .lastWeek]) { $0.label }
                            .frame(width: 174)
                    }
                    HStack(alignment: .top) {
                        reportValue("Token", summary.tokens.map(Fmt.human) ?? "—")
                        reportValue(L("环比"), change(summary.previousChange))
                        reportValue(L("API 估价"), summary.tokens == nil ? "—" : nativeMoney(summary.usd ?? 0, summary.cny))
                    }
                    Divider()
                    HStack {
                        Text(L("最常用模型")).foregroundStyle(Theme.panelTertiary)
                        Text(summary.favorite ?? "—").lineLimit(1)
                        Spacer()
                        Text(L("生成速度")).foregroundStyle(Theme.panelTertiary)
                        Text(summary.speed.map { String(format: "%.1f tok/s", $0) } ?? "—")
                    }
                }
                .padding(14).modifier(InsetSurface())

                VStack(alignment: .leading, spacing: 10) {
                    Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 10) {
                        GridRow {
                            Text(L("用量")).gridColumnAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                            Text("Token").frame(maxWidth: .infinity, alignment: .trailing)
                            Text(L("环比")).frame(maxWidth: .infinity, alignment: .trailing)
                            Text(L("同比")).frame(maxWidth: .infinity, alignment: .trailing)
                        }.foregroundStyle(Theme.panelTertiary)
                        comparison(.today, ReportSummary(rows, dates.today))
                        comparison(.week, selection == .week ? summary : ReportSummary(rows, dates.week))
                        comparison(.month, ReportSummary(rows, dates.month))
                    }.monospacedDigit()
                    Text(L("按已过天数比较上期和去年同期，缺少数据或基期为零时显示 —。"))
                        .foregroundStyle(Theme.panelTertiary)
                }
                .padding(14).modifier(InsetSurface())
            }
        }
    }

    private func change(_ value: Double?) -> String {
        value.map { String(format: "%+.1f%%", $0 * 100) } ?? "—"
    }

    private func comparison(_ period: RangeKey, _ summary: ReportSummary) -> some View {
        GridRow {
            Text(period.label)
            Text(summary.tokens.map(Fmt.grouped) ?? "—")
            Text(change(summary.previousChange))
            Text(change(summary.yearChange))
        }
    }
}

struct InsightSessions: View {
    let sessions: [InsightData.Session]
    @State private var order = SessionOrder.tokens

    var body: some View {
        let ranked = order.rank(sessions)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("会话排行")).fontWeight(.semibold)
                Spacer()
                SegmentedTabs(selection: $order, items: SessionOrder.allCases) { item in
                    switch item {
                    case .tokens: "Token"
                    case .cost: L("费用")
                    case .duration: L("时长")
                    }
                }.frame(width: 252)
            }
            Text(L("仅含本机已缓存的会话，未覆盖的工具和设备不计入。"))
                .foregroundStyle(Theme.panelTertiary)
            if ranked.isEmpty { Text(L("所选范围暂无本机会话")) }
            LazyVStack(spacing: 8) {
                ForEach(ranked.indices, id: \.self) { index in
                    let item = ranked[index]
                    Divider()
                    HStack {
                        Text(String(index + 1)).foregroundStyle(Theme.panelTertiary).frame(minWidth: 24)
                        VStack(alignment: .leading, spacing: 3) {
                            let title = [item.project, item.model].compactMap { $0 }.joined(separator: " · ")
                            Text(title.isEmpty ? reportTool(item.tool) : title).lineLimit(1)
                            Text(title.isEmpty ? item.name : reportTool(item.tool) + " · " + item.name)
                                .foregroundStyle(Theme.panelTertiary)
                        }
                        Spacer()
                        Text(Fmt.human(item.tokens)).fontWeight(order == .tokens ? .bold : .regular)
                        Text(nativeMoney(item.cost)).fontWeight(order == .cost ? .bold : .regular)
                            .frame(minWidth: 74, alignment: .trailing)
                        Text(item.seconds.map { Duration.seconds($0).formatted(.time(pattern: .hourMinuteSecond)) }
                             ?? L("未知")).fontWeight(order == .duration ? .bold : .regular)
                            .frame(minWidth: 80, alignment: .trailing)
                    }.monospacedDigit()
                }
            }
        }
        .padding(14).modifier(InsetSurface())
    }
}

struct InsightSubscriptions: View {
    let rows: [InsightData.Row]

    var body: some View {
        let tools = Dictionary(grouping: rows, by: \.tool)
        TimelineView(.everyMinute) { context in
            let month = ReportDates(context.date).month
            VStack(alignment: .leading, spacing: 10) {
                if tools.isEmpty { Text(L("暂无工具用量")) }
                ForEach(tools.keys.sorted(), id: \.self) { tool in
                    SubscriptionReportCard(tool: tool, summary: ReportSummary(tools[tool] ?? [], month))
                }
            }
        }
    }
}

private struct SubscriptionReportCard: View {
    let tool: String
    let summary: ReportSummary
    @AppStorage private var yuan: Bool
    @AppStorage private var dollarsFee: String
    @AppStorage private var yuanFee: String

    init(tool: String, summary: ReportSummary) {
        self.tool = tool
        self.summary = summary
        let key = "insights.monthlyFee." + tool
        _yuan = AppStorage(wrappedValue: summary.cny != nil && summary.usd == nil, key + ".yuan")
        _dollarsFee = AppStorage(wrappedValue: "", key + ".USD")
        _yuanFee = AppStorage(wrappedValue: "", key + ".CNY")
    }

    var body: some View {
        let fee = yuan ? yuanFee : dollarsFee
        let estimate = yuan ? summary.cny : summary.usd
        let ratio = summary.ratio(fee: fee, yuan: yuan)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("本月订阅") + " · " + reportTool(tool)).fontWeight(.semibold)
                Spacer()
                Picker(L("币种"), selection: $yuan) {
                    Text("USD").tag(false)
                    Text("CNY").tag(true)
                }.labelsHidden().frame(width: 88)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("月费")).foregroundStyle(Theme.panelTertiary)
                    TextField(L("月费"), text: yuan ? $yuanFee : $dollarsFee)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(reportTool(tool) + " · " + L("月费"))
                }.frame(maxWidth: .infinity)
                reportValue(L("API 估价"), estimate.map { yuan ? ($0 == 0 ? "¥0.00" : nativeMoney(0, $0)) : nativeMoney($0) } ?? "—")
                reportValue(L("估价 / 月费"), ratio.map { String(format: "%.2f×", $0) } ?? "—")
            }
            if !fee.isEmpty && ReportSummary.price(fee) == nil {
                Text(L("请输入大于零的月费")).foregroundStyle(.orange)
            } else if estimate == nil {
                Text(L("本月暂无同币种估价")).foregroundStyle(Theme.panelTertiary)
            }
        }
        .padding(14).modifier(InsetSurface())
    }
}
