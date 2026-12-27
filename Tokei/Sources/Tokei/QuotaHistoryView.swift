import AppKit
import Charts
import SwiftUI

extension QuotaHistoryTool {
    var tint: Color {
        switch self {
        case .claude: return Theme.claude
        case .codex: return Theme.codex
        case .antigravity: return Theme.gemini
        case .go: return Theme.opencode
        }
    }
}

private enum QuotaHistorySpan: Int, CaseIterable, Identifiable {
    case hour = 1
    case sixHours = 6
    case day = 24
    case week = 168
    case month = 720
    case year = 8760

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .hour: return "1h"
        case .sixHours: return "6h"
        case .day: return "24h"
        case .week: return L("1周")
        case .month: return L("1月")
        case .year: return L("1年")
        }
    }
    var axisStride: Int {
        switch self {
        case .hour: return 1
        case .sixHours: return 2
        case .day: return 6
        case .week: return 24
        default: return 24
        }
    }
    /// 跨度超过一天时,每个刻度都写 HH:mm 会重复出现 00:00,改标日期。
    var axisShowsDate: Bool { rawValue >= 168 }
    /// 额度% 快照只留 7 天,再长的跨度没有曲线可画,改用账本里的每日消耗。
    var showsDailyTokens: Bool { self == .month || self == .year }
    var days: Int { max(rawValue / 24, 1) }
}

private struct QuotaHistoryFrame {
    var now: Date
    var start: Date
    var projection: QuotaHistoryProjection
    var latestRecovery: QuotaChangeEvent?
    /// Newest reading before this span, so an empty chart can say readings stopped rather than never started.
    var lastReading: Date?
    /// 每天用了多少额度。取本机留着的全部快照（最多 7 天），不跟着上面的跨度走，
    /// 否则选 24h 时只剩今天和半个昨天。
    var daily: [QuotaDailyConsumption]
}

struct QuotaHistoryView: View {
    @Environment(\.displayMoney) private var money
    private static let collapsedCycleLimit = 8

