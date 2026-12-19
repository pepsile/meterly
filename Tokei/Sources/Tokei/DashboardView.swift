import AppKit
import SwiftUI

struct DailyCost: Codable, Identifiable {
    var date: String
    var claude: Double
    var codex: Double
    var codex_reserve: Double? = nil
    var gemini: Double? = nil
    var pi: Double = 0
    var deepseek_harness: Double?
    var cny_by_tool: [String: Double]? = nil
    var cost_cny: Double? = nil
    var total: Double
    var c_in: Int = 0
    var c_out: Int = 0
    var c_cr: Int = 0
    var c_cw: Int = 0
    var x_in: Int = 0
    var x_out: Int = 0
    var x_cached: Int = 0
    var x_reason: Int = 0
    var xr_in: Int? = nil
    var xr_out: Int? = nil
    var xr_cached: Int? = nil
    var xr_reason: Int? = nil
    var p_in: Int = 0
    var p_out: Int = 0
    var p_cr: Int = 0
    var p_cw: Int = 0
    var p_reason: Int = 0
    var d_in: Int?
    var d_out: Int?
    var d_cr: Int?
    var d_cw: Int?
    var d_reason: Int?
    var tokens: Int = 0
    var id: String { date }
    var codexCost: Double { codex + (codex_reserve ?? 0) }
    var codexTokens: Int { x_in + x_out + (xr_in ?? 0) + (xr_out ?? 0) }
    var claudeTokens: Int { c_in + c_out + c_cr + c_cw }
}

struct ModelCost: Codable, Identifiable {
    var name: String
    var cost_cny: Double? = nil
    var cost: Double
    var tool: String
    var `in`: Int?
    var out: Int?
    var cr: Int?
    var cw: Int?
    var reason: Int?
    var tokens: Int?
    var cost_per_k: Double = 0
    var out_ratio: Double = 0
    var id: String { tool + ":" + name }

    init(name: String, cost: Double, tool: String, input: Int? = nil, out: Int? = nil,
         cr: Int? = nil, cw: Int? = nil, reason: Int? = nil, tokens: Int? = nil,
         cost_per_k: Double = 0, out_ratio: Double = 0, cost_cny: Double? = nil) {
        self.name = name
        self.cost = cost
        self.cost_cny = cost_cny
        self.tool = tool
        self.in = input
        self.out = out
        self.cr = cr
        self.cw = cw
        self.reason = reason
        self.tokens = tokens
        self.cost_per_k = cost_per_k
        self.out_ratio = out_ratio
    }
}

struct DashboardPayload: Codable {
    var daily: [DailyCost]
    var models: [ModelCost]
    var wrapped: WrappedData?
}

final class DashboardRepository: ObservableObject {
    static let shared = DashboardRepository()

    @Published private(set) var payloads: [String: DashboardPayload] = [:]
    private var loadedAt: [String: Date] = [:]
    private var inFlight: Set<String> = []
    private var forcedReloadPending: Set<String> = []
    @Published private(set) var failed: Set<String> = []
    private let freshness: TimeInterval = 30

    func payload(for period: WrappedPeriod) -> DashboardPayload? {
        payloads[period.rawValue]
    }

    func load(_ period: WrappedPeriod, force: Bool = false) {
        let key = period.rawValue
        if !force, let loaded = loadedAt[key], Date().timeIntervalSince(loaded) < freshness {
            return
        }
        guard inFlight.insert(key).inserted else {
            if force { forcedReloadPending.insert(key) }
            return
        }

        failed.remove(key)
        DispatchQueue.global(qos: .utility).async {
            let result = DataLoader.runScriptRaw(
                args: ["--dashboard", "--period", key],
                timeout: 30
            )
            let payload = result.exitCode == 0 && !result.timedOut
                ? try? JSONDecoder().decode(DashboardPayload.self, from: Data(result.stdout.utf8))
                : nil
            DispatchQueue.main.async {
                self.inFlight.remove(key)
                let shouldReload = self.forcedReloadPending.remove(key) != nil
                if let payload {
                    self.loadedAt[key] = Date()
                    self.payloads[key] = payload
                } else {
                    self.failed.insert(key)
                    fputs("Tokei dashboard failed: exit=\(result.exitCode) timeout=\(result.timedOut)\n", stderr)
                }
                if shouldReload { self.load(period, force: true) }
            }
        }
    }
}

