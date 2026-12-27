import SwiftUI

func reportTool(_ tool: String) -> String {
    switch tool {
    case "codex_reserve": "Luna Reserve"
    case "deepseek_harness": "DeepSeek"
    case "opencode": "OpenCode"
    case "zcode": "ZCode"
    default: tool.capitalized
    }
}

private func reportTint(_ tool: String) -> Color {
    switch tool {
    case "claude": Theme.claude
    case "gemini", "antigravity": Theme.gemini
    case "codex", "codex_reserve": Theme.codex
    case "opencode": Theme.opencode
    case "deepseek_harness": Theme.deepseekHarness
    case "pi": Theme.pi
    case "zcode": Theme.zcode
    default: .teal
    }
}

private struct DailyBars: View {
    let days: [String]
    let values: [Double?]
    var previous: [Double?] = []
    let color: Color
    let format: (Double) -> String

    var body: some View {
        let peak = (values + previous).compactMap { $0 }.max() ?? 0
        let paired = !previous.isEmpty
        HStack(alignment: .bottom, spacing: paired ? 6 : 3) {
            ForEach(days.indices, id: \.self) { i in
                let day = days[i]
                let now = values[i]
                let before = previous.indices.contains(i) ? previous[i] : nil
                let label = day + " · " + (now.map(format) ?? "—") +
                    (paired ? " · " + L("上期") + " " + (before.map(format) ?? "—") : "")
                VStack(spacing: 6) {
                    HStack(alignment: .bottom, spacing: 3) {
                        if paired { bar(before, peak, .secondary.opacity(0.45)) }
                        bar(now, peak, color)
                    }
                    .frame(maxWidth: paired ? 56 : 28)
                    if paired {
                        Text(day.suffix(5)).foregroundStyle(.secondary).font(.system(size: Theme.fontSize(11)))
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle()).help(label)
                .accessibilityElement(children: .ignore).accessibilityLabel(label)
            }
        }
        .frame(height: paired ? 148 : 54)
    }

    private func bar(_ value: Double?, _ peak: Double, _ tint: Color) -> some View {
        GeometryReader { geo in
            if let value, value > 0, peak > 0 {
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [tint, tint.opacity(0.65)], startPoint: .top, endPoint: .bottom))
                    .frame(height: max(1, geo.size.height * value / peak))
                    .frame(maxHeight: .infinity, alignment: .bottom)
            } else {
                Rectangle().fill(Color.secondary.opacity(0.24)).frame(height: 1)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }
}

struct InsightWeeklyReport: View {
    @Environment(\.displayMoney) private var money
    let rows: [InsightData.Row]
    @State private var selection = RangeKey.week
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let dates = ReportDates(context.date)
            let period = selection == .week ? dates.week : dates.lastWeek
            let summary = ReportSummary(rows, period)
            VStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(period.current.lowerBound + " – " + period.current.upperBound).fontWeight(.semibold)
                        Spacer()
                        SegmentedTabs(selection: $selection, items: [.week, .lastWeek]) { $0.label }
                            .frame(width: 166)
                    }
                    if summary.tokens == nil {
                        Label(L("当前范围暂无用量"), systemImage: "chart.bar")
                            .foregroundStyle(palette.secondary).frame(maxWidth: .infinity).padding()
                    } else {
                        HStack {
                            Text((summary.tokens.map(Fmt.human) ?? "—") + " Token")
                                .font(.system(size: Theme.fontSize(22), weight: .semibold))
                            change(summary.previousChange).help(L("环比"))
                            Spacer()
                            Text(L("API 估价")).foregroundStyle(palette.secondary)
                            Text(money.text(summary.usd, summary.cny)).fontWeight(.semibold)
                        }
                        chart(period)
                        HStack(spacing: 5) {
                            Circle().fill(palette.accentFill).frame(width: 8, height: 8)
                            Text(selection.label)
                            Circle().fill(Color.secondary.opacity(0.45)).frame(width: 8, height: 8).padding(.leading, 6)
                            Text(L("上期"))
                            Spacer()
                            Image(systemName: "star").help(L("最常用模型"))
                            Text(summary.favorite ?? "—").lineLimit(1).help(L("最常用模型"))
                            Image(systemName: "speedometer").padding(.leading, 10).help(L("生成速度"))
                            Text(summary.speed.map { String(format: "%.1f tok/s", $0) } ?? "—")
                        }.font(.system(size: Theme.fontSize(12))).foregroundStyle(palette.secondary)
                    }
                }.padding(15).modifier(InsetSurface())

                VStack(alignment: .leading, spacing: 12) {
                    Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 12) {
                        GridRow {
                            Text(L("用量")).gridColumnAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                            Text("Token").frame(maxWidth: .infinity, alignment: .trailing)
                            Text(L("环比")).frame(maxWidth: .infinity, alignment: .trailing)
                            Text(L("同比")).frame(maxWidth: .infinity, alignment: .trailing)
                        }.foregroundStyle(palette.secondary)
                        comparison(.today, ReportSummary(rows, dates.today))
                        comparison(.week, selection == .week ? summary : ReportSummary(rows, dates.week))
                        comparison(.month, ReportSummary(rows, dates.month))
                    }.monospacedDigit()
                    Text(L("按已过天数比较上期和去年同期，缺少数据或基期为零时显示 —。"))
                        .font(.system(size: Theme.fontSize(11))).foregroundStyle(palette.tertiary)
                }.padding(15).modifier(InsetSurface())
            }
        }
    }

    private func chart(_ period: ReportDates.Period) -> some View {
        let days = InsightDates.days(in: period.current)
        let previous = InsightDates.days(in: period.previous)
        let totals = Dictionary(grouping: rows.filter { period.current.contains($0.date) || period.previous.contains($0.date) },
                                by: \.date).mapValues { Double($0.reduce(0) { $0 + $1.tokens }) }
        return DailyBars(days: days, values: days.map { totals[$0] }, previous: previous.map { totals[$0] },
                         color: palette.accentFill) { Fmt.grouped(Int($0)) + " Token" }
    }

    @ViewBuilder private func change(_ value: Double?) -> some View {
        if let value {
            let color = value > 0 ? palette.accent : value < 0 ? palette.ok : palette.secondary
            HStack(spacing: 3) {
                Image(systemName: value > 0 ? "arrow.up.right" : value < 0 ? "arrow.down.right" : "minus")
                Text(String(format: "%.1f%%", abs(value) * 100))
            }.font(.system(size: Theme.fontSize(12), weight: .medium))
                .foregroundStyle(color).padding(.horizontal, 7).padding(.vertical, 3)
                .background(color.opacity(0.09), in: Capsule())
                .accessibilityElement(children: .ignore).accessibilityLabel(String(format: "%+.1f%%", value * 100))
        } else { Text("—").foregroundStyle(palette.tertiary) }
    }

    private func comparison(_ period: RangeKey, _ summary: ReportSummary) -> some View {
        GridRow {
            Text(period.label)
            Text(summary.tokens.map(Fmt.grouped) ?? "—").fontWeight(.medium)
            change(summary.previousChange)
            change(summary.yearChange)
        }
    }
}