    @ObservedObject var history: QuotaHistoryStore
    let onLoad: () -> Void
    @ObservedObject private var detail = QuotaDetailRepository.shared
    @Binding var tool: QuotaHistoryTool
    let tabs: [QuotaHistoryTool]
    let manageQuota: () -> Void
    let goQuota: ProviderQuotaStat?
    let refreshing: Bool
    let retry: () -> Void
    var claudeQuotaSource: ClaudeQuotaSource = .claudeLogin
    var t3ClaudeInstance: T3ClaudeQuota.Instance?
    var sharedClaudeHistoryInstanceID: String?
    var antigravityAccountKey: String?
    var ledgerDeviceKey: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }
    private var cycleTool: String {
        switch tool {
        case .claude: "claude"
        case .codex: "codex"
        case .antigravity: "antigravity"
        case .go: "opencode-go"
        }
    }
    @State private var span: QuotaHistorySpan = .day
    @State private var antigravityWindow: AntigravityHistoryWindow = .geminiWeek
    @State private var expandedCycleHistory: Set<String> = []

    private var showsT3Claude: Bool { tool == .claude && claudeQuotaSource == .t3Code }

    private var sharedClaudeInstanceID: String? {
        guard tool == .claude, let sharedClaudeHistoryInstanceID else { return nil }
        if showsT3Claude && t3ClaudeInstance?.id != sharedClaudeHistoryInstanceID { return nil }
        return sharedClaudeHistoryInstanceID
    }

    private var cycles: [QuotaCycle] {
        guard !showsT3Claude else { return [] }
        return (detail.payload?.cycles ?? []).filter {
            $0.tool == cycleTool &&
                (tool != .antigravity || $0.window_id == antigravityWindow.rawValue)
        }
        .compactMap { cycle in
            guard let ledgerDeviceKey else { return cycle }
            let devices = detail.payload?.devices ?? []
            guard let tokens = cycle.tokens(for: ledgerDeviceKey, availableDevices: devices) else { return nil }
            if devices == [ledgerDeviceKey] && cycle.tokens == tokens { return cycle }

            // Cost and quota projections apply to the full account cycle.
            var scoped = cycle
            scoped.tokens = tokens
            scoped.devices = [:]
            scoped.cost = nil
            scoped.projection_available = false
            return scoped
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            controls
            if tool == .go {
                GoQuotaHistory(history: history, quota: goQuota, refreshing: refreshing, retry: retry)
            } else {
                standardHistory
            }
        }
        .onAppear(perform: onLoad)
        .onChange(of: tool) { _ in
            if !availableSpans.contains(span) { span = .day }
        }
        .onChange(of: filtersMergedLedger) { _ in
            if !availableSpans.contains(span) { span = .day }
        }
        .onChange(of: showsT3Claude) { _ in
            if !availableSpans.contains(span) { span = .day }
        }
    }

    @ViewBuilder
    private var standardHistory: some View {
        if showsT3Claude {
            Text(["T3 Code", t3ClaudeInstance?.name].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: Theme.fontSize(11)))
                .foregroundStyle(.secondary)
        } else if let current = cycles.first(where: \.current) {
            quotaSurface {
                QuotaCycleCard(cycle: current, tint: tool.tint, deviceKey: ledgerDeviceKey)
                    .id(current.id)
            }
        } else if detail.payload == nil {
            quotaSurface { cyclePlaceholder(L("正在读取额度周期…")) }
        } else if detail.payload?.missing.contains(cycleTool) == true {
            quotaSurface { cyclePlaceholder(missingHint(cycleTool)) }
        } else if let ledgerDeviceKey, ledgerDeviceKey != DeviceScope.localLedgerKey {
            quotaSurface { cyclePlaceholder(L("%@ 暂无本周期用量记录", ledgerDeviceKey)) }
        }

        if span.showsDailyTokens {
            dailyTokensSection
            pastCycles
        } else {
            let frame = makeFrame()
            quotaCurveSection(frame)
            pastCycles
            dailyConsumptionSection(frame.daily)
            changesSection(frame.projection)
            if tool != .antigravity && !showsT3Claude && sharedClaudeInstanceID == nil {
                activitySection(frame.projection)
            }
        }
        footnote
    }

    @ViewBuilder
    private var pastCycles: some View {
        let past = cycles.filter { !$0.current }.sorted { $0.start > $1.start }
        if !past.isEmpty { quotaSurface { completedCyclesSection(cycleTool, past) } }
    }

    private func quotaSurface<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(InsetSurface())
    }

    private func quotaCurveSection(_ frame: QuotaHistoryFrame) -> some View {
        quotaSurface {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("剩余额度变化曲线"))
                        .font(.system(size: Theme.fontSize(13), weight: .semibold))
                    Spacer()
                    if !frame.projection.lineData.isEmpty {
                        ForEach(frame.projection.windowNames.filter { window in
                            frame.projection.lineData.contains { $0.window == window }
                        }, id: \.self) { window in
                            HStack(spacing: 4) {
                                Capsule().fill(seriesColor(for: window)).frame(width: 10, height: 2)
                                Text(L(window))
                                    .font(.system(size: Theme.fontSize(10)))
                                    .foregroundStyle(palette.secondary)
                            }
                        }
                    }
                }
                if let recovery = frame.latestRecovery {
                    // An empty chart already offers the longer span.
                    recoveryNotice(recovery, start: frame.start,
                                   linksToChart: !frame.projection.lineData.isEmpty)
                }
                if frame.projection.lineData.isEmpty { emptyState(lastReading: frame.lastReading) }
                else { quotaChart(frame) }
            }
        }
    }

    private func recoveryNotice(_ event: QuotaChangeEvent, start: Date, linksToChart: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.up.circle.fill")
                .foregroundStyle(seriesColor(for: event.window))
            VStack(alignment: .leading, spacing: 3) {
                Text(event.isFullRecovery ? L("最近回满") : L("最近回升"))
                    .font(.system(size: Theme.fontSize(10.5), weight: .semibold))
                    .foregroundStyle(Color.primary)
                Text("\(Self.eventTimeFormatter.string(from: event.timestamp)) · \(L(event.window)) · \(String(format: "%.0f%% → %.0f%%", event.previousRemaining, event.remaining))")
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.82))
            }
            Spacer(minLength: 4)
            if linksToChart && event.timestamp < start {
                Button(L("查看曲线")) { span = .week }
                    .font(.system(size: Theme.fontSize(10), weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(tool.tint)
            }
        }
        .padding(10)
        .background(tool.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    /// 每天用掉了周额度的多少个百分点（issue #85）。Codex 看周额度，Claude 看周 · 全部。
    @ViewBuilder
    private func dailyConsumptionSection(_ daily: [QuotaDailyConsumption]) -> some View {
        let window = tool == .antigravity ? antigravityWindow.title
            : tool == .codex ? tool.windowNames[0] : tool.windowNames[1]
        let rows = Array(daily.filter { $0.window == window }.prefix(7))
        if !rows.isEmpty {
            let largest = max(rows.map(\.consumed).max() ?? 0, 0.1)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L("每天用了多少额度"))
                        .font(.system(size: Theme.fontSize(12), weight: .bold))
                        .foregroundStyle(Color.primary)
                    Text(L(window))
                        .font(.system(size: Theme.fontSize(9.5), weight: .semibold))
                        .foregroundStyle(tool.tint)
                }
                ForEach(rows) { row in
                    HStack(spacing: 8) {
                        Text(Calendar.current.isDateInToday(row.dayStart)
                             ? L("今天") : Self.dayFormatter.string(from: row.dayStart))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Color.secondary)
                            .frame(width: 40, alignment: .leading)
                        GeometryReader { proxy in
                            Capsule()
                                .fill(seriesColor(for: row.window).opacity(row.isComplete ? 0.85 : 0.4))
                                .frame(width: max(2, proxy.size.width * CGFloat(row.consumed / largest)))
                        }
                        .frame(width: 96, height: 7)
                        Text(row.isComplete
                             ? String(format: "%.1f%%", row.consumed)
                             : L("约 %@", String(format: "%.1f%%", row.consumed)))
                            .font(.system(size: Theme.fontSize(10.5), weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.primary)
                            .frame(width: 64, alignment: .trailing)
                        if row.refills > 0 {
                            Text(L("回满 ×%@", row.refills))
                                .font(.system(size: Theme.fontSize(9)))
                                .foregroundStyle(Color.secondary)
                        }
                        Spacer()
                    }
                }
            }
        }
    }

    private var footnote: some View {
        Text(sharedClaudeInstanceID != nil && !span.showsDailyTokens
             ? L("此曲线共用 Claude 登录和已关联 T3 实例的额度记录。")
             : showsT3Claude
             ? L("额度曲线来自所选 T3 Claude 实例的本机快照，仅记录有效读数。")
             : span.showsDailyTokens
             ? L("长跨度画的是每日真实 token 消耗，已合并所有设备的账本（CLI 清理旧日志也不缩水）；额度百分比快照只保留 7 天，画不了这么长。")
             : tool == .antigravity
             ? L("Antigravity 额度来自本机定时快照；不同额度窗口分别记录，缺失或过期读数会跳过。历史从开始采集后逐步积累。")
             : L("额度曲线来自本机定时快照；每日用量是当天剩余额度下降之和，回满不抵扣，当天有一头没采到的标「约」；模型标记来自同一分钟内本地会话 token 增量，仅表示相关活动，不等同于官方逐模型扣费归因。"))
            .font(.system(size: Theme.fontSize(9.5)))
            .foregroundStyle(Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func missingHint(_ tool: String) -> String {
        switch tool {
        case "claude":
            return L("Claude Code 还没有周额度卡片：可打开 Claude Desktop 的 Usage 页面，")
                + L("或在设置中开启 Claude Code CLI 额度查询。")
        default:
            return L("Codex 还没有周额度卡片：跑一次 codex 让它刷新额度读数。")
        }
    }

    private func completedCyclesSection(
        _ tool: String,
        _ cycles: [QuotaCycle]
    ) -> some View {
        let peak = max(cycles.map(\.tokens).max() ?? 1, 1)
        let uneven = cycles.contains { !$0.isMonthly && $0.durationDays < 6.5 }
        let planChanged = cycles.contains { $0.plan_change == true }
        let expanded = expandedCycleHistory.contains(tool)
        let visibleCycles = expanded
            ? cycles
            : Array(cycles.prefix(Self.collapsedCycleLimit))
        let hiddenCount = max(0, cycles.count - Self.collapsedCycleLimit)
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("过往周期对比"))
                .font(.system(size: Theme.fontSize(11), weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.82))
            if uneven || planChanged {
                Text(planChanged
                     ? L("不足 7 天的是额度提前回满或中途换了套餐，长度和额度不一样，不能直接比。")
                     : L("不足 7 天的是重置时间被提前重锚，额度提前回满，长度不一样不能直接比。"))
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(visibleCycles) { cycle in
                HStack(spacing: 8) {
                    Text("\(Fmt.day(cycle.start)) → \(Fmt.day(cycle.end))")
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 92, alignment: .leading)
                    Text(L("%@天", String(format: "%.1f", cycle.durationDays)))
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 38, alignment: .trailing)
                    GeometryReader { geometry in
                        Capsule()
                            .fill(cycleTint(tool).opacity(0.55))
                            .frame(
                                width: geometry.size.width
                                    * CGFloat(cycle.tokens) / CGFloat(peak)
                            )
                    }
                    .frame(height: 7)
                    Text((cycle.approx ? "≈" : "") + Fmt.human(cycle.tokens))
                        .font(.system(size: Theme.fontSize(11), weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.primary.opacity(0.82))
                        .frame(width: 52, alignment: .trailing)
                    Text(cycle.costLabel(in: money).map { "≈ " + $0 } ?? "—")
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                        .frame(width: 66, alignment: .trailing)
                        .minimumScaleFactor(0.7)
                        .help(cycle.costLabel(in: money).map { L("这个周期约花了 %@", $0) } ?? "")
                    // 按最宽的「用到100%」留列宽：译文（使用率 100%）更长，写死 52 会截成「…」
                    ZStack(alignment: .trailing) {
                        Text(L("用到%@%%", "100")).hidden()
                        Text(cycle.used_pct.map { L("用到%@%%", String(format: "%.0f", $0)) } ?? "—")
                    }
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 52, alignment: .trailing)
                }
            }
            if hiddenCount > 0 {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        if expanded {
                            expandedCycleHistory.remove(tool)
                        } else {
                            expandedCycleHistory.insert(tool)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        Text(expanded ? L("收起更早周期") : L("查看更早的 %@ 个周期", hiddenCount))
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: Theme.fontSize(9.5), weight: .semibold))
                    .foregroundStyle(cycleTint(tool).opacity(0.9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
    }

    private func cycleTint(_ tool: String) -> Color {
        switch tool {
        case "antigravity": return Theme.gemini
        case "claude": return Theme.claude
        default: return Theme.codex
        }
    }

    private func cyclePlaceholder(_ text: String) -> some View {
        HStack {
            Spacer()
            Text(text)
                .font(.system(size: Theme.fontSize(11)))
                .foregroundStyle(Color.secondary)
            Spacer()
        }
        .frame(height: 58)
    }

    // MARK: - 长跨度每日消耗

    private var dailyTokensSection: some View {
        let points = recentDailyPoints
        let claude = points.reduce(0) { $0 + $1.c }
        let codex = points.reduce(0) { $0 + $1.x }
        return quotaSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    dailyStat("Claude Code", claude, Theme.claude)
                    dailyStat("Codex", codex, Theme.codex)
                    dailyStat(L("合计"), claude + codex, Color.primary)
                }
                if points.isEmpty {
                    dailyEmpty
                } else {
                    QuotaDailyChart(points: points)
                }
            }
        }
    }

    private var recentDailyPoints: [QuotaDailyPoint] {
        // 账本只存有用量的日子,按行数取后 N 条会跨出区间,必须按日期截断。
        let cutoff = Calendar.current.date(
            byAdding: .day, value: -(span.days - 1), to: Date()
        ) ?? Date()
        let key = Self.dayKeyFormatter.string(from: cutoff)
        return (detail.payload?.daily ?? []).filter { $0.d >= key }
    }

    private func dailyStat(_ title: String, _ tokens: Int, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: Theme.fontSize(9.5)))
                .foregroundStyle(Color.secondary)
            Text(Fmt.human(tokens))
                .font(.system(size: Theme.fontSize(19), weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(Fmt.grouped(tokens))
                .font(.system(size: Theme.fontSize(9), design: .monospaced))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dailyEmpty: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: Theme.fontSize(24)))
                .foregroundStyle(Theme.codex.opacity(0.8))
            Text(L("账本里还没有这个区间的用量"))
                .font(.system(size: Theme.fontSize(12), weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.82))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 210)
    }

    private var filtersMergedLedger: Bool {
        guard let ledgerDeviceKey else { return false }
        return detail.payload?.devices != [ledgerDeviceKey]
    }

    private var availableSpans: [QuotaHistorySpan] {
        QuotaHistorySpan.allCases.filter { !($0.showsDailyTokens && (filtersMergedLedger || tool == .antigravity || showsT3Claude)) }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            toolbar(.regular)
            toolbar(.tight)
            toolbar(.tight, menu: true)
            toolbar(.dense, menu: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toolbar(_ spacing: QuotaChips.Spacing, menu: Bool = false) -> some View {
        HStack(spacing: 6) {
            QuotaChips(tools: tabs, spacing: spacing, selected: tool) { tool = $0 }
            IconButton(icon: "slider.horizontal.3", label: L("管理标签"), iconOnly: true, action: manageQuota)
                .fixedSize()
            // Go has its own time range inside the chart.
            if tool != .go {
                Spacer(minLength: 0)
                if tool == .antigravity {
                    QuotaMenu(selection: $antigravityWindow, items: AntigravityHistoryWindow.allCases,
                              label: "Antigravity", title: { L($0.title) }, palette: palette)
                }
                if menu {
                    QuotaMenu(selection: $span, items: availableSpans, label: L("时间范围"),
                              title: \.label, palette: palette)
                        .fixedSize()
                } else {
                    SegmentedTabs(selection: $span, items: availableSpans, style: .wide, title: \.label)
                        .fixedSize()
                        .accessibilityLabel(L("时间范围"))
                }
            }
        }
    }

    private func quotaChart(_ frame: QuotaHistoryFrame) -> some View {
        QuotaHistoryChart(
            projection: frame.projection,
            start: frame.start,
            end: frame.now,
            span: span,
            colors: Dictionary(
                uniqueKeysWithValues: frame.projection.windowNames.map {
                    ($0, seriesColor(for: $0))
                }
            )
        )
    }

    private func emptyState(lastReading: Date?) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: Theme.fontSize(24)))
                .foregroundStyle(tool.tint.opacity(0.8))
            if let lastReading {
                // Readings exist, just not in this span: the source stopped reporting.
                Text(L("最近 %@ 没有额度读数", span.label))
                    .font(.system(size: Theme.fontSize(12), weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.82))
                Text(L("上次读数 %@", Self.eventTimeFormatter.string(from: lastReading)))
                    .font(.system(size: Theme.fontSize(10), design: .monospaced))
                    .foregroundStyle(Color.secondary)
                if span.rawValue < QuotaHistorySpan.week.rawValue {
                    Button(L("查看 1 周")) { span = .week }
                        .font(.system(size: Theme.fontSize(10), weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(tool.tint)
                        .padding(.top, 2)
                }
            } else {
                Text(L("正在开始记录额度轨迹"))
                    .font(.system(size: Theme.fontSize(12), weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.82))
                Text(L("Meterly 每 30 秒刷新，曲线按分钟聚合。保持应用运行后，这里会逐步出现数据。"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 210)
    }

    private func changesSection(_ projection: QuotaHistoryProjection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("最近额度变化"))
                .font(.system(size: Theme.fontSize(12), weight: .bold))
                .foregroundStyle(Color.primary)
            if projection.changeEvents.isEmpty {
                Text(L("当前时间范围内还没有检测到明显额度变化"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Color.secondary)
            } else {
                ForEach(Array(projection.changeEvents.prefix(8))) { event in
                    HStack(spacing: 8) {
                        Text((span.axisShowsDate ? Self.eventTimeFormatter : Self.timeFormatter)
                            .string(from: event.timestamp))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Color.secondary)
                            .frame(width: span.axisShowsDate ? 78 : 40, alignment: .leading)
                        // 列宽按这个工具最长的窗口名来定：中文 42 点够用，
                        // 译文（Semaine · Fable）会折成两行，各行也要对齐。
                        ZStack(alignment: .leading) {
                            ForEach(tool.windowNames, id: \.self) { Text(L($0)).hidden() }
                            Text(L(event.window))
                                .foregroundStyle(tool.tint)
                        }
                        .font(.system(size: Theme.fontSize(9.5), weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 42, alignment: .leading)
                        Text(String(format: "%+.1f%%", event.change))
                            .font(.system(size: Theme.fontSize(10.5), weight: .semibold, design: .monospaced))
                            .foregroundStyle(event.isRecovery ? seriesColor(for: event.window) : Color.primary)
                            .frame(width: 62, alignment: .trailing)
                        Text(event.isRecovery
                             ? (event.isFullRecovery ? L("回满") : L("回升"))
                             : L("%@ 分钟", event.durationMinutes))
                            .font(.system(size: Theme.fontSize(9.5)))
                            .foregroundStyle(Color.secondary)
                        activityText(event.activity)
                        Spacer()
                    }
                }
            }
        }
    }

    private func activitySection(_ projection: QuotaHistoryProjection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("模型活动标记"))
                .font(.system(size: Theme.fontSize(12), weight: .bold))
                .foregroundStyle(Color.primary)
            if projection.activityEvents.isEmpty {
                Text(L("尚未检测到该工具的模型 token 增量"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Color.secondary)
            } else {
                ForEach(Array(projection.activityEvents.prefix(8))) { event in
                    HStack(spacing: 8) {
                        Text(Self.timeFormatter.string(
                            from: Date(timeIntervalSince1970: TimeInterval(event.timestamp))
                        ))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Color.secondary)
                            .frame(width: 40, alignment: .leading)
                        activityText(event.activity)
                        Spacer()
                    }
                }
            }
        }
    }

    private func activityText(_ activity: [QuotaModelActivity]) -> some View {
        Text(activity.map { "\($0.model) +\(Fmt.human($0.tokenDelta))" }.joined(separator: " · "))
            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            .foregroundStyle(Color.primary.opacity(0.82))
            .lineLimit(1)
    }

    private func makeFrame() -> QuotaHistoryFrame {
        let now = Date()
        let start = now.addingTimeInterval(TimeInterval(-span.rawValue * 60 * 60))
        let cutoff = Int(start.timeIntervalSince1970)
        let sharedID = sharedClaudeInstanceID
        let points: [QuotaHistoryPoint]
        if let sharedID {
            points = history.t3ClaudePoints(for: sharedID, includingClaudeLogin: true)
        } else if showsT3Claude {
            points = t3ClaudeInstance.map { history.t3ClaudePoints(for: $0.id) } ?? []
        } else if tool == .antigravity {
            points = history.antigravityPoints(for: antigravityAccountKey)
        } else {
            points = history.points
        }
        return QuotaHistoryFrame(
            now: now,
            start: start,
            projection: QuotaHistoryProjection(
                points: points.filter { $0.timestamp >= cutoff },
                tool: tool,
                selectedWindow: tool == .antigravity ? antigravityWindow.title : nil,
                breakOnMissingClaudeReadings: sharedID != nil
            ),
            latestRecovery: QuotaHistoryProjection.latestRecovery(
                from: points, tool: tool,
                selectedWindow: tool == .antigravity ? antigravityWindow.title : nil,
                breakOnMissingClaudeReadings: sharedID != nil
            ),
            lastReading: QuotaHistoryProjection.latestReading(
                in: points, tool: tool,
                selectedWindow: tool == .antigravity ? antigravityWindow.title : nil
            ),
            daily: QuotaHistoryProjection.dailyConsumption(from: points, tool: tool, breakOnMissingClaudeReadings: sharedID != nil)
        )
    }

    private func seriesColor(for window: String) -> Color {
        switch (tool, window) {
        case (.claude, "5 小时"): // l10n-ignore
            return Color(red: 1.00, green: 0.43, blue: 0.28)
        case (.claude, "周 · 全部"): // l10n-ignore
            return Color(red: 0.66, green: 0.55, blue: 1.00)
        case (.claude, "周 · Fable"): // l10n-ignore
            return Color(red: 1.00, green: 0.72, blue: 0.16)
        case (.codex, "周"): // l10n-ignore
            return Theme.codex
        case (.antigravity, "Claude/GPT 周"): // l10n-ignore
            return Theme.claude
        default:
            return tool.tint
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd"
        return formatter
    }()

    private static let eventTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private static let dayKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

/// 长跨度下画每日真实 token 消耗:额度% 快照只保留 7 天,月/年区间没有曲线可画。
private struct QuotaDailyChart: View {
    let points: [QuotaDailyPoint]

    @State private var hover: QuotaDailyPoint?

    private struct Bar: Identifiable {
        var id: String { "\(day.timeIntervalSince1970)-\(tool)" }
        var day: Date
        var tool: String
        var tokens: Int
    }

    private var bars: [Bar] {
        points.flatMap { point -> [Bar] in
            guard let day = Self.dayFormatter.date(from: point.d) else { return [] }
            return [
                Bar(day: day, tool: "Claude Code", tokens: point.c),
                Bar(day: day, tool: "Codex", tokens: point.x),
            ]
        }
    }

    var body: some View {
        Chart(bars) { bar in
            BarMark(
                x: .value(L("日期"), bar.day, unit: .day),
                y: .value("Token", bar.tokens)
            )
            .foregroundStyle(by: .value(L("工具"), bar.tool))
        }
        .chartForegroundStyleScale(
            domain: ["Claude Code", "Codex"],
            range: [Theme.claude, Theme.codex]
        )
        .chartLegend(position: .top, alignment: .trailing, spacing: 10)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: axisStrideDays)) { _ in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.06))
                AxisValueLabel(format: .dateTime.month(.twoDigits).day(.twoDigits))
                    .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                    .foregroundStyle(Color.secondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let tokens = value.as(Int.self) {
                        Text(Fmt.human(tokens))
                    }
                }
                .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                .foregroundStyle(Color.secondary)
            }
        }
        .frame(height: 235)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                let plot = geometry[proxy.plotAreaFrame]
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard plot.contains(location),
                                  let date: Date = proxy.value(atX: location.x - plot.minX)
                            else {
                                hover = nil
                                return
                            }
                            hover = nearestPoint(to: date)
                        case .ended:
                            hover = nil
                        }
                    }
                if let hover {
                    hoverBubble(hover, plot: plot)
                }
            }
        }
    }

    private var axisStrideDays: Int {
        max(points.count / 8, 1)
    }

    private func nearestPoint(to date: Date) -> QuotaDailyPoint? {
        let key = Self.dayFormatter.string(from: date)
        return points.first { $0.d == key }
    }

    private func hoverBubble(_ point: QuotaDailyPoint, plot: CGRect) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(point.d)
                .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.primary)
            hoverRow("Claude Code", point.c, Theme.claude)
            hoverRow("Codex", point.x, Theme.codex)
            Text(L("合计 %@", Fmt.grouped(point.total)))
                .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                .foregroundStyle(Color.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .frame(width: 150, alignment: .leading)
        .modifier(InsetSurface(radius: 7))
        .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
        .offset(x: plot.minX + 6, y: plot.minY + 4)
        .allowsHitTesting(false)
    }

    private func hoverRow(_ title: String, _ tokens: Int, _ tint: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)
            Text(title)
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Color.primary.opacity(0.82))
            Spacer(minLength: 4)
            Text(Fmt.human(tokens))
                .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.primary)
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