struct DashboardView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case summary, models, insights, quota, wrapped

        var id: Self { self }
        var title: String {
            switch self {
            case .summary: L("汇总")
            case .models: L("按模型")
            case .insights: L("分析")
            case .quota: L("额度历史")
            case .wrapped: L("回顾")
            }
        }
    }

    private enum ModelSort: String, CaseIterable, Identifiable {
        case cost, tokens, speed, latency
        var id: Self { self }
        var label: String {
            switch self {
            case .cost: L("按花费")
            case .tokens: L("按 Token")
            case .speed: L("按速度")
            case .latency: L("按 TTFT")
            }
        }
    }

    @ObservedObject var store: Store
    @ObservedObject private var repository = DashboardRepository.shared
    @Environment(\.colorScheme) private var scheme
    @Binding var pane: Pane
    @State private var range: RangeKey = .month
    @State private var quotaTool: QuotaHistoryTool = .claude
    @State private var filter: String?
    @State private var sorting: ModelSort = .cost
    @State private var expandedModels: Set<String> = []
    var insightFixture: InsightData?
    var fixture: DashboardPayload?

    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }
    private var scope: DeviceScope { store.effectiveDeviceScope }
    private var payload: DashboardPayload? { fixture ?? repository.payload(for: .all) }
    private var scopedUsage: Usage? { store.usage }

    private var daily: [DailyCost] {
        let local = scope.includesLocal ? payload?.daily ?? [] : []
        let peers = store.scopedPeers.flatMap { $0.dashboard?.daily ?? [] }
        return Dictionary((local + peers).map { ($0.date, $0) }, uniquingKeysWith: Self.mergeDaily)
            .values.sorted { $0.date < $1.date }
    }

    @AppStorage(SubscriptionQuotaPresentation.decimalKey) private var quotaDecimal = false
    var body: some View {
        VStack(spacing: 12) {
            if pane == .summary || pane == .models {
                toolbar
            }
            ScrollView {
                paneContent
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 2)
            }
            .id(pane)
        }
        .foregroundStyle(palette.primary)
        .font(.system(size: Theme.fontSize(13)))
        .monospacedDigit()
        .onAppear { loadDashboard() }
        .onChange(of: pane) { _ in loadDashboard() }
        .onChange(of: scope) { _ in loadDashboard() }
        .onChange(of: store.lastUpdated) { _ in loadDashboard() }
    }

    private var toolbar: some View {
        SegmentedTabs(selection: $range, items: RangeKey.displayCases, style: .wide, title: \.label)
            .accessibilityLabel(L("时间范围"))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var paneContent: some View {
        switch pane {
        case .summary:
            summaryPane
        case .models:
            modelSection
        case .insights:
            InsightsView(store: store, fixture: insightFixture)
        case .quota:
            QuotaHistoryView(history: store.quotaHistory, onLoad: store.loadQuotaDetail, tool: $quotaTool,
                             claudeQuotaSource: store.claudeQuotaSource, t3ClaudeInstance: store.t3ClaudeInstance,
                             sharedClaudeHistoryInstanceID: store.sharedClaudeHistoryInstanceID,
                             antigravityAccountKey: store.usage?.antigravity.account_key,
                             ledgerDeviceKey: store.scopedLedgerDeviceKey)
        case .wrapped:
            wrappedSection
        }
    }

    private func loadDashboard() {
        if scope.includesLocal && fixture == nil && (pane == .summary || pane == .wrapped) {
            repository.load(.all)
        }
    }

    @ViewBuilder
    private var wrappedSection: some View {
        let peers = store.scopedPeers
        let devices = peers.count + (scope.includesLocal ? 1 : 0)
        if scope.includesLocal, payload == nil, !repository.failed.contains(WrappedPeriod.all.rawValue) {
            ProgressView().frame(maxWidth: .infinity).padding()
        } else if let sample = fixture?.wrapped {
            WrappedView(review: WrappedReview(sources: [.init(wrapped: sample)], devices: devices),
                        sessionCount: 2846, preview: true)
        } else {
            let local = scope.includesLocal
                ? [Self.reviewSource(payload?.wrapped, daily: payload?.daily ?? [])] : []
            let sources = local + peers.map { peer in
                Self.reviewSource(peer.dashboard?.wrapped[WrappedPeriod.all.rawValue],
                                  daily: peer.dashboard?.daily ?? [])
            }
            if sources.contains(where: { $0.wrapped != nil || !$0.legacyDays.isEmpty }) {
                let usages = (scope.includesLocal ? [store.localUsage].compactMap { $0 } : [])
                    + peers.map(\.usage)
                let sessions = usages.reduce(0) { count, usage in
                    let lines = UsageSummaryBuilder.toolLines(usage: usage, range: .all, visibility: .allVisible)
                    return count + UsageSummaryBuilder.totals(for: lines).sessions
                }
                WrappedView(review: WrappedReview(sources: sources, devices: devices),
                            sessionCount: sessions > 0 ? sessions : nil)
                    .id(scope.preference)
            } else {
                Text(L("暂无回顾数据")).foregroundStyle(palette.secondary).padding()
            }
        }
    }

    private static func reviewSource(_ wrapped: WrappedData?, daily: [DailyCost]) -> WrappedReview.Source {
        guard wrapped?.review == nil else { return .init(wrapped: wrapped) }
        return .init(wrapped: wrapped,
                     legacyDays: Dictionary(daily.map { ($0.date, $0.tokens) }, uniquingKeysWith: max),
                     legacyCost: daily.reduce(0) { $0 + $1.total },
                     legacyCNY: daily.reduce(0) { $0 + ($1.cost_cny ?? 0) })
    }

    // MARK: Summary

    private var summaryPane: some View {
        let lines = scopedUsage.map {
            UsageSummaryBuilder.toolLines(usage: $0, range: range, visibility: .allVisible)
                .sorted { ($0.tokens ?? 0) > ($1.tokens ?? 0) }
        } ?? []
        let total = UsageSummaryBuilder.totals(for: lines)
        let overallPerf = UsageSummaryBuilder.combinedPerformance(lines.compactMap { performance(for: $0.id) })
        let hit = UsageSummaryBuilder.cacheHit(lines)
        let streak = Set(daily.filter { $0.tokens > 0 }.map(\.date))
        let activity = activityCaption(streak)
        return VStack(alignment: .leading, spacing: 12) {
            if let usage = scopedUsage {
                if scope.showsAccountQuotas { quotaStrip(usage) }
                EqualHeightGrid(columns: 4, hSpacing: 8) {
                    statTile(L("估算总花费"), nativeMoney(total.cost, total.cost_cny))
                    statTile(L("Token 总量"), Fmt.human(total.tokens),
                             caption: L("%@ 会话", total.sessions))
                    statTile(L("输出速度 · TTFT"), speed(overallPerf?.tps),
                             caption: overallPerf?.ttft.map { "TTFT \(latency($0))" })
                    statTile(L("缓存命中率"), percent(hit), caption: activity)
                }
            }
            trendCard
            if !lines.isEmpty { toolTable(lines) }
        }
    }

    private func activityCaption(_ days: Set<String>) -> String? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        var cursor = days.contains(Self.dayKey.string(from: today)) ? today : yesterday
        var streak = 0
        while days.contains(Self.dayKey.string(from: cursor)),
              let previous = calendar.date(byAdding: .day, value: -1, to: cursor) {
            streak += 1
            cursor = previous
        }
        if streak == 0 && days.isEmpty { return nil }
        let month = String(Self.dayKey.string(from: today).prefix(7))
        return L("连续 %@ 天 · 本月 %@ 天", streak, days.filter { $0.hasPrefix(month) }.count)
    }

    private func statTile(_ title: String, _ value: String, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: Theme.fontSize(11.5))).foregroundStyle(palette.tertiary)
            Text(value)
                .font(.system(size: Theme.fontSize(21), weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .help(value)
            if let caption {
                Text(caption).font(.system(size: Theme.fontSize(10.5))).foregroundStyle(palette.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(InsetSurface())
    }

    @ViewBuilder
    private func quotaStrip(_ usage: Usage) -> some View {
        let claude: [MenuBarQuotaSource] = [.claude5h, .claudeWeek, .claudeFable]
        let codex: [MenuBarQuotaSource] = [.codex5h, .codexWeek]
        let antigravity: [MenuBarQuotaSource] = [.antigravityGemini5h, .antigravityClaudeGPT5h,
                                               .antigravityClaudeGPTWeek, .antigravityGeminiWeek, .antigravityArgonWeek]
        let showFirst = (claude + codex).contains { $0.reading(in: usage).value != nil }
            || usage.codex.reserveQuota?.usedPercent != nil || store.claudeQuotaSource == .t3Code
        let showAntigravity = antigravity.contains { $0.reading(in: usage).value != nil }
        if showFirst || showAntigravity {
            VStack(alignment: .leading, spacing: 8) {
                if showFirst {
                    HStack(alignment: .top, spacing: 10) {
                        quotaGroup(.claude, sources: claude, usage: usage)
                        quotaGroup(.codex, sources: codex, usage: usage, reserve: usage.codex.reserveQuota)
                    }
                }
                if showFirst && showAntigravity {
                    Rectangle().fill(palette.rule).frame(height: 0.5)
                }
                if showAntigravity {
                    quotaGroup(.antigravity, sources: antigravity, usage: usage)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .modifier(InsetSurface())
        }
    }

    @ViewBuilder
    private func quotaGroup(
        _ tool: QuotaHistoryTool, sources: [MenuBarQuotaSource], usage: Usage, reserve: CodexReserveQuota? = nil
    ) -> some View {
        let active = sources.filter { $0.reading(in: usage).value != nil }
        let waiting = tool == .claude && store.claudeQuotaSource == .t3Code && active.isEmpty
        if !active.isEmpty || reserve?.usedPercent != nil || waiting {
            HStack(spacing: 10) {
                Button {
                    quotaTool = tool
                    pane = .quota
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(sources.first?.themeColor ?? palette.accent).frame(width: 6, height: 6)
                        Text(tool.rawValue)
                    }
                    .font(.system(size: Theme.fontSize(11), weight: .semibold))
                    .fixedSize()
                }
                .buttonStyle(.plain)
                if waiting {
                    Text(store.t3ClaudeStatus)
                        .font(.system(size: Theme.fontSize(10)))
                        .foregroundStyle(palette.secondary)
                }
                ForEach(active) { source in
                    let reading = source.reading(in: usage)
                    if let used = reading.value {
                        quotaCell(source.shortLabel, key: source.antigravityWindowID ?? source.id, used: used, stale: reading.stale == true,
                                  reset: source.reset(in: usage), tint: source.themeColor)
                            .help(source.label)
                    }
                }
                if let reserve, let used = reserve.usedPercent {
                    quotaCell("Reserve", key: "reserve", used: used, stale: reserve.stale == true,
                              reset: reserve.resetsAt, tint: Theme.codex)
                        .help("Luna Reserve")
                }
            }
        }
    }

    private func quotaCell(_ label: String, key: String, used: Double, stale: Bool, reset: Int?, tint: Color) -> some View {
        let didReset = SubscriptionQuotaPresentation.hasResetSinceReading(stale: stale, reset: reset)
        let remaining = max(0, min(100, 100 - used))
        let fill: Color = stale ? palette.tertiary : remaining <= 15 ? .red : tint
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Text(label).foregroundStyle(palette.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Text(didReset ? "—" : SubscriptionQuotaPresentation.number(remaining, key: key, reset: reset, decimal: quotaDecimal) + "%").fontWeight(.semibold).fixedSize()
            }
            .font(.system(size: Theme.fontSize(10)))
            meter(didReset ? 0 : remaining / 100, tint: fill)
            Text(didReset ? L("已重置") : reset.map(Fmt.reset) ?? "—")
                .font(.system(size: Theme.fontSize(9.5)))
                .lineLimit(1)
                .foregroundStyle(palette.tertiary)
        }
    }

    private func meter(_ fraction: Double, tint: Color) -> some View {
        GeometryReader { proxy in
            Capsule().fill(palette.sunken)
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: proxy.size.width * min(1, max(0, fraction)))
                }
        }
        .frame(height: 4)
    }

    private var trendCard: some View {
        let recent = recentDays(14)
        let byDate = Dictionary(uniqueKeysWithValues: daily.map { ($0.date, $0) })
        let largest = max(1, recent.compactMap { byDate[$0]?.total }.max() ?? 0)
        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                sectionTitle(L("近 14 日花费趋势"))
                Spacer()
                if payload != nil {
                    toolLabel("Codex", tint: toolTint("codex"))
                    toolLabel("Claude", tint: toolTint("claude"))
                    toolLabel("Gemini", tint: toolTint("gemini"))
                    toolLabel(L("其他"), tint: Theme.pi)
                }
            }
            if payload == nil {
                dashboardPlaceholder
            } else {
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(recent.enumerated()), id: \.offset) { index, key in
                        let day = byDate[key]
                        let codex = day?.codexCost ?? 0
                        let claude = day?.claude ?? 0
                        let gemini = day?.gemini ?? 0
                        let other = max(0, (day?.total ?? 0) - codex - claude - gemini)
                        VStack(spacing: 6) {
                            VStack(spacing: 0.5) {
                                Rectangle().fill(Theme.pi).frame(height: 118 * other / largest)
                                Rectangle().fill(toolTint("gemini")).frame(height: 118 * gemini / largest)
                                Rectangle().fill(toolTint("claude")).frame(height: 118 * claude / largest)
                                Rectangle().fill(toolTint("codex")).frame(height: 118 * codex / largest)
                            }
                            .frame(maxWidth: 26)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .frame(height: 122, alignment: .bottom)
                            Text(String(key.suffix(5)))
                                .font(.system(size: Theme.fontSize(10)))
                                .foregroundStyle(palette.tertiary)
                                .opacity(index.isMultiple(of: 2) || index == recent.count - 1 ? 1 : 0)
                                .fixedSize()
                        }
                        .frame(maxWidth: .infinity)
                        .help(key + " · " + (day.map { nativeMoney($0.total, $0.cost_cny) } ?? "—"))
                    }
                }
                .background {
                    VStack {
                        ForEach(0..<4) { _ in
                            Rectangle().fill(palette.rule).frame(height: 0.5)
                            Spacer()
                        }
                    }
                    .padding(.bottom, 13)
                }
                .accessibilityLabel(L("近 14 日花费趋势"))
            }
        }
        .padding(15)
        .modifier(InsetSurface())
    }

    private func toolTable(_ lines: [UsageSummaryBuilder.Line]) -> some View {
        let maxTokens = Double(max(lines.compactMap(\.tokens).max() ?? 0, 1))
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                sectionTitle(L("各工具明细"))
                Spacer()
                Text(L("%@ 工具", lines.count))
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(palette.tertiary)
            }
            .padding(.bottom, 8)
            tableHeader(L("工具"), extra: L("会话"))
            ForEach(lines) { line in
                let perf = performance(for: line.id)
                Rectangle().fill(palette.rule).frame(height: 0.5)
                HStack(spacing: 5) {
                    toolLabel(toolName(line.id), tint: toolTint(line.id), emphasis: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    numberCell(line.sessions.map(Fmt.grouped) ?? "—", width: 43)
                    tokenCell(line.tokens, max: maxTokens, tint: toolTint(line.id))
                    numberCell(latency(perf?.ttft), width: 46)
                    numberCell(speed(perf?.tps), width: 66)
                    numberCell(percent(line.hit), width: 46)
                    numberCell(nativeMoney(line.cost ?? 0, line.cost_cny), width: 99, bold: true)
                }
                .frame(minHeight: 34)
            }
        }
        .padding(15)
        .modifier(InsetSurface())
    }

    // MARK: Models

    private var modelSection: some View {
        let models = scopedUsage.map { Self.usageModels(from: $0, range: range) } ?? []
        let tools = Array(Set(models.map(\.tool))).sorted()
        let selected = tools.contains(filter ?? "") ? filter : nil
        let filtered = models.filter { selected == nil || $0.tool == selected }
        let rows = filtered.map { model in
            (model: model, perf: performance(for: model.tool)?.model(named: model.name))
        }
        let sorted = rows.sorted { lhs, rhs in
            // Costs are denominated in native currencies. Compare within each currency.
            if sorting == .cost {
                let leftCNY = (lhs.model.cost_cny ?? 0) > 0 && lhs.model.cost == 0
                let rightCNY = (rhs.model.cost_cny ?? 0) > 0 && rhs.model.cost == 0
                if leftCNY != rightCNY { return !leftCNY }
            }
            let l = sortValue(lhs.model, lhs.perf)
            let r = sortValue(rhs.model, rhs.perf)
            if l == r { return lhs.model.id < rhs.model.id }
            return l > r
        }
        let maxTokens = Double(max(filtered.compactMap(\.tokens).max() ?? 0, 1))
        return VStack(alignment: .leading, spacing: 9) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    filterChip(nil, title: L("全部"), selected: selected)
                    ForEach(tools, id: \.self) { tool in
                        filterChip(tool, title: toolName(tool), selected: selected)
                    }
                }
            }
            Picker(L("排序"), selection: $sorting) {
                ForEach(ModelSort.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
            .fixedSize()
            if let loadError = store.loadError, scopedUsage == nil {
                Text(loadError).foregroundStyle(palette.tertiary)
            } else if scopedUsage == nil {
                ProgressView().controlSize(.small)
            } else if sorted.isEmpty {
                Text(L("当前范围暂无用量")).foregroundStyle(palette.tertiary).padding(15)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(InsetSurface())
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    tableHeader(L("模型"), extra: L("工具"), modelTable: true)
                    ForEach(sorted, id: \.model.id) { row in
                        modelRow(row.model, performance: row.perf, maxTokens: maxTokens)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .modifier(InsetSurface())
            }
        }
    }

    private func sortValue(_ model: ModelCost, _ performance: PerfModelStat?) -> Double {
        switch sorting {
        case .cost: model.cost > 0 ? model.cost : (model.cost_cny ?? 0)
        case .tokens: Double(model.tokens ?? 0)
        case .speed: performance?.tps ?? -.infinity
        case .latency: performance?.ttft.map { -$0 } ?? -.infinity
        }
    }

    private func filterChip(_ tool: String?, title: String, selected: String?) -> some View {
        Button { filter = tool } label: {
            toolLabel(title, tint: tool.map(toolTint), emphasis: tool == selected)
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(tool == selected ? palette.selection : palette.sunken, in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(tool == selected ? palette.accent : palette.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tool == selected ? .isSelected : [])
    }

    private func modelRow(_ model: ModelCost, performance: PerfModelStat?, maxTokens: Double) -> some View {
        let selected = expandedModels.contains(model.id)
        let tint = toolTint(model.tool)
        let cacheHit: Double? = if let input = model.in, let cached = model.cr, input + cached > 0 {
            Double(cached) / Double(input + cached) * 100
        } else { nil }
        return VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(palette.rule).frame(height: 0.5)
            Button {
                if selected { expandedModels.remove(model.id) }
                else { expandedModels.insert(model.id) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: selected ? "chevron.down" : "chevron.right")
                        .font(.system(size: Theme.fontSize(8)))
                        .foregroundStyle(palette.tertiary)
                    Text(L10n.data(model.name))
                        .font(.system(size: Theme.fontSize(12), weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(L10n.data(model.name))
                    toolLabel(toolName(model.tool), tint: tint)
                        .frame(width: 95, alignment: .leading)
                    tokenCell(model.tokens, max: maxTokens, tint: tint)
                    numberCell(latency(performance?.ttft), width: 46)
                    numberCell(speed(performance?.tps), width: 66)
                    numberCell(percent(cacheHit), width: 46)
                    numberCell(nativeMoney(model.cost, model.cost_cny), width: 99, bold: true)
                }
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if selected {
                HStack(spacing: 14) {
                    if let value = model.in { Text(L("输入 %@", Fmt.human(value))) }
                    if let value = model.out { Text(L("输出 %@", Fmt.human(value))) }
                    if let value = model.cr { Text(L("缓存读 %@", Fmt.human(value))) }
                    if let value = model.cw { Text(L("缓存写 %@", Fmt.human(value))) }
                    if let value = model.reason { Text(L("推理 %@", Fmt.human(value))) }
                }
                .font(.system(size: Theme.fontSize(11)))
                .foregroundStyle(palette.tertiary)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
    }

    private func tableHeader(_ title: String, extra: String, modelTable: Bool = false) -> some View {
        HStack(spacing: 5) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(extra).frame(width: modelTable ? 95 : 43, alignment: modelTable ? .leading : .trailing)
            Text("Token").frame(width: 105, alignment: .trailing)
            Text("TTFT").frame(width: 46, alignment: .trailing)
            Text(L("输出速度")).frame(width: 66, alignment: .trailing)
            Text(L("缓存命中")).frame(width: 46, alignment: .trailing)
            Text(L("估算花费")).frame(width: 99, alignment: .trailing)
        }
        .font(.system(size: Theme.fontSize(10.5), weight: .medium))
        .foregroundStyle(palette.tertiary)
        .frame(minHeight: 29)
    }

    private func tokenCell(_ value: Int?, max: Double, tint: Color) -> some View {
        HStack(spacing: 5) {
            numberCell(value.map(Fmt.human) ?? "—", width: 41)
            meter(Double(value ?? 0) / max, tint: tint)
        }
        .frame(width: 105)
    }

    private func numberCell(_ value: String, width: CGFloat, bold: Bool = false) -> some View {
        Text(value)
            .font(.system(size: Theme.fontSize(11.5), weight: bold ? .semibold : .regular))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: width, alignment: .trailing)
            .help(value)
    }

    // MARK: Presentation

    @ViewBuilder
    private var dashboardPlaceholder: some View {
        if repository.failed.contains(WrappedPeriod.all.rawValue) {
            HStack {
                Text(L("加载失败")).foregroundStyle(palette.tertiary)
                Button(L("重试")) { repository.load(.all) }.buttonStyle(PopoverButtonStyle())
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func performance(for tool: String) -> PerfStat? {
        guard let usage = scopedUsage else { return nil }
        return UsageSummaryBuilder.performance(for: tool, usage: usage, range: range)
    }

    private func toolName(_ tool: String) -> String {
        switch tool {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "codex_reserve": "Luna Reserve"
        case "gemini": "Gemini"
        case "zcode": "ZCode"
        case "pi": "Pi"
        case "deepseek_harness": "DeepSeek"
        case "opencode": "OpenCode"
        default: tool
        }
    }

    private func toolTint(_ tool: String) -> Color {
        switch tool {
        case "claude": scheme == .light ? Color(red: 0.79, green: 0.34, blue: 0.21) : Theme.claude
        case "codex", "codex_reserve": scheme == .light ? Color(red: 0.22, green: 0.43, blue: 0.91) : Theme.codex
        case "gemini", "antigravity": Theme.gemini
        case "zcode": Theme.zcode
        case "pi": Theme.pi
        case "deepseek_harness": Theme.deepseekHarness
        case "opencode": Theme.opencode
        default: palette.secondary
        }
    }

    private func toolLabel(_ text: String, tint: Color?, emphasis: Bool = false) -> some View {
        HStack(spacing: 5) {
            if let tint { Circle().fill(tint).frame(width: 6, height: 6) }
            Text(text).lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(.system(size: Theme.fontSize(emphasis ? 12 : 11), weight: emphasis ? .semibold : .regular))
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: Theme.fontSize(13), weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private func speed(_ value: Double?) -> String { value.map { String(format: "%.0f tok/s", $0) } ?? "—" }
    private func latency(_ value: Double?) -> String { value.map { String(format: "%.1fs", $0) } ?? "—" }
    private func percent(_ value: Double?) -> String { value.map { String(format: "%.0f%%", $0) } ?? "—" }

    private static let dayKey: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func recentDays(_ count: Int) -> [String] {
        let today = Calendar.current.startOfDay(for: .now)
        return (0..<count).reversed().compactMap {
            Calendar.current.date(byAdding: .day, value: -$0, to: today).map(Self.dayKey.string)
        }
    }

    static func mergeDaily(_ lhs: DailyCost, _ rhs: DailyCost) -> DailyCost {
        DailyCost(date: lhs.date,
                  claude: lhs.claude + rhs.claude,
                  codex: lhs.codex + rhs.codex,
                  codex_reserve: (lhs.codex_reserve ?? 0) + (rhs.codex_reserve ?? 0),
                  gemini: lhs.gemini.flatMap { left in rhs.gemini.map { left + $0 } },
                  pi: lhs.pi + rhs.pi,
                  deepseek_harness: (lhs.deepseek_harness ?? 0) + (rhs.deepseek_harness ?? 0),
                  cny_by_tool: (lhs.cny_by_tool ?? [:]).merging(rhs.cny_by_tool ?? [:], uniquingKeysWith: +),
                  cost_cny: (lhs.cost_cny ?? 0) + (rhs.cost_cny ?? 0),
                  total: lhs.total + rhs.total,
                  c_in: lhs.c_in + rhs.c_in,
                  c_out: lhs.c_out + rhs.c_out,
                  c_cr: lhs.c_cr + rhs.c_cr,
                  c_cw: lhs.c_cw + rhs.c_cw,
                  x_in: lhs.x_in + rhs.x_in,
                  x_out: lhs.x_out + rhs.x_out,
                  x_cached: lhs.x_cached + rhs.x_cached,
                  x_reason: lhs.x_reason + rhs.x_reason,
                  xr_in: (lhs.xr_in ?? 0) + (rhs.xr_in ?? 0),
                  xr_out: (lhs.xr_out ?? 0) + (rhs.xr_out ?? 0),
                  xr_cached: (lhs.xr_cached ?? 0) + (rhs.xr_cached ?? 0),
                  xr_reason: (lhs.xr_reason ?? 0) + (rhs.xr_reason ?? 0),
                  p_in: lhs.p_in + rhs.p_in,
                  p_out: lhs.p_out + rhs.p_out,
                  p_cr: lhs.p_cr + rhs.p_cr,
                  p_cw: lhs.p_cw + rhs.p_cw,
                  p_reason: lhs.p_reason + rhs.p_reason,
                  d_in: (lhs.d_in ?? 0) + (rhs.d_in ?? 0),
                  d_out: (lhs.d_out ?? 0) + (rhs.d_out ?? 0),
                  d_cr: (lhs.d_cr ?? 0) + (rhs.d_cr ?? 0),
                  d_cw: (lhs.d_cw ?? 0) + (rhs.d_cw ?? 0),
                  d_reason: (lhs.d_reason ?? 0) + (rhs.d_reason ?? 0),
                  tokens: lhs.tokens + rhs.tokens)
    }

    static func usageModels(from usage: Usage, range key: RangeKey) -> [ModelCost] {
        var out: [ModelCost] = []

        let claude = usage.claude.ranges.get(key)
        for model in claude.models where model.total > 0 || model.cost > 0 {
            out.append(modelCost(name: model.name, cost: model.cost, tool: "claude",
                                 input: model.in, out: model.out, cr: model.cr, cw: model.cw,
                                 tokens: model.total))
        }

        let codex = usage.codex.ranges.get(key)
        let codexTokens = codex.in + codex.cached + codex.out
        if !codex.models.isEmpty {
            for model in codex.models {
                let tokens = model.in + model.cr + model.cw + model.out
                if tokens > 0 || model.cost > 0 {
                    out.append(modelCost(name: "\(model.name)", cost: model.cost, tool: "codex",
                                         input: model.in, out: model.out, cr: model.cr, cw: model.cw,
                                         reason: model.reason, tokens: tokens))
                }
            }
        } else if codexTokens > 0 || codex.cost > 0 {
            out.append(modelCost(name: L("未知"), cost: codex.cost, tool: "codex",
                                 input: codex.in + codex.cached, out: codex.out,
                                 reason: codex.reason, tokens: codexTokens))
        }

        if let reserve = usage.codex.reserveRanges?.get(key) {
            let reserveTokens = reserve.in + reserve.cached + reserve.out
            if !reserve.models.isEmpty {
                for model in reserve.models {
                    let tokens = model.in + model.cr + model.cw + model.out
                    if tokens > 0 || model.cost > 0 {
                        out.append(modelCost(name: "\(model.name)", cost: model.cost, tool: "codex_reserve",
                                             input: model.in, out: model.out, cr: model.cr, cw: model.cw,
                                             reason: model.reason, tokens: tokens))
                    }
                }
            } else if reserveTokens > 0 || reserve.cost > 0 {
                out.append(modelCost(name: L("未知"), cost: reserve.cost, tool: "codex_reserve",
                                     input: reserve.in + reserve.cached, out: reserve.out,
                                     reason: reserve.reason, tokens: reserveTokens))
            }
        }

        let gemini = usage.gemini.ranges.get(key)
        for model in gemini.models {
            let tokens = model.in + model.out + model.cached + model.thoughts
            if tokens > 0 || model.cost > 0 {
                out.append(modelCost(name: model.name, cost: model.cost, tool: "gemini",
                                     input: model.in, out: model.out, cr: model.cached,
                                     reason: model.thoughts, tokens: tokens))
            }
        }

        appendTokenModels(usage.zcode.ranges.get(key).models, tool: "zcode", to: &out)
        appendTokenModels(usage.pi.ranges.get(key).models, tool: "pi", to: &out)
        appendTokenModels(usage.deepseekHarness.ranges.get(key).models, tool: "deepseek_harness", to: &out)
        appendTokenModels(usage.opencode.ranges.get(key).models, tool: "opencode", to: &out)

        return out.sorted {
            if ($0.tokens ?? 0) != ($1.tokens ?? 0) { return ($0.tokens ?? 0) > ($1.tokens ?? 0) }
            return $0.cost > $1.cost
        }
    }

    static func appendTokenModels(_ models: [TokenModelStat], tool: String,
                                  reasonIncludedInOutput: Bool = false,
                                  to out: inout [ModelCost]) {
        for model in models {
            let tokens = tokenModelTotal(model, reasonIncludedInOutput: reasonIncludedInOutput)
            if tokens > 0 || model.cost > 0 {
                out.append(modelCost(name: "\(model.name)", cost: model.cost, tool: tool,
                                     input: model.in, out: model.out, cr: model.cr, cw: model.cw,
                                     reason: model.reason, tokens: tokens, cost_cny: model.cost_cny))
            }
        }
    }

    static func modelCost(name: String, cost: Double, tool: String, input: Int? = nil, out: Int? = nil,
                          cr: Int? = nil, cw: Int? = nil, reason: Int? = nil, tokens: Int? = nil, cost_cny: Double? = nil) -> ModelCost {
        let inputTokens = input ?? 0
        let outputTokens = out ?? 0
        let cacheReadTokens = cr ?? 0
        let cacheWriteTokens = cw ?? 0
        let reasonTokens = reason ?? 0
        let total = tokens ?? (inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens + reasonTokens)
        let outK = Double(outputTokens) / 1000
        let costPerK = outK > 0 ? cost / outK : 0
        let outRatio = total > 0 ? Double(outputTokens) / Double(total) * 100 : 0
        return ModelCost(name: name, cost: cost, tool: tool, input: input, out: out,
                         cr: cr, cw: cw, reason: reason, tokens: total,
                         cost_per_k: costPerK, out_ratio: outRatio, cost_cny: cost_cny)
    }

    static func tokenModelTotal(
        _ m: TokenModelStat,
        reasonIncludedInOutput: Bool = false
    ) -> Int {
        m.in + m.out + m.cr + m.cw + (reasonIncludedInOutput ? 0 : m.reason)
    }

}

private extension MenuBarQuotaSource {
    var shortLabel: String {
        switch self {
        case .claude5h, .codex5h: "5h"
        case .claudeWeek, .codexWeek: L("周")
        case .claudeFable: "Fable"
        case .antigravityGeminiWeek: L("Gemini 周")
        case .antigravityGemini5h: "Gemini 5h"
        case .antigravityClaudeGPTWeek: L("Claude/GPT 周")
        case .antigravityClaudeGPT5h: "Claude/GPT 5h"
        case .antigravityArgonWeek: L("Argon 周")
        }
    }
}