struct InsightSessions: View {
    @Environment(\.displayMoney) private var money
    let sessions: [InsightData.Session]
    @State private var order = SessionOrder.tokens
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

    var body: some View {
        let ranked = order.rank(sessions)
        let maximum = ranked.first.flatMap { amount($0, order) } ?? 0
        VStack(alignment: .leading, spacing: 10) {
            if !ranked.isEmpty { overview(ranked) }
            VStack(alignment: .leading, spacing: 12) {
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
                    .font(.system(size: Theme.fontSize(11))).foregroundStyle(palette.secondary)
                if ranked.isEmpty { Text(L("所选范围暂无本机会话")) }
                LazyVStack(spacing: 18) {
                    ForEach(ranked.indices, id: \.self) { index in
                        row(ranked[index], index: index, maximum: maximum)
                    }
                }
            }.padding(15).modifier(InsetSurface())
        }
    }

    private func overview(_ ranked: [InsightData.Session]) -> some View {
        let totals = Dictionary(grouping: ranked, by: \.tool).mapValues { $0.reduce(0) { $0 + $1.tokens } }
        let total = totals.values.reduce(0, +)
        let tools = totals.keys.filter { totals[$0, default: 0] > 0 }.sorted()
        return VStack(spacing: 12) {
            HStack {
                Text(Fmt.human(total) + " Token").font(.system(size: Theme.fontSize(22), weight: .semibold))
                Spacer()
                Text(L("%@ 个会话", ranked.count)).foregroundStyle(palette.secondary)
            }
            if total > 0 {
                GeometryReader { proxy in
                    let available = max(0, proxy.size.width - CGFloat(tools.count - 1) * 2)
                    HStack(spacing: 2) {
                        ForEach(tools, id: \.self) { tool in
                            Rectangle().fill(reportTint(tool))
                                .frame(width: available * CGFloat(totals[tool, default: 0]) / CGFloat(total))
                        }
                    }.clipShape(Capsule())
                }.frame(height: 12).accessibilityHidden(true)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145))], alignment: .leading) {
                    ForEach(tools, id: \.self) { tool in
                        HStack(spacing: 5) {
                            Circle().fill(reportTint(tool)).frame(width: 8, height: 8)
                            Text(reportTool(tool))
                            Text(String(format: "%.1f%%", Double(totals[tool, default: 0]) * 100 / Double(total)))
                                .foregroundStyle(palette.secondary)
                            Spacer(minLength: 0)
                        }.font(.system(size: Theme.fontSize(12)))
                    }
                }
            }
        }.padding(15).modifier(InsetSurface())
    }

    private func amount(_ item: InsightData.Session, _ metric: SessionOrder) -> Double? {
        switch metric {
        case .tokens: Double(item.tokens)
        case .cost: money.amount(item.cost)
        case .duration: item.seconds
        }
    }

    private func display(_ item: InsightData.Session, _ metric: SessionOrder) -> String {
        switch metric {
        case .tokens: Fmt.human(item.tokens) + " Token"
        case .cost: money.text(item.cost)
        case .duration: item.seconds.map { Duration.seconds($0).formatted(.time(pattern: .hourMinuteSecond)) } ?? L("未知")
        }
    }

    private func row(_ item: InsightData.Session, index: Int, maximum: Double) -> some View {
        let title = [item.project, item.model].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 6) {
            HStack {
                Text(String(index + 1)).foregroundStyle(palette.tertiary)
                Text(title.isEmpty ? reportTool(item.tool) : title).fontWeight(.medium).lineLimit(1).help(title)
                Spacer()
                Text(display(item, order)).fontWeight(.semibold)
            }
            InsightBar(value: amount(item, order), maximum: maximum, color: reportTint(item.tool), height: 7)
            HStack(spacing: 14) {
                Text(title.isEmpty ? item.name : reportTool(item.tool) + " · " + item.name)
                    .lineLimit(1).truncationMode(.middle).help(item.name)
                Spacer()
                ForEach(SessionOrder.allCases.filter { $0 != order }) { metric in
                    Text(display(item, metric)).fixedSize()
                }
            }.font(.system(size: Theme.fontSize(11))).foregroundStyle(palette.secondary)
        }
    }
}