/// Owns hover state so pointer movement redraws only the chart, not the parent
/// page and its complete history projection.
private struct QuotaHistoryChart: View {
    private func recoveryAlignment(_ date: Date) -> Alignment {
        let margin = end.timeIntervalSince(start) * 0.1
        if date.timeIntervalSince(start) < margin { return .leading }
        if end.timeIntervalSince(date) < margin { return .trailing }
        return .center
    }

    let projection: QuotaHistoryProjection
    let start: Date
    let end: Date
    let span: QuotaHistorySpan
    let colors: [String: Color]

    @State private var hover: (sample: QuotaHoverSample, x: CGFloat)?

    var body: some View {
        let recoveryIDs = Set(projection.recoveryEvents.map(\.id))
        let domain = max(end.timeIntervalSince(start), 1)
        Chart {
            ForEach(projection.waitingGaps) { gap in
                let gapEnd = gap.end ?? end
                RectangleMark(
                    xStart: .value(L("时间"), gap.start),
                    xEnd: .value(L("时间"), gapEnd)
                )
                .foregroundStyle(Color.primary.opacity(0.05))
                .annotation(position: .overlay, alignment: .center) {
                    // Narrow gaps keep only the band; the label would spill over the lines.
                    if gapEnd.timeIntervalSince(gap.start) / domain >= 0.14 {
                        Text(L("等待 T3 读数"))
                            .font(.system(size: Theme.fontSize(9)))
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }
                }
            }
            ForEach(projection.lineData) { item in
                if item.window == projection.windowNames.last {
                    AreaMark(
                        x: .value(L("时间"), item.timestamp),
                        y: .value(L("剩余额度"), item.remaining),
                        series: .value(L("额度窗口"), item.seriesID)
                    )
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle((colors[item.window] ?? Theme.claude).opacity(0.12))
                }
                LineMark(
                    x: .value(L("时间"), item.timestamp),
                    y: .value(L("剩余额度"), item.remaining),
                    series: .value(L("额度窗口"), item.seriesID)
                )
                .foregroundStyle(by: .value(L("额度窗口"), L(item.window)))
                .interpolationMethod(.stepEnd)
                .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
            ForEach(projection.markerData) { item in
                let isLatest = projection.latestDatumIDs.contains(item.id)
                let isRecovery = recoveryIDs.contains(item.id)
                PointMark(
                    x: .value(L("活动时间"), item.timestamp),
                    y: .value(L("活动额度"), item.remaining)
                )
                .foregroundStyle(by: .value(L("额度窗口"), L(item.window)))
                .symbol(isRecovery ? .diamond : .circle)
                .symbolSize(isRecovery ? 64 : (isLatest ? 16 : 8))
                .opacity(isRecovery || isLatest ? 1 : 0.62)
            }
            if let recovery = projection.recoveryEvents.first {
                RuleMark(x: .value(L("时间"), recovery.timestamp))
                    .foregroundStyle((colors[recovery.window] ?? Theme.codex).opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, alignment: recoveryAlignment(recovery.timestamp)) {
                        Text(recovery.isFullRecovery ? L("回满") : L("回升"))
                            .font(.system(size: Theme.fontSize(9), weight: .semibold))
                            .fixedSize()
                            .foregroundStyle(colors[recovery.window] ?? Theme.codex)
                    }
            }
        }
        .chartXScale(domain: start ... end)
        .chartYScale(domain: 0 ... 100, range: .plotDimension(padding: 5))
        // 图例显示译名；颜色仍按数据里的窗口标识取，两边同一个顺序对上。
        .chartForegroundStyleScale(
            domain: projection.windowNames.map { L($0) },
            range: projection.windowNames.map { colors[$0] ?? Theme.claude }
        )
        .chartLegend(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: span.axisStride)) { value in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.06))
                AxisTick().foregroundStyle(Color.primary.opacity(0.18))
                AxisValueLabel(
                    format: span.axisShowsDate
                        ? .dateTime.month(.twoDigits).day(.twoDigits)
                        : .dateTime.hour().minute(),
                    anchor: value.index == value.count - 1 ? .topTrailing : .top
                )
                    .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                    .foregroundStyle(Color.secondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let number = value.as(Int.self) {
                        Text("\(number)%")
                    }
                }
                .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                .foregroundStyle(Color.secondary)
            }
        }
        .frame(height: 190)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                let plot = geometry[proxy.plotAreaFrame]
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard plot.contains(location),
                                  let date: Date = proxy.value(atX: location.x - plot.minX),
                                  let sample = projection.nearestHoverSample(to: date),
                                  let x = proxy.position(forX: sample.timestamp)
                            else {
                                hover = nil
                                return
                            }
                            hover = (sample: sample, x: x + plot.minX)
                        case .ended:
                            hover = nil
                        }
                    }
                if let hover {
                    hoverBubble(at: hover, plot: plot)
                }
            }
        }
    }

    @ViewBuilder
    private func hoverBubble(
        at hover: (sample: QuotaHoverSample, x: CGFloat),
        plot: CGRect
    ) -> some View {
        if !hover.sample.rows.isEmpty {
            let bubbleWidth: CGFloat = 154
            let rightmost = max(plot.minX, plot.maxX - bubbleWidth)
            let anchor = min(
                max(hover.x - bubbleWidth / 2, plot.minX),
                rightmost
            )
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.primary.opacity(0.32))
                    .frame(width: 1, height: plot.height)
                    .position(x: hover.x, y: plot.midY)
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.timeFormatter.string(from: hover.sample.timestamp))
                        .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.primary)
                    ForEach(hover.sample.rows) { row in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(colors[row.window] ?? Theme.claude)
                                .frame(width: 5, height: 5)
                            Text(L(row.window))
                                .font(.system(size: Theme.fontSize(9)))
                                .foregroundStyle(Color.primary.opacity(0.82))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(String(format: "%.1f%%", row.remaining))
                                .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.primary)
                        }
                    }
                    if !hover.sample.activity.isEmpty {
                        Text(
                            hover.sample.activity
                                .map { "\($0.model) +\(Fmt.human($0.tokenDelta))" }
                                .joined(separator: " · ")
                        )
                        .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
                .frame(width: bubbleWidth, alignment: .leading)
                .modifier(InsetSurface(radius: 7))
                .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                .offset(x: anchor, y: plot.minY + 4)
                .allowsHitTesting(false)
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

/// Size each menu to its current selection so hidden choices don't displace the time range.
private struct QuotaMenu<Item: Equatable>: View {
    @Binding var selection: Item
    let items: [Item]
    let label: String
    let title: (Item) -> String
    let palette: PopoverPalette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        let current = title(selection)
        HStack(spacing: 5) {
            Text(current)
                .font(.system(size: Theme.fontSize(12), weight: .medium))
                .foregroundStyle(palette.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .truncationMode(.tail)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: Theme.fontSize(8.5), weight: .semibold))
                .foregroundStyle(palette.secondary)
                .fixedSize()
        }
        .padding(.horizontal, 7)
        .frame(height: 32)
        .background(palette.sunken, in: shape)
        .overlay { shape.strokeBorder(palette.rule, lineWidth: 0.75) }
        .accessibilityHidden(true)
        .overlay {
            QuotaMenuButton(label: label, current: current, titles: items.map(title)) { index in
                selection = items[index]
            }
        }
    }
}

