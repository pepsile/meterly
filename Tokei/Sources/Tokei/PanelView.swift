import SwiftUI
import AppKit
import TokeiUpdateSecurity

struct PanelView: View {
    @ObservedObject var store: Store
    @ObservedObject var layout: PanelLayoutContext = PanelLayoutContext()
    @ObservedObject private var cycleDetail = QuotaDetailRepository.shared
    var scrollable = true
    /// 一次性量尺寸的 probe 从哪个页签画起；平时的面板总是从「今日」开始。
    static var initialRange: RangeKey = .today
    @State private var sel: RangeKey = PanelView.initialRange
    @State private var claudeModelsOpen = false
    @State private var codexModelsOpen = false
    @State private var codexReserveModelsOpen = false
    @State private var codexResetCardsOpen = false
    @State private var geminiModelsOpen = false
    @State private var zcodeModelsOpen = false
    @State private var piModelsOpen = false
    @State private var deepSeekHarnessModelsOpen = false
    @State private var openCodeModelsOpen = false
    @State private var expandedModels: Set<String> = []
    /// 新建的面板从哪一页开始。打开前量尺寸时按面板当前停留的页面临时设置（issue #105），
    /// 离屏截图检查各页面也用它（Tokei --shot out.png --mode settings）；平时恒为卡片页。
    static var initialMode: PanelMode = .cards
    /// 离屏截图（--expand-models）时把按模型列表全部展开，方便检查明细行。
    static var expandModelsForShot = false
    @State private var mode: PanelMode = PanelView.initialMode
    @State private var trailProjects: [TrailProject]?
    enum PanelMode: String { case cards, quotaHistory, dashboard, projects, settings }
    private struct ToolCardItem: Identifiable {
        let id: String
        let name: String
        let visible: Bool
        let active: Bool
        let tint: Color
        let makeContent: () -> AnyView

        init(id: String, name: String, visible: Bool, active: Bool, tint: Color,
             content: @autoclosure @escaping () -> AnyView) {
            self.id = id
            self.name = name
            self.visible = visible
            self.active = active
            self.tint = tint
            makeContent = content
        }
    }
    @AppStorage("showClaude") private var showClaude = true
    @AppStorage("showCodex") private var showCodex = true
    @AppStorage("showGemini") private var showGemini = true
    @AppStorage("showZcode") private var showZcode = true
    @AppStorage("showPi") private var showPi = true
    @AppStorage("showDeepSeekHarness") private var showDeepSeekHarness = true
    @AppStorage("showOpenCode") private var showOpenCode = true
    @AppStorage("claudeCLIQuotaEnabled") private var claudeCLIQuotaEnabled = false
    @AppStorage(ActivityReporter.enabledKey) private var activityStatisticsEnabled = true
    /// 菜单栏额度来源（与显示卡片独立），每项是一个具体窗口。
    /// 只有历史上就默认开的 Claude 5h 与 Codex 周保持默认开，其余窗口默认关，避免抢占状态栏。
    @AppStorage(MenuBarQuotaSource.claude5h.defaultsKey) private var menuBarQuotaClaude5h = true
    @AppStorage(MenuBarQuotaSource.claudeWeek.defaultsKey) private var menuBarQuotaClaudeWeek = false
    @AppStorage(MenuBarQuotaSource.claudeFable.defaultsKey) private var menuBarQuotaClaudeFable = false
    @AppStorage(MenuBarQuotaSource.codex5h.defaultsKey) private var menuBarQuotaCodex5h = false
    @AppStorage(MenuBarQuotaSource.codexWeek.defaultsKey) private var menuBarQuotaCodexWeek = true
    @AppStorage(MenuBarQuotaSource.antigravityGeminiWeek.defaultsKey) private var menuBarQuotaAntigravityGeminiWeek = false
    @AppStorage(MenuBarQuotaSource.antigravityGemini5h.defaultsKey) private var menuBarQuotaAntigravityGemini5h = false
    @AppStorage(MenuBarQuotaSource.antigravityClaudeGPTWeek.defaultsKey) private var menuBarQuotaAntigravityClaudeGPTWeek = false
    @AppStorage(MenuBarQuotaSource.antigravityClaudeGPT5h.defaultsKey) private var menuBarQuotaAntigravityClaudeGPT5h = false
    @AppStorage(MenuBarQuotaSource.antigravityArgonWeek.defaultsKey) private var menuBarQuotaAntigravityArgonWeek = false
    @State private var copyFeedback = false
    @State private var copiedToolID: String?

    private var toolVisibility: UsageToolVisibility {
        UsageToolVisibility(
            claude: showClaude, codex: showCodex, gemini: showGemini,
            zcode: showZcode, pi: showPi, deepseekHarness: showDeepSeekHarness,
            opencode: showOpenCode
        )
    }

    private var visibleCount: Int {
        [showClaude, showCodex, showGemini, showZcode, showPi,
         showDeepSeekHarness, showOpenCode].filter { $0 }.count
    }
    private var hasMultipleDevices: Bool { store.syncEnabled && !store.peers.isEmpty }
    private var useWide: Bool { visibleCount > 2 }
    private var panelWidth: CGFloat { useWide ? 640 : Theme.panelWidth }
    private var settingsPanelWidth: CGFloat { 640 }
    private var settingsColumnWidth: CGFloat {
        (settingsPanelWidth - Theme.outerPad * 2 - 11) / 2
    }
    private var settingsMenuPickerWidth: CGFloat { settingsColumnWidth - 40 }

    private var maxPanelHeight: CGFloat {
        layout.contentSize.height
    }

    private var projectPanelHeight: CGFloat {
        let visibleRows = min(trailProjects?.count ?? 5, 7)
        return min(maxPanelHeight, min(720, max(360, 150 + CGFloat(visibleRows) * 84)))
    }