struct InsightSubscriptions: View {
    let rows: [InsightData.Row]

    var body: some View {
        let tools = Dictionary(grouping: rows, by: \.tool)
        TimelineView(.everyMinute) { context in
            let month = ReportDates(context.date).month
            let days = InsightDates.days(in: month.current)
            if tools.isEmpty { Text(L("暂无工具用量")) }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .top), GridItem(.flexible(), alignment: .top)], spacing: 10) {
                ForEach(tools.keys.sorted(), id: \.self) { tool in
                    let entries = tools[tool] ?? []
                    let daily = Dictionary(grouping: entries.filter { month.current.contains($0.date) }, by: \.date)
                        .mapValues(InsightSummary.init)
                    SubscriptionReportCard(tool: tool, summary: ReportSummary(entries, month), days: days, daily: daily)
                }
            }
        }
    }
}

private struct SubscriptionReportCard: View {
    @Environment(\.displayMoney) private var money
    let tool: String
    let summary: ReportSummary
    let days: [String]
    let daily: [String: InsightSummary]
    @AppStorage private var yuan: Bool
    @AppStorage private var dollarsFee: String
    @AppStorage private var yuanFee: String

    init(tool: String, summary: ReportSummary, days: [String], daily: [String: InsightSummary]) {
        self.tool = tool
        self.summary = summary
        self.days = days
        self.daily = daily
        let key = "insights.monthlyFee." + tool
        _yuan = AppStorage(wrappedValue: summary.cny != nil && summary.usd == nil, key + ".yuan")
        _dollarsFee = AppStorage(wrappedValue: "", key + ".USD")
        _yuanFee = AppStorage(wrappedValue: "", key + ".CNY")
    }