private struct QuotaMenuButton: NSViewRepresentable {
    let label: String
    let current: String
    let titles: [String]
    let select: (Int) -> Void

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.open(_:)))
        button.isBordered = false
        button.setAccessibilityRole(.popUpButton)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.button = self
        button.setAccessibilityLabel(label)
        button.setAccessibilityValue(current)
        button.toolTip = current
    }

    func makeCoordinator() -> Coordinator { Coordinator(button: self) }

    @MainActor
    final class Coordinator: NSObject {
        var button: QuotaMenuButton

        init(button: QuotaMenuButton) { self.button = button }

        @objc func open(_ anchor: NSButton) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for (index, title) in button.titles.enumerated() {
                let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                item.state = title == button.current ? .on : .off
                menu.addItem(item)
            }
            let y = anchor.isFlipped ? anchor.bounds.maxY + 4 : anchor.bounds.minY - 4
            menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: y), in: anchor)
        }

        @objc private func pick(_ item: NSMenuItem) {
            guard button.titles.indices.contains(item.tag) else { return }
            button.select(item.tag)
        }
    }
}

private struct GoQuotaHistory: View {
    @ObservedObject var history: QuotaHistoryStore
    let quota: ProviderQuotaStat?
    let refreshing: Bool
    let retry: () -> Void
    @State private var selected: GoWindow = .rolling
    @State private var span: QuotaHistorySpan = .day
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }
    private var tint: Color { Theme.opencode }

    var body: some View {
        let now = Date()
        let reading = quota?.goHistoryReading(at: now)
        let stale = quota?.stale == true || (quota?.available == true && reading == nil)
        HStack {
            Text("OpenCode Go · " + L("剩余额度")).fontWeight(.semibold)
            Spacer()
            if let device = quota?.device { Text(device).lineLimit(1) }
            if let updated = quota?.updated {
                Text(L("更新于 %@", Fmt.localTime(updated)))
                    .foregroundStyle(palette.secondary)
            }
            if stale { Text(L("读数已过期")).foregroundStyle(.orange) }
        }
        .font(.system(size: Theme.fontSize(12)))
        if let quota, quota.available, !quota.windows.isEmpty {
            HStack(spacing: 10) {
                ForEach(GoWindow.allCases) { window in
                    windowButton(window, quota: quota, now: now, stale: stale)
                }
            }
        }
        if reading == nil {
            HStack {
                Text(refreshing ? L("正在读取额度…") : L("暂无有效读数，请检查 OpenCode Go 登录状态或网络。"))
                Spacer()
                Button(L("重新读取"), action: retry)
                    .buttonStyle(PopoverButtonStyle()).disabled(refreshing)
            }
            .font(.system(size: Theme.fontSize(12)))
            .padding(14).modifier(InsetSurface())
        }
        if let key = quota?.account_key, !key.isEmpty {
            curve(account: key, now: now)
        }
        Text(L("仅显示 OpenCode Go 订阅额度，不含 OpenCode 中使用的其他服务。"))
            .font(.system(size: Theme.fontSize(11))).foregroundStyle(palette.secondary)
    }

    private func windowButton(_ window: GoWindow, quota: ProviderQuotaStat, now: Date, stale: Bool) -> some View {
        let row = quota.windows.first { $0.id == window.rawValue }
        let expired = row?.reset.map { $0 <= Int(now.timeIntervalSince1970) } ?? false
        let value = row?.used_pct.flatMap { used -> Double? in
            guard row?.usage_known == true, !expired, (0...100).contains(used) else { return nil }
            return 100 - used
        }
        let active = selected == window
        let shape = RoundedRectangle(cornerRadius: 10)
        return Button { selected = window } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(L(window.title)).fontWeight(.semibold)
                    Spacer()
                    if active { Image(systemName: "checkmark").foregroundStyle(tint) }
                }
                Text(value.map { $0.formatted(.number.precision(.fractionLength(0...1))) + "%" } ?? "—")
                    .font(.system(size: Theme.fontSize(23), weight: .bold))
                if let value {
                    GeometryReader { geo in
                        Capsule().fill(palette.sunken)
                            .overlay(alignment: .leading) {
                                Capsule().fill(tint).frame(width: geo.size.width * value / 100)
                            }
                    }.frame(height: 4)
                } else {
                    Color.clear.frame(height: 4)
                }
                Text(expired ? L("已重置") : row?.reset.map { L("%@ 重置", Fmt.localTime($0)) } ?? "—")
                    .font(.system(size: Theme.fontSize(11))).foregroundStyle(palette.secondary)
            }
            .padding(13)
            .background(active ? tint.opacity(0.10) : Color.clear, in: shape)
            .modifier(InsetSurface(radius: 10))
            .overlay { if active { shape.strokeBorder(tint, lineWidth: 1.5) } }
            .opacity(stale ? 0.65 : 1)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func curve(account: String, now: Date) -> some View {
        let start = now.addingTimeInterval(-Double(span.rawValue) * 3600)
        let points = history.goPoints(for: account).filter {
            (Int(start.timeIntervalSince1970)...Int(now.timeIntervalSince1970)).contains($0.timestamp)
        }
        let projection = QuotaHistoryProjection(points: points, tool: .go, selectedWindow: selected.title)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L(selected.title) + " · " + L("剩余额度")).fontWeight(.semibold)
                Spacer()
                SegmentedTabs(selection: $span, items: [.hour, .sixHours, .day], style: .wide, title: \.label)
                    .fixedSize().accessibilityLabel(L("时间范围"))
            }
            if projection.lineData.count >= 2 {
                QuotaHistoryChart(projection: projection, start: start, end: now, span: span,
                                  colors: [selected.title: tint])
            } else {
                Text(projection.lineData.isEmpty ? L("此范围内暂无额度读数") : L("已记录首个读数，等待下一次采样。"))
                    .foregroundStyle(palette.secondary).padding(.vertical, 8)
            }
        }
        .padding(15).modifier(InsetSurface())
    }
}
