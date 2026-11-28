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
    var wrapped: WrappedData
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
        case summary, models, projects, heatmap, quota

        var id: Self { self }
        var title: String {
            switch self {
            case .summary: L("汇总")
            case .models: L("按模型")
            case .projects: L("按项目")
            case .heatmap: L("热力图")
            case .quota: L("额度历史")
            }
        }
        var icon: String {
            switch self {
            case .summary: "square.grid.2x2"
            case .models: "square.3.layers.3d"
            case .projects: "folder"
            case .heatmap: "square.grid.3x3"
            case .quota: "chart.xyaxis.line"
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
    @AppStorage(AppLanguage.defaultsKey) private var language = ""
    @AppStorage(PanelFontSize.defaultsKey) private var fontSize = PanelFontSize.small.rawValue
    @AppStorage("deviceName") private var deviceName = ""
    @State var pane: Pane = .summary
    @State private var range: RangeKey = .month
    @State private var projectCache: [TrailProject]?
    @State private var quotaTool: QuotaHistoryTool = .claude
    @State private var filter: String?
    @State private var sorting: ModelSort = .cost
    @State private var expandedModels: Set<String> = []
    @State private var heatRange = 2
    @State private var selectedCell = Self.dayKey.string(from: Date())
    @State private var diagnostics = false
    @State private var toast: (message: String, succeeded: Bool)?
    @State private var toastTask: Task<Void, Never>?
    var fixture: DashboardPayload?
    var projectFixture: [TrailProject]?

    private var palette: WindowPalette { WindowPalette(scheme: scheme) }
    private var allDevices: Bool { hasPeers && store.showAllDevices }
    private var hasPeers: Bool { store.syncEnabled && !store.peers.isEmpty }
    private var payload: DashboardPayload? { fixture ?? repository.payload(for: .all) }
    private var scopedUsage: Usage? { allDevices ? store.allDevicesUsage : store.localUsage }

    private var daily: [DailyCost] {
        let local = payload?.daily ?? []
        let peers = allDevices ? store.peers.flatMap { $0.dashboard?.daily ?? [] } : []
        return Dictionary((local + peers).map { ($0.date, $0) }, uniquingKeysWith: Self.mergeDaily)
            .values.sorted { $0.date < $1.date }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(palette.rule).frame(width: 0.5)
            VStack(spacing: 0) {
                toolbar
                Rectangle().fill(palette.rule).frame(height: 0.5)
                ScrollView {
                    paneContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                        .id(pane)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let toast {
                    Label(toast.message, systemImage: toast.succeeded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(toast.succeeded ? palette.ok : palette.primary)
                        .font(.system(size: Theme.fontSize(12), weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .modifier(InsetSurface(radius: 9))
                        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                        .padding(16)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
        }
        .background(palette.background)
        .foregroundStyle(palette.primary)
        .font(.system(size: Theme.fontSize(13)))
        .monospacedDigit()
        .id(language)
        .id(fontSize)
        .onAppear { loadDashboard() }
        .onChange(of: pane) { _ in loadDashboard() }
        .onChange(of: store.lastUpdated) { _ in loadDashboard() }
        .onDisappear { toastTask?.cancel() }
        .sheet(isPresented: $diagnostics) {
            DiagnosticsView(store: store) { showToast(L("已复制诊断")) }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L("统计"))
                .font(.system(size: Theme.fontSize(11), weight: .semibold))
                .foregroundStyle(palette.tertiary)
                .padding(.horizontal, 8)
                .accessibilityAddTraits(.isHeader)
            ForEach(Pane.allCases) { item in
                Button { pane = item } label: {
                    HStack(spacing: 8) {
                        Image(systemName: item.icon).frame(width: 16)
                        Text(item.title)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: Theme.fontSize(12.5), weight: pane == item ? .semibold : .medium))
                    .padding(.horizontal, 9)
                    .frame(minHeight: 30)
                    .foregroundStyle(pane == item ? palette.accent : palette.secondary)
                    .background(pane == item ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(pane == item ? .isSelected : [])
            }
            Spacer(minLength: 12)
            if hasPeers {
                Rectangle().fill(palette.rule).frame(height: 0.5)
                Text(L("已合并设备"))
                    .font(.system(size: Theme.fontSize(11), weight: .semibold))
                    .foregroundStyle(palette.tertiary)
                    .padding(.top, 6)
                deviceRow(deviceName.isEmpty ? L("本机") : deviceName)
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(store.peers) { peer in
                            deviceRow(peer.deviceId, time: peer.lastSync)
                        }
                    }
                }
                .frame(maxHeight: min(CGFloat(store.peers.count) * 20, 100))
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 49)
        .padding(.bottom, 14)
        .frame(width: 196)
        .background(palette.sidebar)
    }

    private func deviceRow(_ name: String, time: Date? = nil) -> some View {
        HStack(spacing: 5) {
            Circle().fill(palette.ok).frame(width: 6, height: 6)
            Text(name).lineLimit(1)
            Spacer(minLength: 3)
            if let time {
                RelativeSyncTime(date: time).font(.system(size: Theme.fontSize(10.5)))
                    .foregroundStyle(palette.tertiary)
                    .lineLimit(1)
            }
        }
        .font(.system(size: Theme.fontSize(11.5)))
        .foregroundStyle(palette.secondary)
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolbarRow(compact: false)
            toolbarRow(compact: true)
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 48)
    }

    private func toolbarRow(compact: Bool) -> some View {
        HStack(spacing: 8) {
            Text(pane.title).font(.system(size: Theme.fontSize(14), weight: .semibold))
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if hasPeers {
                let scope = Binding(get: { store.showAllDevices }, set: { value in
                    store.showAllDevices = value
                    store.applyDisplayMode()
                })
                Picker(L("数据范围"), selection: scope) {
                    Text(L("全部设备")).tag(true)
                    Text(L("仅本机")).tag(false)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .controlSize(.small)
            }
            if pane == .summary || pane == .models {
                if compact { rangePicker.pickerStyle(.menu) }
                else { rangePicker.pickerStyle(.segmented) }
            }
            Rectangle().fill(palette.rule).frame(width: 1, height: 16)
            toolbarButton(L("分享图"), icon: "square.and.arrow.up", compact: compact, action: share)
                .disabled(scopedUsage == nil)
            toolbarButton(L("诊断"), icon: "waveform.path", compact: compact) { diagnostics = true }
        }
    }

    private var rangePicker: some View {
        Picker(L("时间范围"), selection: $range) {
            ForEach(RangeKey.displayCases) { Text($0.label).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .controlSize(.small)
    }

    private func toolbarButton(_ title: String, icon: String, compact: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(WindowToolbarLabelStyle(compact: compact))
                .fixedSize()
        }
        .buttonStyle(WindowButtonStyle())
        .help(title)
    }

    @ViewBuilder
    private var paneContent: some View {
        switch pane {
        case .summary:
            summaryPane
        case .models:
            modelSection
        case .projects:
            ProjectTrailView(cached: $projectCache, peers: allDevices ? store.peers : [], fixture: projectFixture)
        case .heatmap:
            heatmapSection
        case .quota:
            QuotaHistoryView(history: store.quotaHistory, onLoad: store.loadQuotaDetail, tool: $quotaTool,
                             localOnly: !allDevices)
        }
    }

    private func loadDashboard() {
        if fixture == nil && (pane == .summary || pane == .heatmap) { repository.load(.all) }
    }

    private func share() {
        guard let usage = scopedUsage else { return }
        if UsageShareImage.copyToPasteboard(usage: usage, range: range, visibility: .allVisible, updated: store.lastUpdated) {
            showToast(L("已复制用量分享图"))
        } else {
            showToast(L("无法复制用量分享图"), succeeded: false)
        }
    }

    private func showToast(_ message: String, succeeded: Bool = true) {
        toastTask?.cancel()
        toast = (message, succeeded)
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }

    // MARK: Summary

    private var summaryPane: some View {
        let lines = scopedUsage.map {
            UsageSummaryBuilder.toolLines(usage: $0, range: range, visibility: .allVisible)
                .sorted { ($0.tokens ?? 0) > ($1.tokens ?? 0) }
        } ?? []
        let total = UsageSummaryBuilder.totals(for: lines)
        // Not named `performance`: Xcode 26.6's Swift rejects a local that shadows the method it calls.
        let overallPerf = lines.compactMap { performance(for: $0.id)?.overall }
            .reduce(nil as PerfModelStat?) { total, value in total.map { $0.merged(with: value) } ?? value }
        let cacheSamples = lines.compactMap { line in
            line.hit.map { (value: $0, input: (line.input ?? 0) + (line.cacheRead ?? 0) + (line.cacheWrite ?? 0)) }
        }
        let denominator = cacheSamples.reduce(0) { $0 + $1.input }
        let hit = denominator > 0
            ? cacheSamples.reduce(0.0) { $0 + $1.value * Double($1.input) } / Double(denominator) : nil
        let streak = Set(daily.filter { $0.tokens > 0 }.map(\.date))
        let activity = activityCaption(streak)
        return VStack(alignment: .leading, spacing: 12) {
            if let usage = scopedUsage {
                quotaStrip(usage)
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
            || usage.codex.reserveQuota?.usedPercent != nil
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
        if !active.isEmpty || reserve?.usedPercent != nil {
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
                ForEach(active) { source in
                    let reading = source.reading(in: usage)
                    if let used = reading.value {
                        quotaCell(source.shortLabel, used: used, stale: reading.stale == true,
                                  reset: source.reset(in: usage), tint: source.themeColor)
                            .help(source.label)
                    }
                }
                if let reserve, let used = reserve.usedPercent {
                    quotaCell("Reserve", used: used, stale: reserve.stale == true,
                              reset: reserve.resetsAt, tint: Theme.codex)
                        .help("Luna Reserve")
                }
            }
        }
    }

    private func quotaCell(_ label: String, used: Double, stale: Bool, reset: Int?, tint: Color) -> some View {
        let didReset = SubscriptionQuotaPresentation.hasResetSinceReading(stale: stale, reset: reset)
        let remaining = max(0, min(100, 100 - used))
        let fill: Color = stale ? palette.tertiary : remaining <= 15 ? .red : tint
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Text(label).foregroundStyle(palette.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Text(didReset ? "—" : percent(remaining)).fontWeight(.semibold).fixedSize()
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

    // MARK: Heatmap

    private var heatmapSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    sectionTitle(L("活跃热力图"))
                    Spacer()
                    Picker(L("时间范围"), selection: $heatRange) {
                        Text(L("周")).tag(0)
                        Text(L("月")).tag(1)
                        Text(L("年")).tag(2)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }
                if payload == nil {
                    dashboardPlaceholder
                } else if heatRange == 0 {
                    heatmapWeek
                } else {
                    heatmapGrid
                    HStack(spacing: 3) {
                        Spacer()
                        Text(L("少"))
                        ForEach(0..<5) { level in
                            RoundedRectangle(cornerRadius: 2).fill(palette.heat(level)).frame(width: 12, height: 12)
                        }
                        Text(L("多"))
                    }
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(palette.tertiary)
                }
            }
            .padding(15)
            .modifier(InsetSurface())
            if let day = daily.first(where: { $0.date == selectedCell }) {
                heatDetail(day)
            }
        }
    }

    private var heatmapWeek: some View {
        let latest = recentDays(7)
        let entries = Dictionary(uniqueKeysWithValues: daily.map { ($0.date, $0) })
        let maximum = max(1, latest.compactMap { entries[$0]?.tokens }.max() ?? 0)
        return VStack(spacing: 6) {
            ForEach(latest, id: \.self) { date in
                let day = entries[date]
                Button { selectedCell = selectedCell == date ? "" : date } label: {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(heatColor(tokens: day?.tokens ?? 0, maximum: maximum))
                            .frame(width: 16, height: 16)
                        Text(date).font(.system(size: Theme.fontSize(11), design: .monospaced))
                        Spacer()
                        Text(day.map { Fmt.human($0.tokens) } ?? "—").foregroundStyle(palette.tertiary)
                        Text(day.map { nativeMoney($0.total, $0.cost_cny) } ?? "—")
                            .fontWeight(.semibold)
                            .frame(minWidth: 70, alignment: .trailing)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(selectedCell == date ? palette.selection : palette.sunken,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedCell == date ? .isSelected : [])
            }
        }
    }

    private var heatmapGrid: some View {
        let calendar = Calendar.current
        let datesInRange = recentDays(heatRange == 1 ? 35 : 371)
        let dates = daily.first.map { first in datesInRange.filter { $0 >= first.date } } ?? datesInRange
        let firstDate = dates.first.flatMap(Self.dayKey.date) ?? Date()
        let cellSize: CGFloat = heatRange == 1 ? 24 : 12
        let spacing: CGFloat = heatRange == 1 ? 4 : 3
        let leading = (calendar.component(.weekday, from: firstDate) + 5) % 7
        let columns = (dates.count + leading + 6) / 7
        let byDate = Dictionary(uniqueKeysWithValues: daily.map { ($0.date, $0.tokens) })
        let maxTokens = max(1, dates.compactMap { byDate[$0] }.max() ?? 0)
        return HStack(alignment: .top, spacing: 4) {
            VStack(spacing: spacing) {
                ForEach(Fmt.weekdayLabels.indices, id: \.self) { index in
                    Text(Fmt.weekdayLabels[index])
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(palette.tertiary)
                        .frame(height: cellSize)
                }
            }
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: spacing) {
                        ForEach(0..<columns, id: \.self) { column in
                            VStack(spacing: spacing) {
                                ForEach(0..<7) { row in
                                    let index = column * 7 + row - leading
                                    if dates.indices.contains(index) {
                                        let day = dates[index]
                                        heatCell(day, tokens: byDate[day] ?? 0, maxTokens: maxTokens, size: cellSize)
                                    } else {
                                        Color.clear.frame(width: cellSize, height: cellSize)
                                    }
                                }
                            }
                            .id(column)
                        }
                    }
                }
                .task(id: heatRange) { scroll.scrollTo(columns - 1, anchor: .trailing) }
            }
        }
    }

    private func heatColor(tokens: Int, maximum: Int) -> Color {
        let ratio = Double(tokens) / Double(maximum)
        let level = tokens == 0 ? 0 : ratio < 0.22 ? 1 : ratio < 0.48 ? 2 : ratio < 0.74 ? 3 : 4
        return palette.heat(level)
    }

    private func heatCell(_ day: String, tokens: Int, maxTokens: Int, size: CGFloat) -> some View {
        let description = day + " · " + Fmt.human(tokens) + " tok"
        return Button {
            selectedCell = day == selectedCell ? "" : day
        } label: {
            RoundedRectangle(cornerRadius: 2.5)
                .fill(heatColor(tokens: tokens, maximum: maxTokens))
                .overlay {
                    RoundedRectangle(cornerRadius: 2.5)
                        .strokeBorder(day == selectedCell ? palette.primary : .clear, lineWidth: 1)
                }
                .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(description)
        .accessibilityAddTraits(day == selectedCell ? .isSelected : [])
        .help(description)
    }

    private func heatDetail(_ day: DailyCost) -> some View {
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle(day.date)
                Spacer()
                Text(nativeMoney(day.total, day.cost_cny)).fontWeight(.semibold)
                Text(Fmt.human(day.tokens) + " tok").foregroundStyle(palette.tertiary)
            }
            EqualHeightGrid(columns: day.gemini == nil ? 3 : 4, hSpacing: 8) {
                heatTile("Codex", tint: toolTint("codex"), cost: day.codexCost, tokens: day.codexTokens)
                heatTile("Claude Code", tint: toolTint("claude"), cost: day.claude, tokens: day.claudeTokens)
                if let gemini = day.gemini {
                    // The daily payload has Gemini cost but no separate Gemini token count.
                    heatTile("Gemini", tint: toolTint("gemini"), cost: gemini, tokens: nil)
                    heatTile(L("其他工具"), tint: Theme.pi,
                             cost: max(0, day.total - day.codexCost - day.claude - gemini),
                             tokens: nil, cny: day.cost_cny)
                } else {
                    heatTile(L("其他工具"), tint: Theme.pi,
                             cost: max(0, day.total - day.codexCost - day.claude),
                             tokens: max(0, day.tokens - day.codexTokens - day.claudeTokens), cny: day.cost_cny)
                }
            }
        }
        .padding(15)
        .modifier(InsetSurface())
    }

    private func heatTile(_ title: String, tint: Color, cost: Double, tokens: Int?, cny: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            toolLabel(title, tint: tint)
            Text(nativeMoney(cost, cny)).fontWeight(.semibold)
            if let tokens {
                Text(Fmt.human(tokens)).font(.system(size: Theme.fontSize(10))).foregroundStyle(palette.tertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.sunken, in: RoundedRectangle(cornerRadius: 7))
    }

    // MARK: Presentation

    @ViewBuilder
    private var dashboardPlaceholder: some View {
        if repository.failed.contains(WrappedPeriod.all.rawValue) {
            HStack {
                Text(L("加载失败")).foregroundStyle(palette.tertiary)
                Button(L("重试")) { repository.load(.all) }.buttonStyle(WindowButtonStyle())
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func performance(for tool: String) -> PerfStat? {
        guard let usage = scopedUsage else { return nil }
        switch tool {
        case "claude": return usage.claude.ranges.get(range).perf
        case "codex": return usage.codex.ranges.get(range).perf
        case "codex_reserve": return usage.codex.reserveRanges?.get(range).perf
        case "gemini": return usage.gemini.ranges.get(range).perf
        case "zcode": return usage.zcode.ranges.get(range).perf
        case "pi": return usage.pi.ranges.get(range).perf
        case "deepseek_harness": return usage.deepseekHarness.ranges.get(range).perf
        case "opencode": return usage.opencode.ranges.get(range).perf
        default: return nil
        }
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

private struct WindowToolbarLabelStyle: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            if !compact { configuration.title }
        }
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