    // A display change never overwrites a saved subscription price.
    private var fee: Binding<String> {
        Binding(get: {
            let source = yuan ? yuanFee : dollarsFee
            guard yuan != (money.currency == .cny), let raw = ReportSummary.price(source) else { return source }
            guard let converted = money.amount(yuan ? nil : raw, yuan ? raw : nil) else { return "" }
            return String(format: "%.2f", converted)
        }, set: { value in
            yuan = money.currency == .cny
            if money.currency == .cny { yuanFee = value } else { dollarsFee = value }
        })
    }

    var body: some View {
        let estimate = money.amount(summary.usd, summary.cny)
        let ratio = summary.ratio(fee: yuan ? yuanFee : dollarsFee, yuan: yuan, rate: money.rate)
        let color = reportTint(tool)
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(reportTool(tool)).fontWeight(.semibold).lineLimit(1)
                Spacer()
                Text(money.currency.rawValue).foregroundStyle(.secondary)
            }
            HStack {
                Text(money.format(estimate))
                    .font(.system(size: Theme.fontSize(21), weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                Text(L("本月 API 估价")).font(.system(size: Theme.fontSize(12))).foregroundStyle(.secondary)
            }
            if estimate != nil {
                DailyBars(days: days, values: days.map { money.amount(daily[$0]?.dollars, daily[$0]?.yuan) },
                          color: color, format: { money.format($0) })
            } else {
                Text(summary.usd == nil && summary.cny == nil ? L("本月暂无同币种估价") : L("暂无汇率")).foregroundStyle(.secondary)
                    .font(.system(size: Theme.fontSize(12))).frame(height: 54)
            }
            HStack {
                Text(L("月费")).foregroundStyle(.secondary)
                TextField("—", text: fee)
                    .textFieldStyle(.roundedBorder).frame(width: 80)
                    .accessibilityLabel(reportTool(tool) + " · " + L("月费"))
                Spacer()
                Text(ratio.map { String(format: "%.2f×", $0) } ?? "—")
                    .fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.65)
                    .help(L("估价 / 月费")).accessibilityLabel(L("估价 / 月费"))
            }
            if !fee.wrappedValue.isEmpty && ReportSummary.price(fee.wrappedValue) == nil {
                Text(L("请输入大于零的月费")).foregroundStyle(.orange)
            }
        }.padding(15).modifier(InsetSurface())
    }
}