    private var debugSummary: String {
        guard !debugOutput.isEmpty else { return "" }
        let lines = debugOutput.components(separatedBy: .newlines)
        let exit = lines.first(where: { $0.hasPrefix("exit:") }) ?? ""
        let json = lines.first(where: { $0.hasPrefix("json:") }) ?? ""
        let errors = lines.first(where: { $0.hasPrefix("errors:") }) ?? ""
        return [exit, json, errors].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 每一页要多宽。首页随卡片数在窄版（322）与宽版之间变，其余页面有自己的下限。
    private func pageWidth(for mode: PanelMode) -> CGFloat {
        switch mode {
        case .settings, .quotaHistory: return settingsPanelWidth
        case .cards: return panelWidth
        case .dashboard, .projects: return max(panelWidth, 420)
        }
    }

    var body: some View {
        let w = pageWidth(for: mode)
        Group {
            if scrollable {
                if mode == .projects {
                    projectPanelContent
                        .frame(width: w, height: projectPanelHeight)
                        .environment(\.colorScheme, .dark)
                        .id(appLanguage)
                } else {
                    // 换语言时整棵内容树重建：各页面是独立视图，输入不变时不会自己重算文案。
                    // 至少撑满画布：面板按最长的页签定高，内容短的页签里页脚贴到底边。
                    ScrollView(.vertical, showsIndicators: false) {
                        panelContent
                            .frame(minHeight: maxPanelHeight, alignment: .top)
                            .id(appLanguage)
                    }
                        .frame(width: w)
                        .frame(maxHeight: maxPanelHeight)
                        .environment(\.colorScheme, .dark)
                }
            } else {
                panelContent
                    .id(appLanguage)
                    .frame(width: w, alignment: .top)
                    // 量自然高度时不要让页脚 Spacer 和卡片撑满探针的高度提案。
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.colorScheme, .dark)
            }
        }
        .frame(
            width: scrollable ? layout.contentSize.width : nil,
            height: scrollable ? layout.contentSize.height : nil,
            alignment: .top
        )
        .background {
            if scrollable {
                // Leave the top edge on the native popover material, shared with
                // its arrow, then blend into the existing tinted panel background.
                Theme.bg
                    .background(VisualEffect())
                    .mask(alignment: .top) {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: 24)
                            Color.black
                        }
                    }
            } else {
                Theme.bg.background(VisualEffect())
            }
        }
        // 换到宽度不同的页面时，由 App 按新页面重新摆放弹窗（issue #105）。
        .onChange(of: mode) { next in
            layout.pageDidChange(next.rawValue, width: pageWidth(for: next))
        }
    }

    private var projectPanelContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            ScrollView(.vertical, showsIndicators: true) {
                ProjectTrailView(cached: $trailProjects)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            footer
        }
        .padding(Theme.outerPad)
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            if mode == .quotaHistory {
                QuotaHistoryView(history: store.quotaHistory, onLoad: store.loadQuotaDetail)
            } else if mode == .dashboard {
                DashboardView(store: store)
            } else if mode == .projects {
                ProjectTrailView(cached: $trailProjects)
            } else if mode == .settings {
                settingsContent
            } else if let u = store.usage {
                let cards = toolCards(for: u)
                SegmentedTabs(sel: $sel)
                toolCardsLayout(cards.filter { $0.visible && $0.active }, usage: u)
                inactiveToolsLine(cards)
            } else {
                HStack(spacing: 8) {
                    Spacer()
                    if let error = store.loadError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.claude)
                        Text(error)
                            .font(.system(size: Theme.fontSize(12), weight: .medium))
                            .foregroundStyle(Theme.tSecondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                }
                .frame(height: 90)
            }
            // 内容比面板短时由上面撑满画布，空出来的高度都给这个 Spacer，页脚贴到底边；
            // 内容长时它高度为 0，页脚照旧跟在内容末尾。量尺寸时不撑，不影响自然高度。
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                footer
            }
        }
        .padding(Theme.outerPad)
    }

    // MARK: - 品牌头部
    // 节日皮肤:特定日期 logo 旁挂个小角标。
    static func festiveEmoji() -> String? {
        let c = Calendar.current.dateComponents([.month, .day], from: Date())
        switch (c.month ?? 0, c.day ?? 0) {
        case (12, 24), (12, 25): return "🎄"
        case (1, 1):             return "🎉"
        case (10, 31):           return "🎃"
        case (2, 14):            return "❤️"
        case (2, 16), (2, 17), (2, 18): return "🧧"   // 2026 春节
        default:                 return nil
        }
    }

    var header: some View {
        HStack(spacing: 9) {
            Button {
                if mode != .cards { withAnimation(.easeInOut(duration: 0.35)) { mode = .cards } }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "timer")
                        .font(.system(size: Theme.fontSize(16), weight: .bold))
                        .foregroundStyle(Theme.brand)
                        .overlay(alignment: .topTrailing) {
                            if let e = Self.festiveEmoji() {
                                Text(e).font(.system(size: Theme.fontSize(11))).offset(x: 7, y: -7)
                            }
                        }
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Tokei")
                            .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                            .tracking(0.5)
                            .lineLimit(1)
                        Text(L("知度 · AI 用量"))
                            .font(.system(size: Theme.fontSize(9)))
                            .foregroundStyle(Theme.tTertiary)
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip(L("主页"))
            updatePill
            if store.syncFailStreak >= 3 {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(.orange)
                    .help(L("多设备同步已连续失败 %@ 次：%@\n%@", store.syncFailStreak, store.syncStatus, store.syncDetail))
            }
            Spacer()
            if hasMultipleDevices {
                deviceScopePicker
            }
            Text(store.lastUpdated)
                .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
            Button {
                withAnimation(.easeInOut(duration: 0.35)) { mode = mode == .projects ? .cards : .projects }
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(mode == .projects ? Theme.claude : Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tip(L("项目足迹"))
            Button {
                mode = mode == .quotaHistory ? .cards : .quotaHistory
            } label: {
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(mode == .quotaHistory ? Theme.claude : Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tip(L("额度曲线"))
            Button {
                withAnimation(.easeInOut(duration: 0.35)) { mode = mode == .dashboard ? .cards : .dashboard }
            } label: {
                Image(systemName: "chart.bar")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(mode == .dashboard ? Theme.claude : Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tip(L("数据面板"))
            Button {
                withAnimation(.easeInOut(duration: 0.35)) { mode = mode == .settings ? .cards : .settings }
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(mode == .settings ? Theme.claude : Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tip(L("设置"))
        }
    }

    var deviceScopePicker: some View {
        Picker("", selection: $store.showAllDevices) {
            Text(L("本机")).tag(false)
            Text(L("全部")).tag(true)
        }
        .pickerStyle(.segmented)
        .frame(width: 92)
        .controlSize(.mini)
        .onChange(of: store.showAllDevices) { _ in store.applyDisplayMode() }
        .tip(L("数据范围"))
    }

    private func toolCards(for u: Usage) -> [ToolCardItem] {
        let cr = u.claude.ranges.get(sel), xr = u.codex.ranges.get(sel)
        let geminiRange = u.gemini.ranges.get(sel)
        let zr = u.zcode.ranges.get(sel)
        let pr = u.pi.ranges.get(sel)
        let or = u.opencode.ranges.get(sel)
        let dshr = u.deepseekHarness.ranges.get(sel)
        return [
            ToolCardItem(id: "claude", name: "Claude", visible: showClaude,
                         active: cr.sessions > 0 || u.claude.q5 != nil ||
                             u.claude.q7 != nil || u.claude.qf != nil,
                         tint: Theme.claude,
                         content: AnyView(claudeBlock(u.claude, cr))),
            ToolCardItem(id: "codex", name: "Codex", visible: showCodex,
                         active: xr.sessions > 0 || u.codex.p5 != nil || u.codex.pw != nil ||
                             (u.codex.reset_cards?.count ?? 0) > 0,
                         tint: Theme.codex, content: AnyView(codexBlock(u.codex, xr))),
            ToolCardItem(id: "gemini", name: "Gemini", visible: showGemini,
                         active: geminiRange.hasUsage,
                         tint: Theme.gemini,
                         content: AnyView(geminiBlock(geminiRange, quota: u.antigravity))),
            ToolCardItem(id: "zcode", name: "ZCode", visible: showZcode, active: zr.sessions > 0,
                         tint: Theme.zcode, content: AnyView(tokenUsageBlock(title: "ZCode", zr, tint: Theme.zcode, modelsOpen: $zcodeModelsOpen, toolID: "zcode"))),
            ToolCardItem(id: "pi", name: "Pi", visible: showPi, active: pr.sessions > 0,
                         tint: Theme.pi, content: AnyView(tokenUsageBlock(title: "Pi Coding Agent", pr, tint: Theme.pi, modelsOpen: $piModelsOpen, toolID: "pi"))),
            ToolCardItem(id: "deepseek_harness", name: "DeepSeek Harness", visible: showDeepSeekHarness,
                         active: dshr.sessions > 0, tint: Theme.deepseekHarness,
                         content: AnyView(tokenUsageBlock(title: "DeepSeek Harness", dshr,
                                                          tint: Theme.deepseekHarness,
                                                          modelsOpen: $deepSeekHarnessModelsOpen,
                                                          inclusiveIO: true,
                                                          toolID: "deepseek_harness"))),
            ToolCardItem(id: "opencode", name: "OpenCode", visible: showOpenCode, active: or.sessions > 0,
                         tint: Theme.opencode, content: AnyView(tokenUsageBlock(title: "OpenCode", or, tint: Theme.opencode, modelsOpen: $openCodeModelsOpen, toolID: "opencode"))),
        ]
    }

    @ViewBuilder
    private func toolCardsLayout(_ cards: [ToolCardItem], usage: Usage) -> some View {
        let ordered = UsageCardOrdering.sorted(cards) {
            UsageCardOrdering.tokens(for: $0.id, usage: usage, range: sel)
        }
        if useWide {
            EqualHeightGrid(columns: ordered.count == 1 ? 1 : 2) {
                ForEach(ordered) { item in
                    toolCard(item)
                }
            }
        } else {
            VStack(spacing: 13) {
                ForEach(ordered) { item in
                    toolCard(item)
                }
            }
        }
    }

    private func toolCard(_ item: ToolCardItem) -> some View {
        // Scrolling under a stationary pointer must not animate each passing card.
        Card(tint: item.tint, liftsOnHover: false, content: item.makeContent)
            .id(cardContentIdentity(for: item))
    }

    private func cardContentIdentity(for item: ToolCardItem) -> String {
        "\(item.id):\(sel.rawValue):\(store.syncEnabled):\(store.showAllDevices)"
    }

    // MARK: - Claude 卡片
    @ViewBuilder
    func claudeBlock(_ c: ClaudeStat, _ r: ClaudeRange) -> some View {
        let quotaState = SubscriptionQuotaState.resolve([
            (value: c.q5, stale: c.q5_stale),
            (value: c.q7, stale: c.q7_stale),
            (value: c.qf, stale: c.qf_stale),
        ])
        VStack(alignment: .leading, spacing: 11) {
            cardHead("Claude Code", tint: Theme.claude, sessions: r.sessions, toolID: "claude")
            if r.sessions > 0 {
                CostHeadline(value: Fmt.human(r.in + r.out + r.cr + r.cw), caption: L("%@ 总量", sel.label), tint: Theme.claude)
                metricGrid([
                    .init("dollarsign.circle", L("≈成本"), String(format: "$%.2f", r.cost)),
                ], hit: r.hit, extra: [
                    .init("arrow.down", L("输入"), Fmt.human(r.in)),
                    .init("arrow.up", L("输出"), Fmt.human(r.out)),
                    .init("bolt.fill", L("缓存读"), Fmt.human(r.cr)),
                    .init("square.stack.3d.up.fill", L("缓存写"), Fmt.human(r.cw)),
                ] + perfMetrics(r.perf), tint: Theme.claude)
                let claudeRows = r.models.filter { $0.name != "合成" }.map { m in // l10n-ignore
                    let denom = m.cr + m.cw + m.in
                    let hit = denom > 0 ? Double(m.cr) / Double(denom) * 100 : 0
                    return ModelRow(name: m.name, pin: m.pin, pout: m.pout, pcr: m.pcr ?? 0,
                                   cost: m.cost, total: m.total, hit: hit,
                                   tokIn: m.in, tokOut: m.out, tokCR: m.cr, tokCW: m.cw,
                                   perf: r.perf?.model(named: m.name),
                                   webSearches: m.web_searches ?? 0, webFetches: m.web_fetches ?? 0)
                }
                if !claudeRows.isEmpty {
                    modelDisclosure(claudeRows, open: $claudeModelsOpen, tint: Theme.claude)
                }
            } else if quotaState != .unavailable {
                usageEmptyHint(recent: recentUsageHint { key in
                    let range = c.ranges.get(key)
                    return range.in + range.out + range.cr + range.cw
                })
            }

            if quotaState != .unavailable {
                thinDivider
                if let q5 = c.q5 {
                    quotaRow(title: L("5h 剩余"), pct: 100 - q5, reset: c.q5_reset,
                             tint: Theme.claude, stale: c.q5_stale == true, dimWhenStale: false)
                }
                if let q7 = c.q7 {
                    quotaRow(title: L("周 · 全部剩余"), pct: 100 - q7, reset: c.q7_reset,
                             tint: Theme.claude, stale: c.q7_stale == true, dimWhenStale: false)
                    cycleSpendRow("claude", reset: c.q7_reset)
                }
                if let qf = c.qf {
                    quotaRow(title: L("周 · Fable 剩余"), pct: 100 - qf, reset: c.qf_reset,
                             tint: .orange, stale: c.qf_stale == true, dimWhenStale: false)
                }
                claudeQuotaStatus(c)
            } else if r.sessions > 0 {
                thinDivider
                quotaStateNotice(
                    title: L("暂未获取到额度数据"),
                    detail: claudeCLIQuotaEnabled
                        ? L("用量统计不受影响；登录态或网络恢复后会自动重试。")
                        : L("仅使用 CLI 时，可在「隐私与额度」开启 Claude Code CLI 额度查询。"),
                    source: L("Claude Code 额度缓存"),
                    updated: c.q_updated,
                    tint: Theme.claude
                )
            }
        }
    }

    // MARK: - Codex 卡片
    @ViewBuilder
    func codexBlock(_ x: CodexStat, _ r: CodexRange) -> some View {
        let hasQuotaData = x.p5 != nil || x.pw != nil || x.reserveQuota != nil ||
            (x.reset_cards?.count ?? 0) > 0
        VStack(alignment: .leading, spacing: 11) {
            cardHead("Codex", tint: Theme.codex, sessions: r.sessions, toolID: "codex")
            if r.sessions > 0 {
                CostHeadline(value: Fmt.human(r.in + r.cached + r.out), caption: L("%@ 总量", sel.label), tint: Theme.codex)
                metricGrid([.init("dollarsign.circle", L("≈成本"), String(format: "$%.2f", r.cost))],
                    hit: r.hit, extra: {
                    var items: [Metric] = [
                        .init("arrow.down", L("输入"), Fmt.human(r.in)),
                        .init("bolt.fill", L("缓存读"), Fmt.human(r.cached)),
                        .init("arrow.up", L("输出"), Fmt.human(r.out)),
                    ]
                    if r.reason > 0 { items.append(.init("brain", L("推理"), Fmt.human(r.reason))) }
                    return items + perfMetrics(r.perf)
                }(), tint: Theme.codex)
                if !r.models.isEmpty {
                    tokenModelDisclosure(r.models, open: $codexModelsOpen, tint: Theme.codex,
                                         reasonIncludedInOutput: true, perf: r.perf)
                }
            } else if hasQuotaData {
                usageEmptyHint(recent: recentUsageHint { key in
                    let range = x.ranges.get(key)
                    return range.in + range.out + range.reason
                })
            }
            if hasQuotaData {
                thinDivider
            }
            if let p5 = x.p5 {
                quotaRow(title: L("5h 剩余"), pct: 100 - p5, reset: x.r5,
                         tint: Theme.codex, stale: x.p5_stale == true)
            }
            if let pw = x.pw {
                quotaRow(title: L("周剩余"), pct: 100 - pw, reset: x.rw,
                         tint: Theme.codex, stale: x.pw_stale == true)
                cycleSpendRow("codex", reset: x.rw)
            }
            // Reserve 常驻:额度行跟 5h/周排在一起;按模型紧跟额度行,不跟重置卡/plan隔开。
            if let q = x.reserveQuota, let pct = q.usedPercent {
                quotaRow(title: L("Reserve 剩余"), pct: 100 - pct, detail: L("常规额度外"),
                         reset: q.resetsAt, tint: Theme.codex, stale: q.stale == true)
            }
            // Reserve 用量明细:只有按模型一行,紧跟额度行。
            if let reserve = x.reserveRanges?.get(sel), reserve.sessions > 0 {
                codexReserveBlock(reserve)
            }
            if x.p5_stale == true || x.pw_stale == true || x.reserveQuota?.stale == true {
                staleQuotaFootnote(
                    updated: x.q_updated,
                    help: L("窗口重置后本机又用过 Codex，旧读数不再准确；等下一条额度记录更新。"))
            }
            if let cards = x.reset_cards, cards.count > 0 {
                codexResetCardsRow(cards)
            }
            if let plan = x.plan {
                HStack {
                    Text("plan").font(.system(size: Theme.fontSize(11))).foregroundStyle(Theme.tTertiary)
                    Spacer()
                    Text(plan)
                        .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.tSecondary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.codex.opacity(0.16)))
                }
            }
            if r.sessions > 0 && !hasQuotaData {
                thinDivider
                quotaStateNotice(
                    title: L("暂未获取到额度数据"),
                    detail: L("用量统计不受影响；检测到订阅周期后会自动展示。"),
                    source: L("Codex 本地状态"),
                    updated: nil,
                    tint: Theme.codex
                )
            }
        }
    }

    @ViewBuilder
    func codexResetCardsRow(_ cards: CodexResetCards) -> some View {
        let expirations = cards.expires.sorted()
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                codexResetCardsOpen.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.codex)
                Text(L("重置卡"))
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(Theme.tSecondary)
                Text(L("%@ 张", cards.count))
                    .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.tPrimary)
                Spacer(minLength: 4)
                if let nearest = expirations.first {
                    // 按系统时区显示，再带上还剩多久；单行放不下时略缩小，不折行
                    Text(L("%@ · %@后", Fmt.localTime(nearest), Fmt.remaining(nearest)))
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Image(systemName: codexResetCardsOpen ? "chevron.down" : "chevron.right")
                    .font(.system(size: Theme.fontSize(8), weight: .bold))
                    .foregroundStyle(Theme.tTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expirations.first.map { L("最近一张 %@ 后到期", Fmt.remaining($0)) }
              ?? L("查看重置卡到期时间"))

        if codexResetCardsOpen {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(L("到期时间"))
                        .font(.system(size: Theme.fontSize(9.5), weight: .medium))
                        .foregroundStyle(Theme.tTertiary)
                    Spacer()
                    Text(Fmt.localTimeZoneCaption())
                        .font(.system(size: Theme.fontSize(9), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .lineLimit(1)
                }
                ForEach(Array(expirations.enumerated()), id: \.offset) { index, expiry in
                    HStack(spacing: 7) {
                        Text("\(index + 1)")
                            .font(.system(size: Theme.fontSize(9), weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.codex)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Theme.codex.opacity(0.14)))
                        Text(L("完整重置"))
                            .font(.system(size: Theme.fontSize(10.5), weight: .medium))
                            .foregroundStyle(Theme.tSecondary)
                        Spacer()
                        Text(L("%@ · %@后", Fmt.localTime(expiry), Fmt.remaining(expiry)))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
        }
    }

    // MARK: - Codex Luna Reserve 用量明细(额度行在上方跟 5h/周排在一起)
    // 明细只有按模型展开,没有顶层总量/成本大字:Reserve 只有 gpt-reserve 一个模型,
    // 顶层再摆一遍和按模型里完全重复。无用量时整个分区不显示(额度行常驻在上方)。
    @ViewBuilder
    func codexReserveBlock(_ r: CodexRange) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            tokenModelDisclosure(r.models, open: $codexReserveModelsOpen, tint: Theme.codex,
                                 reasonIncludedInOutput: true)
        }
    }

    // MARK: - Gemini / Antigravity 卡片
    @ViewBuilder
    func geminiBlock(
        _ r: GeminiRange,
        quota: ProviderQuotaStat
    ) -> some View {
        let usageLabel = sel.label
        VStack(alignment: .leading, spacing: 11) {
            if r.hasUsage {
                cardHead("Gemini / Antigravity", tint: Theme.gemini, sessions: r.sessions,
                         toolID: "gemini")
                CostHeadline(value: Fmt.human(r.totalTokens), caption: L("%@ 总量", usageLabel), tint: Theme.gemini)
                metricGrid([.init("dollarsign.circle", L("≈成本"), String(format: "$%.2f", r.cost))],
                    hit: r.hit, extra: {
                    var items: [Metric] = [
                        .init("arrow.down", L("输入"), Fmt.human(r.in)),
                        .init("arrow.up", L("输出"), Fmt.human(r.out)),
                        .init("bolt.fill", L("缓存"), Fmt.human(r.cached)),
                    ]
                    if r.thoughts > 0 { items.append(.init("brain", L("推理"), Fmt.human(r.thoughts))) }
                    return items + perfMetrics(r.perf)
                }(), tint: Theme.gemini)
                if !r.models.isEmpty {
                    let geminiRows = r.models.map { m in
                        let total = m.in + m.out + m.cached + m.thoughts
                        let denom = m.cached + m.in
                        let hit = denom > 0 ? Double(m.cached) / Double(denom) * 100 : 0
                        return ModelRow(name: m.name, pin: m.pin, pout: m.pout, pcr: m.pcr ?? 0,
                                        cost: m.cost, total: total, hit: hit,
                                        tokIn: m.in, tokOut: m.out, tokCR: m.cached, tokReason: m.thoughts,
                                        perf: r.perf?.model(named: m.name))
                    }
                    modelDisclosure(geminiRows, open: $geminiModelsOpen, tint: Theme.gemini,
                                    periodLabel: usageLabel)
                }
                if quota.available {
                    thinDivider
                    providerQuotaContent(quota, tint: Theme.gemini)
                }
            }
        }
    }

    @ViewBuilder
    func providerQuotaContent(_ quota: ProviderQuotaStat, tint: Color) -> some View {
        if quota.plan != nil || quota.account != nil {
            HStack(spacing: 6) {
                if let plan = quota.plan, !plan.isEmpty {
                    providerQuotaPill(plan, tint: tint)
                }
                if let account = quota.account, !account.isEmpty {
                    Text(account)
                        .font(.system(size: Theme.fontSize(9), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
        }

        ForEach(quota.windows) { window in
            if window.usage_known, let used = window.used_pct {
                // 采集器给的窗口名、说明是中文原文，显示时才翻译。
                quotaRow(
                    title: L10n.data(window.title),
                    pct: max(0, min(100, 100 - used)),
                    detail: window.detail.map { L10n.data($0) },
                    reset: window.reset,
                    tint: tint
                )
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L10n.data(window.title))
                        .font(.system(size: Theme.fontSize(11)))
                        .foregroundStyle(Theme.tSecondary)
                    Spacer(minLength: 6)
                    Text(window.detail.map { L10n.data($0) } ?? L("额度比例未知"))
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .multilineTextAlignment(.trailing)
                }
            }
        }

        if !quota.details.isEmpty {
            thinDivider
            VStack(spacing: 6) {
                ForEach(Array(quota.details.prefix(12).enumerated()), id: \.offset) { item in
                    let detail = item.element
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(L10n.data(detail.label))
                            .font(.system(size: Theme.fontSize(10)))
                            .foregroundStyle(Theme.tTertiary)
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(providerQuotaDetailValue(detail))
                                .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.tPrimary)
                            if let secondary = detail.secondary, !secondary.isEmpty {
                                Text(L10n.data(secondary))
                                    .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                                    .foregroundStyle(Theme.tTertiary)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
            }
        }

        if quota.stale {
            staleQuotaFootnote(
                updated: quota.updated,
                help: L("当前展示最近一次成功结果；登录态或网络恢复后会自动刷新。"))
        } else if let updated = quota.updated {
            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(.system(size: Theme.fontSize(8.5)))
                Text(L("额度更新于 %@", Fmt.reset(updated)))
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                Spacer(minLength: 4)
            }
            .foregroundStyle(Theme.tTertiary)
        }
    }

    func providerQuotaPill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.tSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.16)))
    }

    func providerQuotaDetailValue(_ detail: ProviderQuotaDetail) -> String {
        // 采集器给的标签是中文原文（显示时才翻译），按原文认。
        if detail.label.contains("到期"), let epoch = Int(detail.value) { // l10n-ignore
            return Fmt.reset(epoch)
        }
        return L10n.data(detail.value)
    }

    func tokenUsageBlock(title: String, _ r: TokenUsageRange, tint: Color,
                         modelsOpen: Binding<Bool>, inclusiveIO: Bool = false,
                         toolID: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            cardHead(title, tint: tint, sessions: r.sessions, toolID: toolID)
            if r.sessions > 0 {
                let total = r.in + r.out + r.cr + r.cw + r.reason
                CostHeadline(value: Fmt.human(total), caption: L("%@ 总量", sel.label), tint: tint)
                metricGrid([.init("dollarsign.circle", L("≈成本"), estimatedCostLabel(r))],
                    hit: r.hit, extra: tokenUsageMetrics(r, inclusiveIO: inclusiveIO)
                        + perfMetrics(r.perf), tint: tint)
                unpricedModelsNote(r.models)
                if !r.models.isEmpty {
                    tokenModelDisclosure(r.models, open: modelsOpen, tint: tint,
                                         inclusiveIO: inclusiveIO, perf: r.perf)
                }
            } else {
                emptyHint
            }
        }
    }

    /// 有 token、却既没有公开价也没有 Credits 的模型。这些不估美元（不按别的模型猜价）。
    func unpricedModels(_ models: [TokenModelStat]) -> [TokenModelStat] {
        models.filter {
            $0.in + $0.out + $0.cr + $0.cw + $0.reason > 0 && $0.cost == 0
                && ($0.cost_cny ?? 0) == 0 && $0.credits == 0
        }
    }

    /// 「≈成本」的值。用到的模型全都没有公开价时写「—」：$0.00 看着像算出来的结果。
    func estimatedCostLabel(_ r: TokenUsageRange) -> String {
        let used = r.models.filter { $0.in + $0.out + $0.cr + $0.cw + $0.reason > 0 }
        if r.cost == 0 && (r.cost_cny ?? 0) == 0 && !used.isEmpty
            && unpricedModels(used).count == used.count {
            return "—"
        }
        return nativeMoney(r.cost, r.cost_cny)
    }

    /// 写明哪些模型没算进「≈成本」，免得把部分成本当成全部花费。
    @ViewBuilder
    func unpricedModelsNote(_ models: [TokenModelStat]) -> some View {
        let unpriced = unpricedModels(models)
        if !unpriced.isEmpty {
            Text(L("≈成本未计入没有公开价的模型：%@",
                   unpriced.map { L10n.data($0.name) }.joined(separator: " · ")))
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 平均输出速度、TTFT 中位数两格，只在有样本时出现。速度 = 输出 token 总数 ÷ 生成总时长，
    /// 拿不到首字时间的请求速度含等待（端到端）；TTFT 有长尾，取中位数。
    func perfMetrics(_ perf: PerfStat?, includeTTFT: Bool = true) -> [Metric] {
        guard let perf, perf.n > 0 else { return [] }
        let includesWait = (perf.en ?? 0) > 0
        let speedLabel = includesWait ? L("平均输出速度（含等待）") : L("平均输出速度")
        var items: [Metric] = [.init("gauge.medium", speedLabel, Fmt.tps(perf.tps),
                                     help: includesWait
                                       ? L("输出 token 总数 ÷ 记录耗时；%@ 个请求中，%@ 个包含首字等待，无法还原纯生成速度", perf.n, perf.en ?? 0)
                                       : L("输出 token 总数 ÷ 生成总时长，来自 %@ 个请求；拿不到首字时间的请求按整个请求的耗时算", perf.n))]
        if includeTTFT, let ttft = perf.ttft {
            items.append(.init("timer", L("TTFT 中位数"), Fmt.seconds(ttft),
                               help: L("首字延迟：从发出请求到收到第一个 token 的时间，%@ 个请求的中位数", perf.tn ?? perf.n)))
        }
        return items
    }

    func tokenUsageMetrics(_ r: TokenUsageRange, inclusiveIO: Bool = false) -> [Metric] {
        if inclusiveIO {
            var items: [Metric] = [
                .init("arrow.down", L("输入"), Fmt.human(r.in + r.cr + r.cw)),
                .init("arrow.up", L("输出"), Fmt.human(r.out + r.reason)),
            ]
            if r.cr > 0 { items.append(.init("bolt.fill", L("其中缓存读"), Fmt.human(r.cr))) }
            if r.reason > 0 { items.append(.init("brain", L("其中推理"), Fmt.human(r.reason))) }
            if r.cw > 0 { items.append(.init("square.stack.3d.up.fill", L("其中缓存写"), Fmt.human(r.cw))) }
            return items
        }
        var items: [Metric] = [
            .init("arrow.down", L("输入"), Fmt.human(r.in)),
            .init("arrow.up", L("输出"), Fmt.human(r.out)),
            .init("bolt.fill", L("缓存读"), Fmt.human(r.cr)),
            .init("square.stack.3d.up.fill", L("缓存写"), Fmt.human(r.cw)),
        ]
        if r.reason > 0 { items.append(.init("brain", L("推理"), Fmt.human(r.reason))) }
        return items
    }

    @ViewBuilder
    private func inactiveToolsLine(_ cards: [ToolCardItem]) -> some View {
        let inactive = cards.filter { $0.visible && !$0.active }.map(\.name)
        if !inactive.isEmpty {
            Text(L("未检测到本地数据: %@", inactive.joined(separator: " · ")))
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Theme.tTertiary)
                .frame(maxWidth: .infinity)
        }
    }

    var emptyHint: some View {
        Text(L("暂无数据"))
            .font(.system(size: Theme.fontSize(10)))
            .foregroundStyle(Theme.tTertiary)
    }

    /// 空态措辞见 `UsageEmptyState`：刷新中 / 真的没有，两者必须能分辨。
    func usageEmptyHint(recent: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if store.isRefreshing {
                Text(L("正在刷新%@用量…", sel.label))
            } else {
                Text(L("%@暂无用量，额度状态如下", sel.label))
                if let recent = recent {
                    Text(L("最近一次 · %@", recent))
                }
            }
        }
        .font(.system(size: Theme.fontSize(10)))
        .foregroundStyle(Theme.tTertiary)
    }

    func recentUsageHint(_ tokens: (RangeKey) -> Int) -> String? {
        guard case .empty(let recent) = UsageEmptyState.resolve(
            selected: sel, refreshing: false, tokens: tokens
        ) else { return nil }
        return recent
    }

    func quotaStateNotice(
        title: String,
        detail: String,
        source: String,
        updated: Int?,
        tint: Color,
        warning: Bool = false
    ) -> some View {
        let statusTint = warning ? Color.orange : tint
        let updatedLabel = updated.map { L("上次更新 %@", Fmt.reset($0)) } ?? L("尚无更新时间")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .font(.system(size: Theme.fontSize(10), weight: .semibold))
                Text(title)
                    .font(.system(size: Theme.fontSize(11), weight: .semibold))
                Spacer(minLength: 4)
            }
            .foregroundStyle(statusTint.opacity(0.95))

            Text(detail)
                .font(.system(size: Theme.fontSize(9.5)))
                .foregroundStyle(Theme.tSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(.system(size: Theme.fontSize(8.5)))
                Text("\(source) · \(updatedLabel)")
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                Spacer(minLength: 4)
            }
            .foregroundStyle(Theme.tTertiary)
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(statusTint.opacity(0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(statusTint.opacity(0.16), lineWidth: 0.5)
                )
        )
    }

    func modelBadge(_ model: String, tint: Color) -> some View {
        HStack {
            Text("model").font(.system(size: Theme.fontSize(11))).foregroundStyle(Theme.tTertiary)
            Spacer()
            Text(model)
                .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tSecondary)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(tint.opacity(0.16)))
        }
    }

    // MARK: - 复用片段
    struct Metric { var icon, label, value: String; var help: String?
        init(_ i: String, _ l: String, _ v: String, help: String? = nil) {
            icon = i; label = l; value = v; self.help = help
        } }

    private enum MetricGridCell: Identifiable {
        case metric(Metric)
        case cacheHit(Double)

        var id: String {
            switch self {
            case .metric(let metric): return "metric:\(metric.icon):\(metric.label)"
            case .cacheHit: return "cache-hit"
            }
        }
    }

    // 模型明细行(Claude / Gemini 共用)。
    struct ModelRow: Identifiable {
        var name: String
        var pin: Double
        var pout: Double
        var pcr: Double = 0
        var cost: Double
        var total: Int = 0
        var hit: Double = 0
        var tokIn: Int = 0
        var tokOut: Int = 0
        var tokCR: Int = 0
        var tokCW: Int = 0
        var tokReason: Int = 0
        var perf: PerfModelStat? = nil
        var webSearches: Int = 0
        var webFetches: Int = 0
        var id: String { name }
    }

    func tokenModelTotal(_ m: TokenModelStat, reasonIncludedInOutput: Bool = false) -> Int {
        if let tokens = m.tokens, tokens > 0 { return tokens }
        return m.in + m.out + m.cr + m.cw + (reasonIncludedInOutput ? 0 : m.reason)
    }

    func tokenModelHit(_ m: TokenModelStat) -> Double {
        let denom = m.cr + m.cw + m.in
        return denom > 0 ? Double(m.cr) / Double(denom) * 100 : 0
    }

    func cardHead(_ title: String, tint: Color, sessions: Int = 0, toolID: String? = nil, range: RangeKey? = nil) -> some View {
        HStack(spacing: 7) {
            Circle().fill(tint.gradient).frame(width: 8, height: 8)
                .shadow(color: tint.opacity(0.6), radius: 3)
            Text(title).font(.system(size: Theme.fontSize(14), weight: .bold))
            if sessions > 0 {
                Text("\(sessions)")
                    .font(.system(size: Theme.fontSize(10), weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().fill(tint.opacity(0.12)))
            }
            Spacer()
            if let toolID {
                cardCopyButton(toolID: toolID, tint: tint, range: range)
            }
        }
    }

    func cardHeadPlain(_ title: String, tint: Color, toolID: String? = nil, range: RangeKey? = nil) -> some View {
        HStack(spacing: 7) {
            Circle().fill(tint.gradient).frame(width: 8, height: 8)
                .shadow(color: tint.opacity(0.6), radius: 3)
            Text(title).font(.system(size: Theme.fontSize(14), weight: .bold))
            Spacer()
            if let toolID {
                cardCopyButton(toolID: toolID, tint: tint, range: range)
            }
        }
    }

    @ViewBuilder
    private func cardCopyButton(toolID: String, tint: Color, range: RangeKey? = nil) -> some View {
        let done = copiedToolID == toolID
        Button {
            copySingleToolImage(id: toolID, range: range)
        } label: {
            Image(systemName: done ? "checkmark" : "photo.on.rectangle")
                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                .foregroundStyle(done ? tint : Theme.tTertiary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(done ? 0.10 : 0.06)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .tip(done ? L("已复制图片") : L("复制此工具用量图"))
    }

    @ViewBuilder
    func metricGrid(_ top: [Metric], hit: Double = 0, extra: [Metric] = [], tint: Color) -> some View {
        // LazyVGrid 的所有单元格共用一个列表，标识不随插入、删除或数值更新变化。
        let cells = top.map(MetricGridCell.metric)
            + (hit > 0 ? [.cacheHit(hit)] : [])
            + extra.map(MetricGridCell.metric)
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)],
                  alignment: .leading, spacing: 9) {
            ForEach(cells) { cell in
                switch cell {
                case .metric(let metric):
                    MetricCell(icon: metric.icon, label: metric.label,
                               value: metric.value, tint: tint, help: metric.help)
                case .cacheHit(let value):
                    RingMetricCell(value: value, label: "Cache Hit", tint: tint)
                }
            }
        }
    }

    var thinDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
    }

    func sessionRow(_ name: String, _ total: Int) -> some View {
        HStack {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
            Text(L("本会话 %@", name)).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
            Spacer()
            Text(Fmt.human(total))
                .font(.system(size: Theme.fontSize(10), weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.tSecondary)
        }
    }

    var disclaimer: some View {
        Text(mode == .settings ? "Made by lank" : L("成本按 API 价估算,非订阅实付"))
            .font(.system(size: Theme.fontSize(9)))
            .foregroundStyle(Theme.tTertiary)
    }

    @ViewBuilder
    func tokenModelDisclosure(_ models: [TokenModelStat], open: Binding<Bool>, tint: Color,
                              reasonIncludedInOutput: Bool = false,
                              inclusiveIO: Bool = false,
                              periodLabel: String? = nil,
                              perf: PerfStat? = nil) -> some View {
        Button {
            open.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chart.pie.fill")
                    .font(.system(size: Theme.fontSize(9))).foregroundStyle(tint)
                Text(L("按模型 (%@)", models.count))
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(Theme.tSecondary)
                Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: Theme.fontSize(8), weight: .bold))
                    .foregroundStyle(Theme.tTertiary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if open.wrappedValue || Self.expandModelsForShot {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("按模型 · %@", periodLabel ?? sel.label))
                    .font(.system(size: Theme.fontSize(11), weight: .semibold))
                    .foregroundStyle(Theme.tSecondary)
                ForEach(models) { m in
                    let total = tokenModelTotal(m, reasonIncludedInOutput: reasonIncludedInOutput)
                    let hit = tokenModelHit(m)
                    let hasBreakdown = m.in + m.out + m.cr + m.cw + m.reason > 0
                        || m.cost > 0 || m.credits > 0 || m.pin > 0 || m.pout > 0
                    let isExpanded = expandedModels.contains(m.id) || Self.expandModelsForShot
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            guard hasBreakdown else { return }
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if isExpanded { expandedModels.remove(m.id) }
                                else { expandedModels.insert(m.id) }
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 7) {
                                if hasBreakdown {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: Theme.fontSize(7), weight: .bold))
                                        .foregroundStyle(Theme.tTertiary)
                                        .frame(width: 8, height: 16)
                                } else {
                                    Color.clear.frame(width: 8, height: 16)
                                }
                                Circle().fill(tint.opacity(0.7)).frame(width: 5, height: 5)
                                    .padding(.top, 5)
                                Text(L10n.data(m.name)).font(.system(size: Theme.fontSize(11.5))).foregroundStyle(Theme.tPrimary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .layoutPriority(1)
                                Spacer(minLength: 6)
                                HStack(spacing: 6) {
                                    if total > 0 {
                                        Text(Fmt.human(total))
                                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                                            .foregroundStyle(Theme.tSecondary)
                                    }
                                    if hit > 0 {
                                        Text(String(format: "%.0f%%", hit))
                                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                                            .foregroundStyle(Theme.tSecondary)
                                            .padding(.horizontal, 4).padding(.vertical, 1)
                                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                                    }
                                    if m.cost > 0 || (m.cost_cny ?? 0) > 0 {
                                        Text(nativeMoney(m.cost, m.cost_cny))
                                            .font(.system(size: Theme.fontSize(11.5), weight: .semibold, design: .monospaced))
                                            .foregroundStyle(Theme.tPrimary)
                                    }
                                    if m.credits > 0 {
                                        Text("\(Fmt.credits(m.credits)) C")
                                            .font(.system(size: Theme.fontSize(11.5), weight: .semibold, design: .monospaced))
                                            .foregroundStyle(Theme.tPrimary)
                                    }
                                }
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if isExpanded && hasBreakdown {
                            modelDetailRow(tokIn: inclusiveIO ? m.in + m.cr + m.cw : m.in,
                                           tokOut: inclusiveIO ? m.out + m.reason : m.out,
                                           tokCR: m.cr, tokCW: m.cw,
                                           tokReason: m.reason,
                                           pin: m.pin, pout: m.pout, pcr: m.pcr, hit: hit, tint: tint,
                                           componentsAreSubtotals: inclusiveIO, priceRef: m.pref,
                                           perf: perf?.model(named: m.name))
                        }
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.05)))
        }
    }

    @ViewBuilder
    func modelDisclosure(
        _ models: [ModelRow],
        open: Binding<Bool>,
        tint: Color,
        periodLabel: String? = nil
    ) -> some View {
        Button {
            open.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chart.pie.fill")
                    .font(.system(size: Theme.fontSize(9))).foregroundStyle(tint)
                Text(L("按模型 (%@)", models.count))
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(Theme.tSecondary)
                Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: Theme.fontSize(8), weight: .bold))
                    .foregroundStyle(Theme.tTertiary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if open.wrappedValue || Self.expandModelsForShot {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("按模型 · %@", periodLabel ?? sel.label))
                    .font(.system(size: Theme.fontSize(11), weight: .semibold))
                    .foregroundStyle(Theme.tSecondary)
                ForEach(models) { m in
                    let isExpanded = expandedModels.contains(m.id) || Self.expandModelsForShot
                    let hasWebTools = m.webSearches > 0 || m.webFetches > 0
                    let name = L10n.data(m.name)
                    let compactWebTools = name.count > 18 || (m.webSearches > 0 && m.webFetches > 0)
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if isExpanded { expandedModels.remove(m.id) }
                                else { expandedModels.insert(m.id) }
                            }
                        } label: {
                            HStack(alignment: hasWebTools ? .center : .top, spacing: 7) {
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: Theme.fontSize(7), weight: .bold))
                                    .foregroundStyle(Theme.tTertiary)
                                    .frame(width: 8, height: 16)
                                Circle().fill(tint.opacity(0.7)).frame(width: 5, height: 5)
                                    .padding(.top, hasWebTools ? 0 : 5)
                                HStack(spacing: 4) {
                                    Text(name)
                                        .font(.system(size: Theme.fontSize(11.5)))
                                        .foregroundStyle(Theme.tPrimary)
                                        .lineLimit(hasWebTools ? 1 : 2)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .help(hasWebTools ? name : "")
                                    if m.webSearches > 0 {
                                        webToolBadge(L("搜索 ×%@", m.webSearches), count: m.webSearches,
                                                     icon: compactWebTools ? "magnifyingglass" : nil, tint: tint)
                                    }
                                    if m.webFetches > 0 {
                                        webToolBadge(L("网页读取 ×%@", m.webFetches), count: m.webFetches,
                                                     icon: compactWebTools ? "doc.text" : nil, tint: tint)
                                    }
                                }
                                .frame(maxWidth: hasWebTools ? .infinity : nil, alignment: .leading)
                                .layoutPriority(1)
                                if !hasWebTools {
                                    Spacer(minLength: 6)
                                }
                                HStack(spacing: 6) {
                                    if m.total > 0 {
                                        Text(Fmt.human(m.total))
                                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                                            .foregroundStyle(Theme.tSecondary)
                                    }
                                    if m.hit > 0 {
                                        Text(String(format: "%.0f%%", m.hit))
                                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                                            .foregroundStyle(Theme.tSecondary)
                                            .padding(.horizontal, 4).padding(.vertical, 1)
                                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                                    }
                                    Text(String(format: "$%.2f", m.cost))
                                        .font(.system(size: Theme.fontSize(11.5), weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Theme.tPrimary)
                                }
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if isExpanded {
                            modelDetailRow(tokIn: m.tokIn, tokOut: m.tokOut, tokCR: m.tokCR, tokCW: m.tokCW,
                                           tokReason: m.tokReason,
                                           pin: m.pin, pout: m.pout, pcr: m.pcr, hit: m.hit, tint: tint,
                                           perf: m.perf)
                        }
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.05)))
        }
    }

    private func webToolBadge(_ label: String, count: Int, icon: String?, tint: Color) -> some View {
        HStack(spacing: 2) {
            if let icon {
                Image(systemName: icon)
                Text("×\(count)")
            } else {
                Text(label)
            }
        }
        .font(.system(size: Theme.fontSize(9), weight: .medium))
        .foregroundStyle(Theme.tSecondary)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Capsule().fill(tint.opacity(0.14)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .help(label)
    }

    @ViewBuilder
    func modelDetailRow(tokIn: Int, tokOut: Int, tokCR: Int, tokCW: Int, tokReason: Int = 0,
                         pin: Double, pout: Double, pcr: Double = 0, hit: Double = 0, tint: Color,
                         componentsAreSubtotals: Bool = false, priceRef: String? = nil,
                         perf: PerfModelStat? = nil) -> some View {
        // 跟卡片上的指标一个规格：字号随面板字号设置，数值用主色，标签用次级色。
        // 以前固定 8.5 / 9 号加三级灰，叠在半透明底色上看着发虚。
        let tagFont = Font.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced)
        let labelFont = Font.system(size: Theme.fontSize(9.5))
        let bg = tint.opacity(0.08)
        let border = tint.opacity(0.18)
        HStack(spacing: 0) {
            Spacer().frame(width: 20)
            FlowLayout(spacing: 4) {
                detailTag("↓ \(Fmt.human(tokIn))", label: L("输入"), tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                detailTag("↑ \(Fmt.human(tokOut))", label: L("输出"), tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                if tokCR > 0 {
                    detailTag("⚡ \(Fmt.human(tokCR))", label: componentsAreSubtotals ? L("其中缓存读") : L("缓存读"),
                              tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                }
                if tokCW > 0 {
                    detailTag("✎ \(Fmt.human(tokCW))", label: componentsAreSubtotals ? L("其中缓存写") : L("缓存写"),
                              tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                }
                if tokReason > 0 {
                    detailTag("◉ \(Fmt.human(tokReason))", label: componentsAreSubtotals ? L("其中推理") : L("推理"),
                              tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                }
                if let perf {
                    HStack(spacing: 2) {
                        Text((perf.en ?? 0) > 0 ? L("平均速度（含等待）") : L("平均速度")).font(labelFont).foregroundStyle(Theme.tSecondary)
                        Text(Fmt.tps(perf.tps)).font(tagFont).foregroundStyle(tint)
                        if let ttft = perf.ttft {
                            Text("·").font(tagFont).foregroundStyle(tint.opacity(0.6))
                            Text(L("TTFT 中位数")).font(labelFont).foregroundStyle(Theme.tSecondary)
                            Text(Fmt.seconds(ttft)).font(tagFont).foregroundStyle(tint)
                        }
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                    .background(Capsule().fill(bg))
                    .overlay(Capsule().strokeBorder(border, lineWidth: 0.5))
                    .help((perf.en ?? 0) > 0
                          ? L("输出 token 总数 ÷ 记录耗时；%@ 个请求中，%@ 个包含首字等待，无法还原纯生成速度", perf.n, perf.en ?? 0)
                          : perf.ttft == nil
                            ? L("平均输出速度来自 %@ 个请求", perf.n)
                            : L("平均输出速度来自 %@ 个请求，TTFT 中位数来自其中 %@ 个", perf.n, perf.tn ?? perf.n))
                }
                if hit > 0 {
                    HStack(spacing: 2) {
                        Text(L("命中")).font(labelFont).foregroundStyle(Theme.tSecondary)
                        Text(String(format: "%.0f%%", hit)).font(tagFont).foregroundStyle(tint)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                    .background(Capsule().fill(bg))
                    .overlay(Capsule().strokeBorder(border, lineWidth: 0.5))
                }
                if pin > 0 || pout > 0 {
                    HStack(spacing: 2) {
                        // 没有公开价、借别的模型估算的，加「≈」，悬停说明参照了谁
                        Text(priceRef == nil ? "$" : "≈$").font(tagFont).foregroundStyle(tint)
                        Text("\(String(format: "%.2g", pin))/\(String(format: "%.2g", pout))")
                            .font(tagFont).foregroundStyle(tint)
                        // 缓存读常占 Token 的绝大部分：不写出它的单价，按输入 / 输出价
                        // 比较两个模型会得出反直觉的结论（例如 Opus 5.5 与 Sonnet 5.5 同为 0.2）。
                        if pcr > 0 {
                            Text("·").font(tagFont).foregroundStyle(tint.opacity(0.6))
                            Text(L("读")).font(labelFont).foregroundStyle(Theme.tSecondary)
                            Text(String(format: "%.2g", pcr)).font(tagFont).foregroundStyle(tint)
                        }
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                    .background(Capsule().fill(tint.opacity(0.12)))
                    .overlay(Capsule().strokeBorder(tint.opacity(0.25), lineWidth: 0.5))
                    .help(priceRef.map { L("没有公开价格，按 %@ 的单价估算", L10n.data($0)) }
                          ?? L("每百万 token 的输入 / 输出单价，读 = 缓存读"))
                }
            }
        }
        .padding(.top, 5).padding(.bottom, 2)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    func detailTag(_ value: String, label: String, tagFont: Font, labelFont: Font,
                    bg: Color, border: Color) -> some View {
        HStack(spacing: 3) {
            Text(label).font(labelFont).foregroundStyle(Theme.tSecondary)
            Text(value).font(tagFont).foregroundStyle(Theme.tPrimary)
        }
        .padding(.horizontal, 6).padding(.vertical, 2.5)
        .background(Capsule().fill(bg))
        .overlay(Capsule().strokeBorder(border, lineWidth: 0.5))
    }

    struct FlowLayout: Layout {
        var spacing: CGFloat = 4
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let rows = computeRows(proposal: proposal, subviews: subviews)
            let height = rows.enumerated().reduce(CGFloat(0)) { acc, pair in
                let rowHeight = pair.element.map { $0.size.height }.max() ?? 0
                return acc + rowHeight + (pair.offset > 0 ? spacing : 0)
            }
            return CGSize(width: proposal.width ?? 0, height: height)
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let rows = computeRows(proposal: proposal, subviews: subviews)
            var y = bounds.minY
            for row in rows {
                let rowHeight = row.map { $0.size.height }.max() ?? 0
                var x = bounds.minX
                for item in row {
                    item.subview.place(at: CGPoint(x: x, y: y + (rowHeight - item.size.height) / 2),
                                       proposal: ProposedViewSize(item.size))
                    x += item.size.width + spacing
                }
                y += rowHeight + spacing
            }
        }
        private struct RowItem {
            let subview: LayoutSubview
            let size: CGSize
        }
        private func computeRows(proposal: ProposedViewSize, subviews: Subviews) -> [[RowItem]] {
            let maxW = proposal.width ?? .infinity
            var rows: [[RowItem]] = [[]]
            var x: CGFloat = 0
            for sv in subviews {
                let size = sv.sizeThatFits(.unspecified)
                if !rows[rows.count - 1].isEmpty && x + size.width > maxW {
                    rows.append([])
                    x = 0
                }
                rows[rows.count - 1].append(RowItem(subview: sv, size: size))
                x += size.width + spacing
            }
            return rows
        }
    }

    /// 一行额度。
    ///
    /// 缓存读数保留到窗口重置。Claude 卡片用下方的更新时间提示新鲜度，
    /// 同一窗口内沿用正常条色。
    func quotaRow(title: String, pct: Double, detail: String? = nil, reset: Int?,
                  tint: Color, stale: Bool = false, dimWhenStale: Bool = true) -> some View {
        let low = pct <= 15 && !stale
        let dimmed = stale && dimWhenStale
        let resetSinceReading = SubscriptionQuotaPresentation.hasResetSinceReading(
            stale: stale, reset: reset)
        return VStack(spacing: 4) {
            HStack {
                Text(title).font(.system(size: Theme.fontSize(11))).foregroundStyle(Theme.tSecondary)
                if let d = detail {
                    Text(d)
                        .font(.system(size: Theme.fontSize(10), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                }
                Spacer()
                if resetSinceReading {
                    Text(L("已重置"))
                        .font(.system(size: Theme.fontSize(11), weight: .semibold))
                        .foregroundStyle(Theme.tTertiary)
                } else {
                    Text(SubscriptionQuotaPresentation.remainingLabel(pct))
                        .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                        .foregroundStyle(low ? AnyShapeStyle(.red)
                                             : AnyShapeStyle(dimmed ? Theme.tTertiary : Theme.tPrimary))
                    // 无重置时间时不显示「· ?」，避免分产品行误导。
                    if reset != nil {
                        Text("· \(Fmt.reset(reset))")
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                    }
                }
            }
            // 已经翻篇的窗口不画旧进度条：空条像「剩 0%」，满条像「回满了」，都不对
            if !resetSinceReading {
                MiniBar(value: pct, tint: low ? .red : tint.opacity(dimmed ? 0.4 : 1))
            }
        }
        .opacity(dimmed ? 0.65 : 1)
        .help(resetSinceReading
              ? L("窗口已在 %@ 重置，还没读到新窗口的额度", Fmt.reset(reset))
              : stale ? L("上次读到的额度，尚未刷新")
                      : (reset != nil ? L("%@ 后重置", Fmt.countdown(reset)) : ""))
    }

    /// 额度行下面的「从上次重置到现在花了多少」。数据来自额度曲线页同一份周期统计，
    /// 已合并所有设备；周期已经翻篇（还没刷到新周期）时不显示，免得算上旧周期的钱。
    @ViewBuilder
    func cycleSpendRow(_ tool: String, reset: Int?) -> some View {
        if let cycle = cycleDetail.payload?.currentCycle(for: tool, endingAt: reset),
           let cost = cycle.costLabel {
            HStack(spacing: 5) {
                Text(L("本周期已花"))
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(Theme.tSecondary)
                    .lineLimit(1)
                    .fixedSize()
                Text(L("自 %@", Fmt.day(cycle.start)))
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                // 金额和 token 数不许折行，窄的时候让「自 xx-xx」去截断
                Text("≈ \(cost)")
                    .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.tPrimary)
                    .fixedSize()
                Text("· \(cycle.approx ? "≈" : "")\(Fmt.human(cycle.tokens))")
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize()
            }
            .help(Fmt.reset(cycle.start) + " → " + L("上次额度重置到现在，所有设备合计，按 API 价折算"))
        }
    }

    @ViewBuilder
    func claudeQuotaStatus(_ stat: ClaudeStat) -> some View {
        // 读数的来源是一起刷新的：只要还有一个窗口是新的，其余过期的只是窗口翻篇（行上写「已重置」）
        let hasFreshQuota = (stat.q5 != nil && stat.q5_stale != true) ||
            (stat.q7 != nil && stat.q7_stale != true) ||
            (stat.qf != nil && stat.qf_stale != true)
        if hasFreshQuota {
            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(.system(size: Theme.fontSize(9)))
                Text(L("额度更新") + " · " + (stat.q_updated.map { Fmt.reset($0) } ?? L("更新时间未知")))
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                Spacer()
            }
            .foregroundStyle(Theme.tTertiary)
            .help(L("来自 Claude Code CLI 或 Desktop"))
        } else if claudeCLIQuotaEnabled && ClaudeCLIQuotaBridge.isWaitingForClaudeCodeLogin {
            // Tokei never renews Claude Code's token, so say why the reading is frozen.
            staleQuotaFootnote(
                updated: stat.q_updated,
                suffix: L("Claude Code 登录已过期"),
                help: L("Tokei 不替 Claude Code 续期登录，下次使用 Claude Code 后自动恢复"))
        } else {
            staleQuotaFootnote(
                updated: stat.q_updated,
                help: L("Claude Code 或 Claude 桌面端下次读到额度时自动刷新"))
        }
    }

    /// 读数过期时的落款。照常展示最后一次读数，这里只轻轻标一下是什么时候读到的——
    /// 应用退出一晚、工具久没用都会这样，不是故障，不用警告框。
    func staleQuotaFootnote(updated: Int?, suffix: String? = nil, help: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: Theme.fontSize(9)))
            Text(([L("上次读到 · %@", updated.map { Fmt.reset($0) } ?? L("更新时间未知"))] +
                  (suffix.map { [$0] } ?? [])).joined(separator: " · "))
                .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            Spacer()
        }
        .foregroundStyle(Theme.tTertiary)
        .help(help)
    }

    var footer: some View {
        HStack(spacing: 4) {
            disclaimer
            Spacer()
            KeepAwakeMenu(ka: store.keepAwake)
            IconButton(
                icon: copyFeedback ? "checkmark" : "photo.on.rectangle",
                label: copyFeedback ? L("已复制") : L("复制")
            ) {
                copyUsageImage()
            }
            IconButton(icon: "arrow.clockwise", label: L("刷新")) {
                DataLoader.requestClaudeQuotaRefresh()
                store.refresh()
            }
            IconButton(icon: "power", label: L("退出")) { NSApp.terminate(nil) }
        }
    }

    /// Generate a multi-tool share card image for the current range.
    private func copyUsageImage() {
        guard let usage = store.usage else { return }
        let ok = UsageShareImage.copyToPasteboard(
            usage: usage,
            range: sel,
            visibility: toolVisibility,
            updated: store.lastUpdated
        )
        guard ok else { return }
        copiedToolID = nil
        copyFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            copyFeedback = false
        }
    }

    /// Generate a single-tool share card (native-style) for one agent/card.
    private func copySingleToolImage(id: String, range: RangeKey? = nil) {
        let targetRange = range ?? sel
        guard let usage = store.usage,
              let line = UsageSummaryBuilder.line(
                forToolID: id, usage: usage, range: targetRange, visibility: toolVisibility
              ) else { return }
        let ok = UsageShareImage.copyToPasteboard(
            line: line, range: targetRange, updated: store.lastUpdated
        )
        guard ok else { return }
        copyFeedback = false
        copiedToolID = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if copiedToolID == id { copiedToolID = nil }
        }
    }

    @State private var updateSpin = false

    private var updateRing: some View {
        Circle()
            .strokeBorder(
                AngularGradient(colors: [.cyan, .blue, .purple, .cyan],
                               center: .center),
                lineWidth: 2
            )
            .frame(width: 26, height: 26)
    }

    @ViewBuilder
    private var updatePill: some View {
        switch updater.state {
        case .available(let tag, _, _):
            Button { updater.performUpdate() } label: {
                ZStack {
                    // 面板关着时退化成静态圆环。这棵视图树永不释放,
                    // repeatForever 会一直驱动 CoreAnimation 显示周期空烧 CPU。
                    if store.popoverVisible {
                        updateRing
                            .rotationEffect(.degrees(updateSpin ? 360 : 0))
                            .onAppear {
                                withAnimation(.linear(duration: 2.5).repeatForever(autoreverses: false)) {
                                    updateSpin = true
                                }
                            }
                            .onDisappear { updateSpin = false }
                    } else {
                        updateRing
                    }
                    Image(systemName: "arrow.up")
                        .font(.system(size: Theme.fontSize(10), weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            .tip(L("升级 %@", tag))
        case .downloading(let p):
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.1), lineWidth: 2)
                    .frame(width: 26, height: 26)
                Circle()
                    .trim(from: 0, to: p)
                    .stroke(Color.cyan, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .frame(width: 26, height: 26)
                    .rotationEffect(.degrees(-90))
                Text("\(Int(p * 100))")
                    .font(.system(size: Theme.fontSize(7), weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.tSecondary)
            }
        case .installing:
            ZStack {
                Circle()
                    .strokeBorder(
                        AngularGradient(colors: [.clear, Theme.claude], center: .center),
                        lineWidth: 2
                    )
                    .frame(width: 26, height: 26)
                    .rotationEffect(.degrees(updateSpin ? 360 : 0))
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: Theme.fontSize(9), weight: .bold))
                    .foregroundStyle(Theme.claude)
            }
        case .failed:
            Button { updater.checkForUpdate(userInitiated: true) } label: {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(.red)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .tip(L("重试"))
        default:
            EmptyView()
        }
    }

    @ObservedObject private var updater = Updater.shared
    @ObservedObject private var loginItem = Shot.isOffline ? Shot.offlineLoginItem : LoginItemManager.shared
    @State private var priceUpdating = false
    @State private var priceResult = ""
    @State private var debugRunning = false
    @State private var debugOutput = ""
    @State private var debugExpanded = false
    @State private var cachedRemoteUrl = ""
    @AppStorage("syncDir") private var syncDir = ""
    @AppStorage("deviceName") private var deviceName = ""
    @State private var configuredDeviceID: String?
    @AppStorage("autoSync") private var autoSync = false
    @AppStorage("syncInterval") private var syncInterval = SyncManager.defaultSyncInterval
    @AppStorage("sitReminderOn") private var sitReminderOn = false
    @AppStorage("sitReminderInterval") private var sitReminderInterval = 90
    @AppStorage(MenuBarStyle.defaultsKey) private var menuBarStyle = MenuBarStyle.system.rawValue
    @AppStorage(MenuBarDensity.defaultsKey) private var menuBarDensity = MenuBarDensity.full.rawValue
    @AppStorage(MenuBarContent.defaultsKey) private var menuBarContent = MenuBarContent.quota.rawValue
    @AppStorage(MenuBarTokenPeriod.defaultsKey) private var menuBarTokenPeriod = MenuBarTokenPeriod.today.rawValue
    @AppStorage("menuBarTokenClaude") private var menuBarTokenClaude = true
    @AppStorage("menuBarTokenCodex") private var menuBarTokenCodex = true
    @AppStorage("menuBarTokenAntigravity") private var menuBarTokenAntigravity = false
    /// 空字符串表示没选过，见 AppLanguage.selected。
    @AppStorage(PanelFontSize.defaultsKey) private var panelFontSize = PanelFontSize.small.rawValue
    @AppStorage(AppLanguage.defaultsKey) private var appLanguage = ""

    var settingsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsHeader

            HStack(alignment: .top, spacing: 11) {
                VStack(alignment: .leading, spacing: 11) {
                    settingsAgentsSection
                    settingsDiagnosticsSection
                    settingsPricingSection
                }
                .frame(width: settingsColumnWidth, alignment: .top)

                VStack(alignment: .leading, spacing: 11) {
                    settingsAppearanceSection
                    settingsMenuBarSection
                    settingsUpdateSection
                    settingsPrivacySection
                    settingsSystemSection
                    settingsReminderSection
                    settingsSyncSection
                    if !store.syncEnabled { settingsRemoteHintSection }
                }
                .frame(width: settingsColumnWidth, alignment: .top)
            }

        }
        .onAppear {
            guard !Shot.isOffline else { return }
            loginItem.refresh()
            if let cfg = SyncManager.loadConfig() {
                if let persistedID = Self.validSyncDeviceID(cfg.device_id) {
                    configuredDeviceID = persistedID
                    deviceName = persistedID
                    store.syncManager.config = cfg
                }
                if syncDir.isEmpty && !cfg.sync_dir.isEmpty {
                    let expanded = (cfg.sync_dir as NSString).expandingTildeInPath
                    if FileManager.default.fileExists(atPath: expanded) {
                        syncDir = expanded
                    }
                }
                if UserDefaults.standard.object(forKey: "syncEnabled") == nil,
                   !cfg.sync_dir.isEmpty {
                    let expanded = (cfg.sync_dir as NSString).expandingTildeInPath
                    if FileManager.default.fileExists(atPath: expanded) {
                        store.syncEnabled = true
                    }
                }
                if let auto = cfg.auto_sync { autoSync = auto }
                syncInterval = SyncManager.normalizedSyncInterval(cfg.sync_interval)
                if store.syncEnabled && autoSync {
                    store.startAutoSync(minutes: syncInterval)
                }
            }
            if !syncDir.isEmpty {
                DispatchQueue.global(qos: .userInitiated).async {
                    let url = Self.gitRemoteUrl(syncDir)
                    DispatchQueue.main.async { cachedRemoteUrl = url }
                }
            }
        }
    }

    /// 窗口 → 开关的唯一映射。@AppStorage 只能是独立属性，所有读写都从这里走。
    private func menuBarQuotaBinding(_ source: MenuBarQuotaSource) -> Binding<Bool> {
        switch source {
        case .claude5h: return $menuBarQuotaClaude5h
        case .claudeWeek: return $menuBarQuotaClaudeWeek
        case .claudeFable: return $menuBarQuotaClaudeFable
        case .codex5h: return $menuBarQuotaCodex5h
        case .codexWeek: return $menuBarQuotaCodexWeek
        case .antigravityGeminiWeek: return $menuBarQuotaAntigravityGeminiWeek
        case .antigravityGemini5h: return $menuBarQuotaAntigravityGemini5h
        case .antigravityClaudeGPTWeek: return $menuBarQuotaAntigravityClaudeGPTWeek
        case .antigravityClaudeGPT5h: return $menuBarQuotaAntigravityClaudeGPT5h
        case .antigravityArgonWeek: return $menuBarQuotaAntigravityArgonWeek
        }
    }

    /// 状态栏真会画出来的那几项。和 `metrics(in:)` 共用一个谓词，
    /// 提示语和预览才不会宣布一个状态栏根本没画的组合。
    private var menuBarQuotaSelectedSources: [MenuBarQuotaSource] {
        MenuBarQuotaSource.allCases.filter {
            guard menuBarQuotaBinding($0).wrappedValue else { return false }
            guard let usage = store.usage else { return true }
            return $0.isRenderable(in: usage)
        }
    }

    /// 额度开关合成一个值，菜单栏刷新只挂一个 onChange。
    private var menuBarQuotaDigest: String {
        MenuBarQuotaSource.allCases
            .map { menuBarQuotaBinding($0).wrappedValue ? "1" : "0" }
            .joined()
    }

    private var menuBarQuotaHint: String {
        let selected = menuBarQuotaSelectedSources
        if selected.isEmpty { return L("全部关闭，状态栏只留图标。") }
        let shown = selected.prefix(2).map(\.label).joined(separator: " · ")
        if selected.count > 2 {
            let hidden = selected.dropFirst(2).map(\.label).joined(separator: "、")
            return L("双额度显示：%@；%@ 放不下。", shown, hidden)
        }
        return L("双额度显示：%@。", shown)
    }

    private func menuBarTokenBinding(_ source: MenuBarTokenSource) -> Binding<Bool> {
        switch source {
        case .claude: return $menuBarTokenClaude
        case .codex: return $menuBarTokenCodex
        case .antigravity: return $menuBarTokenAntigravity
        }
    }

    private var menuBarTokenDigest: String {
        MenuBarTokenSource.allCases.map { menuBarTokenBinding($0).wrappedValue ? "1" : "0" }.joined()
    }

    var settingsAppearanceSection: some View {
        settingsSection("textformat.size", L("界面")) {
            settingsStackedValue(L("语言")) {
                Picker(L("语言"), selection: Binding(
                    get: { AppLanguage.selected.rawValue },
                    set: { value in
                        appLanguage = value
                        NotificationCenter.default.post(name: L10n.languageDidChange, object: nil)
                    }
                )) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.optionName).tag(language.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.mini)
                .frame(width: settingsMenuPickerWidth)
            }
            settingsStackedValue(L("字体大小")) {
                Picker(L("字体大小"), selection: $panelFontSize) {
                    ForEach(PanelFontSize.allCases) { size in
                        Text(size.label).tag(size.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .frame(width: settingsMenuPickerWidth)
            }
        }
    }

    var settingsMenuBarSection: some View {
        settingsSection("menubar.rectangle", L("菜单栏")) {
            settingsStackedValue(L("显示内容")) {
                settingsFittingPicker(L("显示内容"), selection: $menuBarContent) {
                    ForEach(MenuBarContent.allCases) { content in
                        Text(content.label).tag(content.rawValue)
                    }
                }
            }
            if menuBarContent == MenuBarContent.tokens.rawValue {
                settingsStackedValue(L("用量范围")) {
                    settingsFittingPicker(L("用量范围"), selection: $menuBarTokenPeriod) {
                        ForEach(MenuBarTokenPeriod.allCases) { period in
                            Text(period.label).tag(period.rawValue)
                        }
                    }
                }
            }
            settingsStackedValue(L("样式")) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6),
                                    GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(MenuBarStyle.allCases) { style in
                        menuBarStyleTile(style)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L("菜单栏样式"))
            }

            settingsStackedValue(L("信息")) {
                settingsFittingPicker(L("菜单栏信息量"), selection: $menuBarDensity) {
                    ForEach(MenuBarDensity.allCases) { density in
                        Text(density.label(for: MenuBarContent(rawValue: menuBarContent) ?? .quota)).tag(density.rawValue)
                    }
                }
            }

            if menuBarContent == MenuBarContent.tokens.rawValue {
                settingsStackedValue(L("用量来源")) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 7),
                                        GridItem(.flexible(), spacing: 7)], spacing: 7) {
                        ForEach(MenuBarTokenSource.allCases) { source in
                            settingsRow(source.label, tint: source.themeColor,
                                        isOn: menuBarTokenBinding(source))
                        }
                    }
                }
                Text(L("双用量按顺序显示前两项，单用量显示用量最大的工具。鼠标悬停可看工具、范围和精确 Token 数；全部关闭时只留图标。"))
                    .font(.system(size: Theme.fontSize(9), weight: .medium))
                    .foregroundStyle(Theme.tSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L("今日沿用卡片的统计范围。本周期按实际额度重置时间统计：Claude、Codex 为周周期，Antigravity 按各账号窗口。没有匹配的周期记录时显示「—」。"))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if menuBarTokenAntigravity {
                    Text(L("Gemini / Antigravity 的今日用量包含 Gemini CLI；本周期为 Antigravity 各周额度池的本机用量合计。"))
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                settingsStackedValue(L("额度来源")) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 7),
                                        GridItem(.flexible(), spacing: 7)], spacing: 7) {
                        ForEach(MenuBarQuotaSource.allCases) { source in
                            settingsRow(source.label, tint: source.themeColor,
                                        isOn: menuBarQuotaBinding(source))
                        }
                    }
                }

                Text(menuBarQuotaHint)
                    .font(.system(size: Theme.fontSize(9), weight: .medium))
                    .foregroundStyle(Theme.tSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(L("双额度按顺序显示前两项，单额度显示剩余最少的一项。悬停图标可查看额度窗口；读数过期时变淡，重置后显示「—」。"))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: menuBarStyle) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
        .onChange(of: menuBarDensity) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
        .onChange(of: menuBarQuotaDigest) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
        .onChange(of: menuBarContent) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
        .onChange(of: menuBarTokenPeriod) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
        .onChange(of: menuBarTokenDigest) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
    }

    var settingsUpdateSection: some View {
        settingsSection("arrow.triangle.2.circlepath", L("版本与更新")) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("当前版本 %@", Updater.releaseTag))
                        .font(.system(size: Theme.fontSize(10), weight: .medium))
                        .foregroundStyle(Theme.tPrimary)
                    Text(Updater.isLocalBuild ? L("本地验证版不自动检查，可手动检查") : L("启动时自动检查，也可在这里手动检查"))
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                }
                Spacer()
                Group {
                    switch updater.state {
                    case .idle:
                        settingsActionButton(icon: "arrow.triangle.2.circlepath", title: L("检查更新")) {
                            updater.checkForUpdate(userInitiated: true)
                        }
                    case .checking:
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text(L("正在检查"))
                        }
                        .font(.system(size: Theme.fontSize(9), weight: .medium))
                        .foregroundStyle(Theme.tTertiary)
                    case .upToDate:
                        Label(L("已是最新版本"), systemImage: "checkmark.circle.fill")
                            .font(.system(size: Theme.fontSize(9), weight: .medium))
                            .foregroundStyle(.green)
                    case .available(let tag, _, _):
                        settingsActionButton(icon: "arrow.down.circle.fill", title: L("升级到 %@", tag)) {
                            updater.performUpdate()
                        }
                    case .downloading(let progress):
                        Text(L("下载中 %@%%", Int(progress * 100)))
                            .font(.system(size: Theme.fontSize(9), weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.tSecondary)
                    case .installing:
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text(L("正在安装"))
                        }
                        .font(.system(size: Theme.fontSize(9), weight: .medium))
                        .foregroundStyle(Theme.tSecondary)
                    case .failed(let message):
                        VStack(alignment: .trailing, spacing: 3) {
                            settingsActionButton(icon: "arrow.clockwise", title: L("重试")) {
                                updater.checkForUpdate(userInitiated: true)
                            }
                            Text(message)
                                .font(.system(size: Theme.fontSize(8)))
                                .foregroundStyle(.red.opacity(0.85))
                                .lineLimit(2)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04)))
        }
    }

    var settingsSystemSection: some View {
        settingsSection("gearshape.2", L("系统")) {
            settingsToggleRow(
                L("登录时启动"),
                isOn: Binding(
                    get: { loginItem.enabled },
                    set: { loginItem.setEnabled($0) }
                )
            )

            if loginItem.requiresApproval {
                HStack(spacing: 7) {
                    Text(L("需要在系统设置中允许"))
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                    Spacer()
                    settingsActionButton(icon: "gear", title: L("打开设置")) {
                        loginItem.openSystemSettings()
                    }
                }
            } else if let error = loginItem.errorMessage {
                Text(error)
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(.red.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var settingsAgentsSection: some View {
        settingsSection("square.grid.2x2", L("显示卡片")) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 7),
                                GridItem(.flexible(), spacing: 7)], spacing: 7) {
                settingsRow("Claude", tint: Theme.claude, isOn: $showClaude)
                settingsRow("Codex", tint: Theme.codex, isOn: $showCodex)
                settingsRow("Gemini / Antigravity", tint: Theme.gemini, isOn: $showGemini)
                settingsRow("ZCode", tint: Theme.zcode, isOn: $showZcode)
                settingsRow("Pi", tint: Theme.pi, isOn: $showPi)
                settingsRow("DeepSeek Harness", tint: Theme.deepseekHarness, isOn: $showDeepSeekHarness)
                settingsRow("OpenCode", tint: Theme.opencode, isOn: $showOpenCode)
            }
        }
        .onChange(of: showGemini) { enabled in
            SyncManager.setAntigravityQuotaEnabled(enabled)
            store.refresh()
        }
    }

    var settingsPrivacySection: some View {
        settingsSection("lock.shield", L("隐私与额度")) {
            settingsToggleRow(L("应用活跃统计"), isOn: $activityStatisticsEnabled)
            Text(L("用于了解应用的活跃安装数量，默认开启，可随时关闭。每次启动仅尝试上报一次随机安装 ID、Tokei 版本及系统名称和主次版本。服务端记录首次和最近活跃时间，并保存最近一次来源 IP。不会上传账号、项目、对话、Token、费用或额度。关闭后停止发送，重新开启于下次启动生效；安装 ID 不参与多设备同步。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)

            thinDivider

            settingsToggleRow(L("Claude Code CLI 额度查询"), isOn: $claudeCLIQuotaEnabled)
            Text(L("默认关闭。开启后仅在 Claude Desktop 缓存不可用时，使用 Claude Code CLI 已有登录态向 Anthropic 查询 5h、周及模型额度，并缓存 5 分钟。登录 Token 只在内存中使用，不写入 Tokei 文件。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)

        }
        .onChange(of: activityStatisticsEnabled) { _ in
            ActivityReporter.shared.preferencesChanged()
        }
        .onChange(of: claudeCLIQuotaEnabled) { _ in
            store.refresh()
        }
    }

    static func syncAntigravityQuotaConfigOnLaunch() {
        let enabled = UserDefaults.standard.object(forKey: "showGemini") as? Bool ?? true
        SyncManager.setAntigravityQuotaEnabled(enabled)
    }

    var settingsPricingSection: some View {
        settingsSection("dollarsign.circle", L("价格表")) {
            HStack(spacing: 8) {
                settingsActionButton(icon: "arrow.down.circle", title: L("全量更新")) {
                    runPriceUpdate("--update-prices", L("全量更新中…"))
                }
                .disabled(priceUpdating)

                settingsActionButton(icon: "magnifyingglass.circle", title: L("查漏补缺")) {
                    runPriceUpdate("--update-unknown", L("查漏补缺中…"))
                }
                .disabled(priceUpdating)

                if priceUpdating { ProgressView().controlSize(.mini) }
            }

            if !priceResult.isEmpty && !priceUpdating {
                Text(priceResult)
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
                    .lineLimit(2)
                    .onTapGesture { priceResult = "" }
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                            priceResult = ""
                        }
                    }
            }
        }
    }

    var settingsDiagnosticsSection: some View {
        settingsSection("stethoscope", L("诊断")) {
            HStack(spacing: 8) {
                settingsActionButton(
                    icon: debugOutput.isEmpty || debugRunning ? "ladybug" : "chevron.up.circle",
                    title: debugButtonTitle
                ) {
                    toggleDiagnostics()
                }
                .disabled(debugRunning)

                if debugRunning { ProgressView().controlSize(.mini) }

                Spacer()

                if !debugOutput.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(debugOutput, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: Theme.fontSize(10)))
                            .foregroundStyle(Theme.tTertiary)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .tip(L("复制诊断"))
                }
            }

            if !debugOutput.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { debugExpanded.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: debugExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: Theme.fontSize(8), weight: .semibold))
                            Text(debugSummary)
                                .font(.system(size: Theme.fontSize(9), design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                        }
                        .foregroundStyle(Theme.tSecondary)
                    }
                    .buttonStyle(.plain)

                    if debugExpanded {
                        Text(debugOutput)
                            .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                            .foregroundStyle(Theme.tSecondary)
                            .lineLimit(16)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.05)))
            }
        }
    }

    var settingsReminderSection: some View {
        settingsSection("figure.walk.circle", L("久坐提醒")) {
            settingsToggleRow(L("启用"), isOn: $sitReminderOn)
                .onChange(of: sitReminderOn) { _ in store.sitReminder.updateRunning() }

            if sitReminderOn {
                HStack {
                    Text(L("间隔")).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
                    Spacer()
                    Picker("", selection: $sitReminderInterval) {
                        Text("45m").tag(45); Text("60m").tag(60); Text("90m").tag(90)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 130)
                    .controlSize(.mini)
                    .onChange(of: sitReminderInterval) { _ in store.sitReminder.updateRunning() }
                }

                settingsActionButton(icon: "bell.badge", title: L("测试提醒")) {
                    store.sitReminder.testPing()
                }

                Text(L("基于系统空闲判断连续用机时长,看视频或开会不操作会被当作离开。"))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var settingsSyncSection: some View {
        settingsSection("arrow.triangle.2.circlepath", L("多设备同步")) {
            settingsToggleRow(L("启用"), isOn: $store.syncEnabled)
                .onChange(of: store.syncEnabled) { on in
                    if on {
                        if setupSync() {
                            store.refresh()
                            if autoSync {
                                store.startAutoSync(minutes: syncInterval)
                            }
                        }
                    } else {
                        autoSync = false
                        if configuredDeviceID != nil { saveSync() }
                        store.stopAutoSync()
                        store.applyDisplayMode()
                    }
                }

            if store.syncEnabled {
                settingsValueRow(L("设备名")) {
                    TextField("hostname", text: $deviceName)
                        .font(.system(size: Theme.fontSize(10), design: .monospaced))
                        .textFieldStyle(.plain)
                        .frame(width: 110)
                        .multilineTextAlignment(.trailing)
                        .disabled(store.syncing || configuredDeviceID != nil)
                        .onChange(of: deviceName) { value in
                            if let configuredDeviceID, value != configuredDeviceID {
                                deviceName = configuredDeviceID
                            }
                        }
                        .onSubmit {
                            if saveSync() {
                                store.refresh()
                                if autoSync {
                                    store.startAutoSync(minutes: syncInterval)
                                }
                            }
                        }
                }

                settingsValueRow(L("目录")) {
                    Text(syncDir.isEmpty ? L("未设置") : (syncDir as NSString).lastPathComponent)
                        .font(.system(size: Theme.fontSize(10), design: .monospaced))
                        .foregroundStyle(syncDir.isEmpty ? Theme.tTertiary : Theme.tSecondary)
                        .lineLimit(1)
                    Button(L("选择")) { pickSyncDir() }
                        .font(.system(size: Theme.fontSize(10)))
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.claude)
                        .disabled(store.syncing)
                }

                HStack(spacing: 6) {
                    settingsActionButton(
                        icon: "arrow.triangle.2.circlepath",
                        title: store.syncing ? L("同步中") : L("同步"),
                        width: 86
                    ) {
                        if saveSync() { store.doSync() }
                    }
                    .disabled(store.syncing || syncDir.isEmpty)

                    Spacer(minLength: 6)
                    Text(L("自动"))
                        .font(.system(size: Theme.fontSize(10)))
                        .foregroundStyle(Theme.tTertiary)
                        .fixedSize(horizontal: true, vertical: false)
                    Toggle("", isOn: $autoSync)
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                        .disabled(store.syncing)
                        .onChange(of: autoSync) { on in
                            saveSync()
                            if on { store.startAutoSync(minutes: syncInterval) }
                            else { store.stopAutoSync() }
                        }
                    if autoSync {
                        Picker("", selection: $syncInterval) {
                            ForEach(SyncManager.supportedSyncIntervals, id: \.self) { minutes in
                                Text("\(minutes)m").tag(minutes)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 104)
                        .controlSize(.mini)
                        .disabled(store.syncing)
                        .onChange(of: syncInterval) { v in
                            saveSync()
                            if autoSync { store.startAutoSync(minutes: v) }
                        }
                    }
                }

                if !store.syncStatus.isEmpty {
                    HStack(spacing: 4) {
                        Spacer()
                        Image(systemName: store.syncSucceeded == false
                              ? "exclamationmark.circle.fill"
                              : (store.syncSucceeded == true ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath"))
                        Text(store.syncStatus)
                    }
                    .font(.system(size: Theme.fontSize(8.5), weight: .medium))
                    .foregroundStyle(store.syncSucceeded == false ? Theme.claude : Theme.opencode)
                    .help(store.syncDetail)
                }

                if !store.peerLoadIssues.isEmpty {
                    HStack(spacing: 4) {
                        Spacer()
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(L("有 %@ 个设备快照读取异常", store.peerLoadIssues.count))
                    }
                    .font(.system(size: Theme.fontSize(8.5), weight: .medium))
                    .foregroundStyle(Theme.claude)
                    .help(store.peerLoadIssues.map(\.summary).joined(separator: "\n"))
                }

                deviceStatusBlock

                if store.syncEnabled {
                    let dataRepo = cachedRemoteUrl
                    let hasRemote = !dataRepo.isEmpty && dataRepo != L("<未配置 git remote>")
                        && (dataRepo.hasPrefix("http") || dataRepo.hasPrefix("git@") || dataRepo.hasPrefix("ssh://"))
                    Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle")
                                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                                .foregroundStyle(Theme.opencode)
                            Text(L("添加设备"))
                                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                                .foregroundStyle(Theme.tSecondary)
                        }

                        if syncDir.isEmpty {
                            Text(L("请先点击「选择」设置同步目录(需为 Git 仓库)"))
                                .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                            copyBlock(L("读取 %@ 并帮我创建 Tokei 私有数据仓库,配置多设备同步", Self.skillPath))
                        } else if hasRemote {
                            Text(L("另一台 Mac")).font(.system(size: Theme.fontSize(9), weight: .medium)).foregroundStyle(Theme.tSecondary)
                            Text(L("安装 Tokei.app 后选择同一个数据仓库"))
                                .font(.system(size: Theme.fontSize(8.5))).foregroundStyle(Theme.tTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                            Rectangle().fill(Color.primary.opacity(0.04)).frame(height: 1)
                            Text(L("远程 Linux")).font(.system(size: Theme.fontSize(9), weight: .medium)).foregroundStyle(Theme.tSecondary)
                            copyBlock(linuxSetupCommand(remote: dataRepo))
                        } else {
                            Text(L("数据目录未关联 Git 仓库"))
                                .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
                            copyBlock(L("读取 %@ 并帮我创建 Tokei 私有数据仓库,配置多设备同步", Self.skillPath))
                        }
                    }
                }
            }
        }
    }

    var settingsRemoteHintSection: some View {
        settingsSection("antenna.radiowaves.left.and.right", L("远程采集")) {
            Text(L("多台 Mac 或远程服务器的数据可通过私有 Git 仓库同步,每台设备独立采集、自动加和。"))
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)
            copyBlock(L("读取 %@ 帮我配置 Tokei 多设备同步", Self.skillPath))
        }
    }

    var deviceStatusBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: Theme.fontSize(8))).foregroundStyle(.green)
                Text(deviceName.isEmpty ? L("本机") : deviceName)
                    .font(.system(size: Theme.fontSize(10), weight: .medium)).foregroundStyle(Theme.tPrimary)
                Text(L("(本机)")).font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
            }
            if store.peers.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                        .font(.system(size: Theme.fontSize(8))).foregroundStyle(Theme.tTertiary)
                    Text(L("等待其他设备…"))
                        .font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
                }
            } else {
                ForEach(store.peers) { p in
                    HStack(spacing: 5) {
                        Image(systemName: "laptopcomputer")
                            .font(.system(size: Theme.fontSize(8))).foregroundStyle(Theme.codex)
                        Text(p.deviceId)
                            .font(.system(size: Theme.fontSize(10), weight: .medium)).foregroundStyle(Theme.tPrimary)
                        Spacer()
                        Text(Fmt.reset(Int(p.lastSync.timeIntervalSince1970)))
                            .font(.system(size: Theme.fontSize(9), design: .monospaced)).foregroundStyle(Theme.tTertiary)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.primary.opacity(0.04)))
    }

    var settingsHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Theme.claude.opacity(0.16))
                Image(systemName: "gearshape.fill")
                    .font(.system(size: Theme.fontSize(13), weight: .semibold))
                    .foregroundStyle(Theme.claude)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L("设置"))
                        .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.tPrimary)
                    Text("\(Updater.releaseTag) · \(Self.buildVersion)")
                        .font(.system(size: Theme.fontSize(9), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                    headerUpdateControl
                }
                Text(L("显示、同步和诊断"))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            Spacer()
            Button {
                NSWorkspace.shared.open(URL(string: "https://github.com/cclank/tokei")!)
            } label: {
                GitHubIcon(size: 13)
                    .foregroundStyle(Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .tip("GitHub")
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { mode = .cards }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: Theme.fontSize(10), weight: .bold))
                    .foregroundStyle(Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .tip(L("关闭设置"))
        }
        .padding(.bottom, 2)
    }

    /// 版本号旁边的「检查更新」：检查、升级、下载进度都在这一个按钮上，不用翻到页面底部。
    /// 本地验证版不会自动检查，但用户手动点了照样查、照样能升级。
    @ViewBuilder
    private var headerUpdateControl: some View {
        let font = Font.system(size: Theme.fontSize(9), weight: .semibold)
        switch updater.state {
        case .idle:
            headerUpdateButton(L("检查更新"), icon: "arrow.triangle.2.circlepath", tint: Theme.tSecondary) {
                updater.checkForUpdate(userInitiated: true)
            }
            .tip(Updater.isLocalBuild ? L("本地验证版不自动检查，可手动检查") : L("启动时自动检查，也可在这里手动检查"))
        case .checking:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(L("正在检查"))
            }
            .font(font)
            .foregroundStyle(Theme.tTertiary)
        case .upToDate:
            Label(L("已是最新版本"), systemImage: "checkmark.circle.fill")
                .font(font)
                .foregroundStyle(.green)
        case .available(let tag, _, _):
            headerUpdateButton(L("升级到 %@", tag), icon: "arrow.down.circle.fill", tint: .cyan) {
                updater.performUpdate()
            }
        case .downloading(let progress):
            Text(L("下载中 %@%%", Int(progress * 100)))
                .font(.system(size: Theme.fontSize(9), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tSecondary)
        case .installing:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(L("正在安装"))
            }
            .font(font)
            .foregroundStyle(Theme.tSecondary)
        case .failed(let message):
            headerUpdateButton(L("重试"), icon: "exclamationmark.triangle.fill", tint: .orange) {
                updater.checkForUpdate(userInitiated: true)
            }
            .tip(message)
        }
    }

    private func headerUpdateButton(_ title: String, icon: String, tint: Color,
                                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: Theme.fontSize(8), weight: .bold))
                Text(title)
                    .font(.system(size: Theme.fontSize(9), weight: .semibold))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    func settingsSection<C: View>(_ icon: String, _ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: Theme.fontSize(10), weight: .bold))
                    .foregroundStyle(Theme.claude.opacity(0.95))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Theme.claude.opacity(0.10)))
                Text(title)
                    .font(.system(size: Theme.fontSize(12), weight: .semibold))
                    .foregroundStyle(Theme.tSecondary)
            }
            VStack(spacing: 6) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.black.opacity(0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.7)
                )
        )
    }

    func settingsActionButton(
        icon: String,
        title: String,
        width: CGFloat? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: Theme.fontSize(9)))
                Text(title).font(.system(size: Theme.fontSize(10), weight: .medium))
            }
            .foregroundStyle(Theme.tPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(width: width)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    func settingsToggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(.system(size: Theme.fontSize(11))).foregroundStyle(Theme.tPrimary)
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.primary.opacity(0.04)))
    }

    func settingsValueRow<C: View>(_ title: String, @ViewBuilder value: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
            Spacer()
            value()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    func menuBarStyleTile(_ style: MenuBarStyle) -> some View {
        let selected = style == (MenuBarStyle(rawValue: menuBarStyle) ?? .system)
        return Button {
            menuBarStyle = style.rawValue
        } label: {
            VStack(spacing: 4) {
                Image(nsImage: MenuBarTitleRenderer.render(
                    style: style,
                    density: MenuBarDensity(rawValue: menuBarDensity) ?? .full,
                    keepAwake: store.keepAwake.active,
                    metrics: AppDelegate.menuBarMetrics(store: store, detail: cycleDetail.payload)
                ))
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                Text(style.label)
                    .font(.system(size: Theme.fontSize(9), weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.tPrimary : Theme.tSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.2)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func settingsFittingPicker<C: View>(_ title: String, selection: Binding<String>,
                                        @ViewBuilder options: () -> C) -> some View {
        let options = options()
        return ViewThatFits(in: .horizontal) {
            MeasuredAtWidth(width: settingsMenuPickerWidth) {
                Picker(title, selection: selection) { options }
                    .pickerStyle(.segmented)
            }
            Picker(title, selection: selection) { options }
                .pickerStyle(.menu)
                .fixedSize()
        }
        .labelsHidden()
        .controlSize(.mini)
        .frame(width: settingsMenuPickerWidth)
    }

    func settingsStackedValue<C: View>(_ title: String, @ViewBuilder value: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: Theme.fontSize(10)))
                .foregroundStyle(Theme.tTertiary)
            value()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    static func validSyncDeviceID(_ value: String) -> String? {
        let normalized = SyncManager.normalizedDeviceID(value)
        guard !normalized.isEmpty,
              normalized != ".",
              normalized != "..",
              normalized.count <= 128,
              !normalized.unicodeScalars.contains(where: {
                  $0.value < 32 || $0.value == 47 || $0.value == 92 || $0.value == 0
              }) else {
            return nil
        }
        return normalized
    }

    @discardableResult
    func setupSync() -> Bool {
        if let cfg = SyncManager.loadConfig(),
           let persistedID = Self.validSyncDeviceID(cfg.device_id) {
            configuredDeviceID = persistedID
            deviceName = persistedID
            store.syncManager.config = cfg
            return saveSync()
        }
        if deviceName.isEmpty {
            var buf = [CChar](repeating: 0, count: 256)
            gethostname(&buf, buf.count)
            let raw = String(cString: buf)
            deviceName = raw.components(separatedBy: ".").first ?? "mac"
        }
        return false
    }

    @discardableResult
    func saveSync() -> Bool {
        let priorLockedID = configuredDeviceID
        let persistedID = SyncManager.loadConfig().flatMap {
            Self.validSyncDeviceID($0.device_id)
        }
        if let persistedID {
            configuredDeviceID = persistedID
            deviceName = persistedID
        }
        guard let effectiveDeviceID = persistedID
                ?? priorLockedID
                ?? Self.validSyncDeviceID(deviceName) else {
            if let priorLockedID { deviceName = priorLockedID }
            store.syncSucceeded = false
            store.syncStatus = L("设备名不合法")
            store.syncDetail = L("设备名不能为空，且不能包含斜杠或控制字符")
            return false
        }
        let interval = SyncManager.normalizedSyncInterval(syncInterval)
        syncInterval = interval
        let cfg = SyncConfig(device_id: effectiveDeviceID, sync_dir: syncDir,
                             auto_sync: autoSync, sync_interval: interval)
        if store.syncManager.saveConfig(cfg) {
            configuredDeviceID = effectiveDeviceID
            deviceName = effectiveDeviceID
            return true
        } else {
            let fallbackID = SyncManager.loadConfig().flatMap {
                Self.validSyncDeviceID($0.device_id)
            } ?? persistedID ?? priorLockedID
            if let fallbackID {
                configuredDeviceID = fallbackID
                deviceName = fallbackID
            }
            store.syncSucceeded = false
            store.syncStatus = L("同步配置保存失败")
            store.syncDetail = SyncManager.configPath.path
            return false
        }
    }

    func runPriceUpdate(_ flag: String, _ msg: String) {
        priceUpdating = true
        priceResult = msg
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["python3", DataLoader.scriptPath, flag]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            try? proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let output = String(data: data, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                priceUpdating = false
                if flag == "--update-unknown",
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let count = json["count"] as? Int {
                    priceResult = count > 0 ? L("补全 %@ 个模型", count) : L("所有模型已匹配 ✓")
                } else {
                    // The collector reports in Chinese, one sentence per line.
                    priceResult = L10n.dataLines(output)
                }
                store.refresh()
            }
        }
    }

    private var debugButtonTitle: String {
        if debugRunning { return L("检查中…") }
        return debugOutput.isEmpty ? L("运行诊断") : L("收起诊断")
    }

    func toggleDiagnostics() {
        if !debugRunning && !debugOutput.isEmpty {
            withAnimation(.easeInOut(duration: 0.18)) {
                debugOutput = ""
                debugExpanded = false
            }
            return
        }
        runDiagnostics()
    }

    func runDiagnostics() {
        debugRunning = true
        debugOutput = "running..."
        debugExpanded = false
        DispatchQueue.global(qos: .utility).async {
            let result = DataLoader.runScriptRaw(args: ["--json"], timeout: 8)
            let report = Self.formatDiagnostics(result)
            DispatchQueue.main.async {
                debugRunning = false
                debugOutput = report
            }
        }
    }

    static func formatDiagnostics(_ result: DataLoader.ScriptResult) -> String {
        let fm = FileManager.default
        let script = DataLoader.scriptPath
        let exists = fm.fileExists(atPath: script)
        let size = ((try? fm.attributesOfItem(atPath: script)[.size] as? NSNumber)?.intValue) ?? 0
        var lines = [
            "script: \(script)",
            "exists: \(exists) size: \(size)B",
            String(format: "exit: %d timeout: %@ elapsed: %.2fs",
                   result.exitCode, result.timedOut ? "yes" : "no", result.elapsed),
            "stdout: \(result.stdout.count)B stderr: \(result.stderr.count)B",
        ]

        if let data = result.stdout.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let tools = ["claude", "codex", "gemini", "antigravity", "zcode", "pi",
                             "deepseek_harness", "opencode"]
                .filter { json[$0] != nil }
                .joined(separator: ",")
            lines.append("json: ok tools: \(tools)")
            if let pricing = json["_pricing"] as? [String: Any] {
                lines.append("pricing: \(pricing["count"] ?? "?") \(pricing["updated_at"] ?? "")")
            }
            if let errors = json["_errors"] as? [String: Any], !errors.isEmpty {
                lines.append("errors:")
                for key in errors.keys.sorted() {
                    lines.append("- \(key): \(errors[key] ?? "")")
                }
            } else {
                lines.append("errors: none")
            }
        } else if !result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("json: invalid")
            lines.append(result.stdout.prefix(600).description)
        }

        if !result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("stderr:")
            lines.append(result.stderr.prefix(600).description)
        }
        return lines.joined(separator: "\n")
    }

    static var buildVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "TokeiBuildDate") as? String ?? L("未打包")
    }

    static var skillPath: String {
        return "https://raw.githubusercontent.com/cclank/tokei/main/skills/tokei-setup.md"
    }

    static func gitRemoteUrl(_ dir: String) -> String {
        let expanded = (dir as NSString).expandingTildeInPath
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", expanded, "remote", "get-url", "origin"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        try? proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let url = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return url.isEmpty ? L("<未配置 git remote>") : url
    }

    func linuxSetupCommand(remote: String) -> String {
        let quotedRemote = ShellEscaping.singleQuoted(remote)
        return """
        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
          GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE \
          GIT_PREFIX GIT_EXEC_PATH GIT_SHALLOW_FILE GIT_GRAFT_FILE \
          GIT_QUARANTINE_PATH GIT_CEILING_DIRECTORIES \
          GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_CONFIG GIT_CONFIG_COUNT \
          GIT_CONFIG_PARAMETERS GIT_CONFIG_SYSTEM GIT_CONFIG_GLOBAL \
          GIT_CONFIG_NOSYSTEM GIT_ASKPASS SSH_ASKPASS
        export GIT_NO_REPLACE_OBJECTS=1
        mkdir -p ~/.tokei
        if [ ! -d ~/.tokei/sync/.git ]; then
          /usr/bin/git -c core.hooksPath=/dev/null -c commit.gpgSign=false \
            -c core.fsmonitor=false \
            clone \(quotedRemote) ~/.tokei/sync
        fi
        curl -fsSL https://dl.lanshuagent.com/tokei/usage.30s.py -o ~/.tokei/usage.30s.py
        cat > ~/.tokei/config.json <<JSON
        {"sync_dir":"~/.tokei/sync","device_id":"$(hostname -s)","auto_sync":true,"sync_interval":30}
        JSON
        cat > ~/.tokei/tokei-sync.sh <<'SH'
        #!/bin/sh
        set -u

        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
          GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE \
          GIT_PREFIX GIT_EXEC_PATH GIT_SHALLOW_FILE GIT_GRAFT_FILE \
          GIT_QUARANTINE_PATH GIT_CEILING_DIRECTORIES \
          GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_CONFIG GIT_CONFIG_COUNT \
          GIT_CONFIG_PARAMETERS GIT_CONFIG_SYSTEM GIT_CONFIG_GLOBAL \
          GIT_CONFIG_NOSYSTEM GIT_ASKPASS SSH_ASKPASS
        export GIT_NO_REPLACE_OBJECTS=1

        fail() {
          code="$1"
          shift
          printf 'Tokei sync error: %s\n' "$*" >&2
          exit "$code"
        }

        sync_git() {
          /usr/bin/git -c core.hooksPath=/dev/null -c commit.gpgSign=false \
            -c core.fsmonitor=false -c rebase.updateRefs=false \
            -c rebase.autoStash=false -c push.gpgSign=false \
            -c push.followTags=false -c remote.origin.mirror=false "$@"
        }

        # fcntl 锁由父 Python 进程持有，覆盖预检、快照、提交、rebase 和 push。
        if [ "${1:-}" != "__tokei_locked__" ]; then
          exec python3 - "$0" <<'PY'
        import errno
        import fcntl
        import json
        import os
        import signal
        import subprocess
        import sys
        import time

        script = os.path.realpath(sys.argv[1])
        config_path = os.path.expanduser("~/.tokei/config.json")
        try:
            blocked_environment = {
                "GIT_DIR",
                "GIT_WORK_TREE",
                "GIT_COMMON_DIR",
                "GIT_INDEX_FILE",
                "GIT_OBJECT_DIRECTORY",
                "GIT_ALTERNATE_OBJECT_DIRECTORIES",
                "GIT_NAMESPACE",
                "GIT_PREFIX",
                "GIT_EXEC_PATH",
                "GIT_SHALLOW_FILE",
                "GIT_GRAFT_FILE",
                "GIT_QUARANTINE_PATH",
                "GIT_CEILING_DIRECTORIES",
                "GIT_DISCOVERY_ACROSS_FILESYSTEM",
                "GIT_ASKPASS",
                "SSH_ASKPASS",
                "ENV",
                "BASH_ENV",
            }
            child_env = {
                key: value
                for key, value in os.environ.items()
                if key not in blocked_environment and not key.startswith("GIT_CONFIG")
            }
            child_env["GIT_NO_REPLACE_OBJECTS"] = "1"
            child_env["GIT_SSH_VARIANT"] = "ssh"
            child_env["GIT_ASKPASS"] = "/usr/bin/false"
            child_env["SSH_ASKPASS"] = "/usr/bin/false"
            child_env["GCM_INTERACTIVE"] = "Never"
            child_env["GIT_TERMINAL_PROMPT"] = "0"
            child_env["SSH_ASKPASS_REQUIRE"] = "never"
            with open(config_path, encoding="utf-8") as handle:
                config = json.load(handle)
            device_id = config.get("device_id", "")
            if not isinstance(device_id, str):
                raise ValueError("device_id must be a string")
            device_id = device_id.strip()
            if (not device_id or device_id in (".", "..") or len(device_id) > 128
                    or any(ord(ch) < 32 or ord(ch) in (47, 92) for ch in device_id)):
                raise ValueError("invalid device_id")
            sync_dir = config.get("sync_dir", "") or "~/.tokei/sync"
            if not isinstance(sync_dir, str):
                raise ValueError("sync_dir must be a string")
            repo = os.path.realpath(os.path.expanduser(sync_dir))
            git_dir = subprocess.check_output(
                ["/usr/bin/git", "-c", "core.hooksPath=/dev/null",
                 "-c", "commit.gpgSign=false", "-c", "core.fsmonitor=false",
                 "-C", repo, "rev-parse", "--absolute-git-dir"],
                universal_newlines=True,
                stderr=subprocess.DEVNULL,
                env=child_env,
            ).strip()
            lock_path = os.path.join(git_dir, "tokei-sync.lock")
            lock_flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0)
            lock_fd = os.open(lock_path, lock_flags, 0o600)
            try:
                fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError as error:
                if error.errno in (errno.EACCES, errno.EAGAIN):
                    print("Tokei sync error: 另一同步任务正在运行", file=sys.stderr)
                    sys.exit(75)
                raise
            os.set_inheritable(lock_fd, True)
            process = None

            def process_group_exists():
                if process is None:
                    return False
                try:
                    os.killpg(process.pid, 0)
                except ProcessLookupError:
                    return False
                except PermissionError:
                    return True
                return True

            def stop_process_group():
                if process is None:
                    return
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline:
                    process.poll()
                    if not process_group_exists():
                        break
                    time.sleep(0.05)
                if process_group_exists():
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline:
                    process.poll()
                    if not process_group_exists():
                        break
                    time.sleep(0.05)
                if process.poll() is None:
                    try:
                        process.wait(timeout=1)
                    except subprocess.TimeoutExpired:
                        pass

            def handle_signal(signum, _frame):
                print("Tokei sync error: supervisor received signal {}".format(signum),
                      file=sys.stderr)
                stop_process_group()
                sys.exit(124)

            signal.signal(signal.SIGTERM, handle_signal)
            signal.signal(signal.SIGINT, handle_signal)
            process = subprocess.Popen(
                ["/bin/sh", script, "__tokei_locked__", str(lock_fd),
                 repo, lock_path, device_id],
                pass_fds=(lock_fd,),
                start_new_session=True,
                env=child_env,
            )
            try:
                return_code = process.wait(timeout=240)
            except subprocess.TimeoutExpired:
                print("Tokei sync error: 同步事务超过 240 秒，已终止进程组",
                      file=sys.stderr)
                stop_process_group()
                sys.exit(124)
            sys.exit(return_code)
        except (OSError, ValueError, json.JSONDecodeError,
                subprocess.CalledProcessError) as error:
            print("Tokei sync error: 同步配置或仓库不可用: {}".format(error),
                  file=sys.stderr)
            sys.exit(20)
        PY
        fi

        [ "$#" -eq 5 ] || fail 75 "同步锁参数不完整"
        lock_fd="$2"
        repo="$3"
        lock_path="$4"
        device_id="$5"

        # 拒绝绕过锁直接进入事务，并确认继承的描述符指向当前仓库锁文件。
        python3 - "$lock_fd" "$lock_path" <<'PY' \
          || fail 75 "无法确认同步锁"
        import fcntl
        import os
        import sys

        try:
            descriptor = int(sys.argv[1])
            expected = os.stat(sys.argv[2])
            actual = os.fstat(descriptor)
            if (expected.st_dev, expected.st_ino) != (actual.st_dev, actual.st_ino):
                raise OSError("lock descriptor mismatch")
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except (OSError, ValueError):
            sys.exit(1)
        PY

        export GIT_TERMINAL_PROMPT=0
        export GIT_EDITOR=true
        export GIT_SEQUENCE_EDITOR=true
        export GIT_SSH_COMMAND='/usr/bin/ssh -o BatchMode=yes -o ConnectTimeout=15 -o ConnectionAttempts=2 -o ServerAliveInterval=15 -o ServerAliveCountMax=2'
        export GIT_SSH_VARIANT=ssh
        export GIT_ASKPASS=/usr/bin/false
        export SSH_ASKPASS=/usr/bin/false
        export GCM_INTERACTIVE=Never
        export SSH_ASKPASS_REQUIRE=never
        cd "$repo" || fail 20 "无法进入同步目录"

        git_dir=$(sync_git rev-parse --absolute-git-dir 2>/dev/null) \
          || fail 20 "同步目录不是有效的 Git 仓库"
        declared_root=$(sync_git rev-parse --show-toplevel 2>/dev/null) \
          || fail 20 "无法读取同步仓库工作树"
        declared_root=$(cd -- "$declared_root" 2>/dev/null && /bin/pwd -P) \
          || fail 20 "无法解析同步仓库工作树"
        current_root=$(/bin/pwd -P)
        [ "$declared_root" = "$current_root" ] \
          || fail 20 "同步仓库 core.worktree 指向其他目录，已停止"
        [ "$git_dir/tokei-sync.lock" = "$lock_path" ] \
          || fail 75 "同步仓库与锁文件不匹配"
        marker="$git_dir/tokei-sync-rebase"
        rebase_merge="$git_dir/rebase-merge"
        rebase_apply="$git_dir/rebase-apply"
        device_pathspec=":(icase,literal)$device_id.json"
        exclude_pathspec=":(exclude,icase,literal)$device_id.json"
        peer_json_pathspec=":(top,glob)*.json"

        validate_marker() {
          [ -f "$marker" ] || return 1
          [ "$(sed -n '1p' "$marker" 2>/dev/null)" = "tokei-sync-rebase-v2" ] \
            || return 1
          [ "$(sed -n '2p' "$marker" 2>/dev/null)" = "refs/heads/main" ] \
            || return 1
          [ "$(sed -n '4p' "$marker" 2>/dev/null)" = "origin/main" ] \
            || return 1
          marker_onto=$(sed -n '5p' "$marker" 2>/dev/null)
          [ -n "$marker_onto" ] || return 1
          resolved_onto=$(sync_git rev-parse --verify "$marker_onto^{commit}" 2>/dev/null) \
            || return 1
          [ "$resolved_onto" = "$marker_onto" ] || return 1
        }

        if [ -d "$rebase_merge" ] || [ -d "$rebase_apply" ]; then
          if [ -d "$rebase_merge" ] && [ ! -d "$rebase_apply" ] \
            && validate_marker; then
            expected_head=$(sed -n '3p' "$marker")
            expected_onto=$(sed -n '5p' "$marker")
            actual_head=$(cat "$rebase_merge/orig-head" 2>/dev/null || true)
            actual_branch=$(cat "$rebase_merge/head-name" 2>/dev/null || true)
            actual_onto=$(cat "$rebase_merge/onto" 2>/dev/null || true)
            if [ "$actual_head" = "$expected_head" ] \
              && [ "$actual_branch" = "refs/heads/main" ] \
              && [ "$actual_onto" = "$expected_onto" ]; then
              fail 21 "检测到 Tokei 上次遗留的 rebase，现场已保留，请人工确认"
            fi
          fi
          fail 21 "检测到未完成或无法确认归属的 rebase，现场已保留"
        elif [ -f "$marker" ]; then
          validate_marker || fail 21 "发现格式异常的 Tokei rebase 标记，现场已保留"
          fail 21 "发现 Tokei 遗留的 rebase 标记，现场已保留，请人工确认"
        fi

        for operation in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_START; do
          operation_path=$(sync_git rev-parse --git-path "$operation")
          [ ! -e "$operation_path" ] \
            || fail 21 "检测到未完成的 $operation，已停止且未改动仓库"
        done
        sequencer_path=$(sync_git rev-parse --git-path sequencer)
        [ ! -d "$sequencer_path" ] \
          || fail 21 "检测到未完成的 Git sequencer 操作，已停止且未改动仓库"
        unmerged_state=$(sync_git ls-files -u) || fail 21 "无法检查索引冲突状态"
        [ -z "$unmerged_state" ] \
          || fail 21 "索引包含未解决冲突，已停止且未改动仓库"

        branch=$(sync_git symbolic-ref --quiet --short HEAD 2>/dev/null) \
          || fail 22 "同步仓库处于 detached HEAD，已停止"
        [ "$branch" = "main" ] \
          || fail 22 "同步仓库必须位于 main 分支，当前为 $branch"

        sync_git remote get-url origin >/dev/null 2>&1 \
          || fail 20 "同步仓库缺少 origin 远端"
        sync_git fetch origin main || fail 25 "拉取 origin/main 失败"
        sync_git show-ref --verify --quiet refs/remotes/origin/main \
          || fail 25 "origin/main 不存在"
        tracked_peer_files=$(sync_git ls-files --cached -- \
          "$peer_json_pathspec" "$exclude_pathspec") \
          || fail 23 "无法枚举其他设备快照"
        if [ -n "$tracked_peer_files" ]; then
          sync_git restore --source=HEAD --staged --worktree -- \
            "$peer_json_pathspec" "$exclude_pathspec" \
            || fail 23 "无法恢复其他设备快照"
        fi
        other_changes=$(sync_git status --porcelain=v1 --untracked-files=all \
          -- . "$exclude_pathspec") \
          || fail 23 "无法检查同步仓库工作区状态"
        [ -z "$other_changes" ] \
          || fail 23 "同步仓库包含本机快照以外的未提交改动"

        ensure_local_commits_only_device() {
          audit_base=$(sync_git rev-parse --verify "$1^{commit}") \
            || fail 23 "无法固定待审计基线"
          audit_target=$(sync_git rev-parse --verify "$2^{commit}") \
            || fail 23 "无法固定待审计提交"
          audit_commits=$(sync_git rev-list --reverse "$audit_base..$audit_target") \
            || fail 23 "无法列出本地待推送提交"
          for audit_commit in $audit_commits; do
            audit_parent_line=$(sync_git rev-list --parents -n 1 "$audit_commit") \
              || fail 23 "无法读取待推送提交的父提交"
            set -- $audit_parent_line
            [ "$#" -eq 2 ] \
              || fail 23 "本地待推送历史包含 merge 或 root 提交"
            audit_parent="$2"

            if sync_git diff-tree --quiet --no-renames "$audit_parent" "$audit_commit" --; then
              fail 23 "本地待推送历史包含空提交"
            else
              audit_status="$?"
              [ "$audit_status" -eq 1 ] \
                || fail 23 "无法审计待推送提交内容"
            fi

            if sync_git diff-tree --quiet --no-renames "$audit_parent" "$audit_commit" \
              -- "$device_pathspec"; then
              fail 23 "待推送提交没有修改本机设备快照"
            else
              audit_status="$?"
              [ "$audit_status" -eq 1 ] \
                || fail 23 "无法审计本机设备快照提交"
            fi

            if sync_git diff-tree --quiet --no-renames "$audit_parent" "$audit_commit" \
              -- . "$exclude_pathspec"; then
              :
            else
              audit_status="$?"
              [ "$audit_status" -ne 1 ] \
                || fail 23 "待推送提交触碰了其他设备或非快照文件"
              fail 23 "无法审计待推送提交的其他路径"
            fi
          done
        }

        pre_snapshot_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
          || fail 23 "无法固定快照前本地提交"
        pre_snapshot_base=$(sync_git rev-parse --verify "origin/main^{commit}") \
          || fail 23 "无法固定快照前远端提交"
        ensure_local_commits_only_device "$pre_snapshot_base" "$pre_snapshot_head"
        verified_pre_snapshot_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
          || fail 23 "无法复核快照前本地提交"
        [ "$verified_pre_snapshot_head" = "$pre_snapshot_head" ] \
          || fail 23 "快照前历史审计期间 HEAD 已被其他进程修改"
        python3 - "$HOME/.tokei/usage.30s.py" "$repo" "$device_id" <<'PY' \
          || fail 24 "生成本机数据快照失败"
        import importlib.util
        import sys

        script_path, sync_dir, device_id = sys.argv[1:]
        spec = importlib.util.spec_from_file_location("tokei_usage_sync", script_path)
        if spec is None or spec.loader is None:
            raise RuntimeError("无法加载 usage 脚本")
        module = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = module
        spec.loader.exec_module(module)
        module._load_tokei_config = lambda: {
            "sync_dir": sync_dir,
            "device_id": device_id,
        }
        writer = getattr(module, "write_sync_snapshot", None)
        if not callable(writer):
            raise RuntimeError("usage 脚本缺少 write_sync_snapshot")
        raise SystemExit(writer())
        PY

        matches=$(sync_git ls-files --cached --others --exclude-standard \
          -- "$device_pathspec") \
          || fail 24 "无法检查本机设备快照"
        match_count=$(printf '%s\n' "$matches" \
          | awk 'NF { count++ } END { print count + 0 }')
        [ "$match_count" -eq 1 ] \
          || fail 24 "本机设备快照缺失或存在大小写重名文件"

        other_changes=$(sync_git status --porcelain=v1 --untracked-files=all \
          -- . "$exclude_pathspec") \
          || fail 23 "无法检查生成快照后的工作区状态"
        [ -z "$other_changes" ] \
          || fail 23 "生成快照时检测到其他文件被修改"

        sync_git add -- "$device_pathspec" || fail 26 "暂存本机快照失败"
        if ! sync_git diff --cached --quiet -- "$device_pathspec"; then
          sync_git commit --only -m "tokei sync $device_id" -- "$device_pathspec" \
            || fail 26 "提交本机快照失败"
        fi
        post_commit_changes=$(sync_git status --porcelain=v1 --untracked-files=all) \
          || fail 26 "无法检查提交后的工作区状态"
        [ -z "$post_commit_changes" ] \
          || fail 26 "提交后同步仓库仍有未提交改动"
        post_commit_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
          || fail 23 "无法固定提交后的本地提交"
        post_commit_base=$(sync_git rev-parse --verify "origin/main^{commit}") \
          || fail 23 "无法固定提交后的审计基线"
        ensure_local_commits_only_device "$post_commit_base" "$post_commit_head"
        verified_post_commit_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
          || fail 23 "无法复核提交后的本地提交"
        [ "$verified_post_commit_head" = "$post_commit_head" ] \
          || fail 23 "提交后历史审计期间 HEAD 已被其他进程修改"

        write_marker() {
          marker_head="$1"
          marker_onto="$2"
          marker_tmp="$marker.tmp.$$"
          umask 077
          {
            printf 'tokei-sync-rebase-v2\n'
            printf 'refs/heads/main\n'
            printf '%s\n' "$marker_head"
            printf 'origin/main\n'
            printf '%s\n' "$marker_onto"
            printf 'pid=%s\n' "$$"
            date -u '+started_at=%Y-%m-%dT%H:%M:%SZ'
          } > "$marker_tmp" || fail 28 "无法写入 rebase 恢复标记"
          mv -f "$marker_tmp" "$marker" || fail 28 "无法保存 rebase 恢复标记"
        }

        rebase_onto_origin() {
          pre_rebase_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
            || fail 27 "无法读取 rebase 前提交"
          pre_rebase_onto=$(sync_git rev-parse --verify "origin/main^{commit}") \
            || fail 27 "无法读取 rebase 上游提交"
          ensure_local_commits_only_device "$pre_rebase_onto" "$pre_rebase_head"
          checked_rebase_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
            || fail 27 "无法复核 rebase 前提交"
          [ "$checked_rebase_head" = "$pre_rebase_head" ] \
            || fail 23 "rebase 前 HEAD 已被其他进程修改"
          if sync_git merge-base --is-ancestor "$pre_rebase_onto" "$pre_rebase_head"; then
            return 0
          fi
          write_marker "$pre_rebase_head" "$pre_rebase_onto"
          if sync_git rebase --merge "$pre_rebase_onto"; then
            rm -f "$marker"
            return 0
          fi
          if [ -d "$rebase_merge" ] || [ -d "$rebase_apply" ]; then
            fail 27 "rebase 未完成，现场与恢复标记已保留，请人工检查同步仓库"
          fi
          rm -f "$marker"
          fail 27 "本机快照无法安全 rebase 到 origin/main"
        }

        attempt=1
        while [ "$attempt" -le 3 ]; do
          rebase_onto_origin
          candidate_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
            || fail 23 "无法固定 push 候选提交"
          audit_base=$(sync_git rev-parse --verify "origin/main^{commit}") \
            || fail 23 "无法固定 push 审计基线"
          ensure_local_commits_only_device "$audit_base" "$candidate_head"
          push_changes=$(sync_git status --porcelain=v1 --untracked-files=all) \
            || fail 23 "无法检查 push 前的工作区状态"
          [ -z "$push_changes" ] \
            || fail 23 "push 前同步仓库出现未提交改动"
          push_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
            || fail 23 "无法复核 push 前 HEAD"
          [ "$push_head" = "$candidate_head" ] \
            || fail 23 "审计后 HEAD 已被其他进程修改"
          if sync_git push origin "$candidate_head:refs/heads/main"; then
            pushed_head=$(sync_git rev-parse --verify "HEAD^{commit}" 2>/dev/null || true)
            [ "$pushed_head" = "$candidate_head" ] \
              || fail 23 "push 期间 HEAD 已被其他进程修改"
            printf '多设备同步完成\n'
            exit 0
          fi

          sync_git fetch origin main || fail 25 "push 失败后重新拉取 origin/main 失败"
          retry_head=$(sync_git rev-parse --verify "HEAD^{commit}" 2>/dev/null || true)
          [ "$retry_head" = "$candidate_head" ] \
            || fail 23 "push 重试前 HEAD 已被其他进程修改"
          if sync_git merge-base --is-ancestor "$candidate_head" origin/main; then
            printf '远端已包含本机同步提交\n'
            exit 0
          fi
          if sync_git merge-base --is-ancestor origin/main "$candidate_head"; then
            fail 29 "远端没有竞争更新，push 仍失败，请检查认证或分支权限"
          fi
          [ "$attempt" -lt 3 ] || fail 29 "远端持续更新，三次同步重试均失败"
          /bin/sleep "$attempt"
          attempt=$((attempt + 1))
          printf '检测到其他设备同时更新，正在重试 %s/3\n' "$attempt"
        done

        fail 29 "push 失败"
        SH
        chmod +x ~/.tokei/tokei-sync.sh
        (crontab -l 2>/dev/null | grep -v 'tokei-sync.sh'; echo '*/30 * * * * ~/.tokei/tokei-sync.sh') | crontab -
        """
    }

    func copyBlock(_ text: String) -> some View {
        HStack(alignment: .top) {
            Text(text)
                .font(.system(size: Theme.fontSize(8), design: .monospaced))
                .foregroundStyle(Theme.tSecondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.primary.opacity(0.04)))
    }

    func pickSyncDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("选择同步目录")
        if panel.runModal() == .OK, let url = panel.url {
            syncDir = url.path
            saveSync()
        }
    }

    func settingsRow(_ name: String, tint: Color, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 6) {
            Circle().fill(tint.gradient).frame(width: 6, height: 6)
                .shadow(color: tint.opacity(0.4), radius: 2)
            Text(name)
                .font(.system(size: Theme.fontSize(11), weight: .medium))
                .foregroundStyle(Theme.tPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .allowsTightening(true)
                .layoutPriority(1)
            Spacer(minLength: 4)
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

struct GitHubIcon: View {
    var size: CGFloat = 16
    private static let icon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "github-mark", withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.isTemplate = true
        return img
    }()
    var body: some View {
        if let img = Self.icon {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "link")
                .font(.system(size: size * 0.7, weight: .bold))
        }
    }
}
