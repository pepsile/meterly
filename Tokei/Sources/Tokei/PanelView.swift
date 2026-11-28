import SwiftUI
import AppKit

struct PanelView: View {
    @ObservedObject var store: Store
    @ObservedObject var layout: PanelLayoutContext = PanelLayoutContext()
    @ObservedObject private var cycleDetail = QuotaDetailRepository.shared
    var scrollable = true
    /// 一次性量尺寸的 probe 从哪个页签画起；平时的面板总是从「今日」开始。
    static var initialRange: RangeKey = .today
    @State private var sel: RangeKey = PanelView.initialRange
    @State private var codexResetCardsOpen = false
    @State private var antigravityQuotasOpen = false
    @State private var idleToolsOpen = false
    // The sizing probe starts on the current page without changing the live view.
    static var initialMode: PanelMode = .cards
    @State private var mode: PanelMode = PanelView.initialMode
    @State private var trailProjects: [TrailProject]?
    enum PanelMode: String { case cards, quotaHistory, dashboard, projects, settings }
    private struct ToolCardItem: Identifiable {
        let id: String
        let name: String
        let tint: Color
        let usage: PanelUsageNumbers
        let models: [PanelModelRow]
        var hasQuota = false
        var logo: MenuBarProviderLogo? = nil
        var plan: String? = nil
        var active: Bool { usage.tokens > 0 || usage.sessions > 0 || hasQuota }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(MainPanelLayout.defaultsKey) private var mainPanelLayout = MainPanelLayout.double.rawValue
    var layoutOverride: MainPanelLayout? = nil

    private var cardLayout: MainPanelLayout {
        layoutOverride ?? MainPanelLayout(rawValue: mainPanelLayout) ?? .double
    }

    private var panelPrimary: Color { mode == .cards ? Theme.panelPrimary : Theme.tPrimary }
    private var panelSecondary: Color { mode == .cards ? Theme.panelSecondary : Theme.tSecondary }
    private var panelTertiary: Color { mode == .cards ? Theme.panelTertiary : Theme.tTertiary }

    @AppStorage("showClaude") private var showClaude = true
    @AppStorage("showCodex") private var showCodex = true
    @AppStorage("showGemini") private var showGemini = true
    @AppStorage("showZcode") private var showZcode = true
    @AppStorage("showPi") private var showPi = true
    @AppStorage("showDeepSeekHarness") private var showDeepSeekHarness = true
    @AppStorage("showOpenCode") private var showOpenCode = true
    @AppStorage("claudeCLIQuotaEnabled") private var claudeCLIQuotaEnabled = false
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
    private var legacyPageWidth: CGFloat { useWide ? 640 : Theme.panelWidth }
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

    private func pageWidth(for mode: PanelMode) -> CGFloat {
        switch mode {
        case .settings, .quotaHistory: return settingsPanelWidth
        case .cards: return cardLayout.width
        case .dashboard, .projects: return max(legacyPageWidth, 420)
        }
    }

    var body: some View {
        let w = pageWidth(for: mode)
        Group {
            if mode == .cards {
                cardsPage.frame(width: w)
                    .id(appLanguage)
            } else if scrollable {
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
            let useLight = mode == .cards && colorScheme == .light
            let tint = useLight ? AnyShapeStyle(Theme.mainPanelLightBackground) : AnyShapeStyle(Theme.bg)
            if scrollable {
                // Start at the native material so the arrow and the top edge share a surface.
                Rectangle().fill(tint)
                    .background {
                        if !useLight { VisualEffect() }
                    }
                    .mask(alignment: .top) {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: 24)
                            Color.black
                        }
                    }
            } else {
                Rectangle().fill(tint)
                    .background(Theme.mainPanelSurface(useLight ? .light : .dark))
            }
        }
        .onChange(of: mode) { next in
            layout.pageDidChange(next.rawValue, width: pageWidth(for: next))
        }
    }

    private var cardsPage: some View {
        VStack(spacing: 12) {
            VStack(spacing: 10) {
                header
                SegmentedTabs(sel: $sel)
            }
            if scrollable {
                ScrollView(.vertical) {
                    cardsContent
                }
            } else {
                cardsContent
            }
            cardsFooter
        }
        .padding(Theme.outerPad)
        .fixedSize(horizontal: false, vertical: !scrollable)
    }

    @ViewBuilder
    private var cardsContent: some View {
        if let usage = store.usage {
            let cards = toolCards(for: usage)
            let ordered = UsageCardOrdering.sorted(cards.filter(\.active)) { $0.usage.tokens }
            VStack(spacing: 10) {
                overviewCard(ordered)
                if !ordered.isEmpty {
                    EqualHeightGrid(columns: cardLayout.columns, hSpacing: 10, vSpacing: 10) {
                        ForEach(ordered) { item in
                            toolCard(item, usage: usage)
                        }
                    }
                }
                inactiveToolsLine(cards.filter { !$0.active }, usage: usage)
            }
        } else {
            HStack(spacing: 8) {
                Spacer()
                if let error = store.loadError {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.claude)
                    Text(error)
                        .font(.system(size: Theme.fontSize(12), weight: .medium))
                        .foregroundStyle(panelSecondary)
                } else {
                    ProgressView().controlSize(.small)
                }
                Spacer()
            }
            .frame(minHeight: 90)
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
                        Text("Meterly")
                            .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                            .tracking(0.5)
                            .lineLimit(1)
                        Text(L("AI 用量"))
                            .font(.system(size: Theme.fontSize(9)))
                            .foregroundStyle(panelTertiary)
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
                if mode == .cards { cardsDevicePicker } else { deviceScopePicker }
            }
            if mode != .cards {
                Text(store.lastUpdated)
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                    .foregroundStyle(panelTertiary)
            }
            Button {
                withAnimation(.easeInOut(duration: 0.35)) { mode = mode == .projects ? .cards : .projects }
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(mode == .projects ? Theme.claude : panelTertiary)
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
                    .foregroundStyle(mode == .quotaHistory ? Theme.claude : panelTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tip(L("额度曲线"))
            if mode != .cards {
                Button {
                    withAnimation(.easeInOut(duration: 0.35)) { mode = mode == .dashboard ? .cards : .dashboard }
                } label: {
                    Image(systemName: "chart.bar")
                        .font(.system(size: Theme.fontSize(11), weight: .medium))
                        .foregroundStyle(mode == .dashboard ? Theme.claude : panelTertiary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .tip(L("数据面板"))
            }
            Button {
                withAnimation(.easeInOut(duration: 0.35)) { mode = mode == .settings ? .cards : .settings }
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(mode == .settings ? Theme.claude : panelTertiary)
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

    private var cardsDevicePicker: some View {
        HStack(spacing: 2) {
            deviceScopeButton(true, title: L("全部"))
            deviceScopeButton(false, title: L("本机"))
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("数据范围"))
    }

    private func deviceScopeButton(_ all: Bool, title: String) -> some View {
        let selected = store.showAllDevices == all
        return Button {
            store.showAllDevices = all
            store.applyDisplayMode()
        } label: {
            Text(title)
                .font(.system(size: Theme.fontSize(10.5), weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(selected ? Color.primary.opacity(0.10) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func toolCards(for u: Usage) -> [ToolCardItem] {
        let claude = u.claude.ranges.get(sel)
        let codex = u.codex.ranges.get(sel)
        let reserve = u.codex.reserveRanges?.get(sel) ?? CodexRange()
        let geminiRange = u.gemini.ranges.get(sel)
        let codexHasQuota = u.codex.p5 != nil || u.codex.pw != nil ||
            u.codex.reserveQuota != nil || (u.codex.reset_cards?.count ?? 0) > 0
        let input = codex.in + reserve.in
        let cached = codex.cached + reserve.cached
        let codexHit = input + cached > 0 ? 100 * Double(cached) / Double(input + cached) : 0
        let codexTokens = UsageCardOrdering.tokens(for: "codex", usage: u, range: sel)

        var cards: [ToolCardItem] = []
        if showClaude {
            cards.append(ToolCardItem(id: "claude", name: "Claude Code", tint: Theme.claude,
                usage: PanelUsageNumbers(tokens: claude.tokens, sessions: claude.sessions,
                    hit: claude.hit, input: claude.in, output: claude.out, cacheRead: claude.cr, cacheWrite: claude.cw,
                    cost: nativeMoney(claude.cost), perf: claude.perf),
                models: claude.models.filter { $0.name != "合成" }.map { model in // l10n-ignore
                    PanelModelRow(id: model.id, name: model.name, cost: nativeMoney(model.cost), perf: claude.perf)
                },
                hasQuota: u.claude.q5 != nil || u.claude.q7 != nil || u.claude.qf != nil,
                logo: .claude))
        }
        if showCodex {
            cards.append(ToolCardItem(id: "codex", name: "Codex", tint: Theme.codex,
                usage: PanelUsageNumbers(tokens: codexTokens, sessions: codex.sessions + reserve.sessions,
                    hit: codexHit, input: input, output: codex.out + reserve.out, cacheRead: cached,
                    reasoning: codex.reason + reserve.reason, cost: nativeMoney(codex.cost + reserve.cost),
                    perf: PerfStat.merged(codex.perf, reserve.perf)),
                models: tokenModelRows(codex.models, perf: codex.perf),
                hasQuota: codexHasQuota, logo: .openAI, plan: u.codex.plan ?? u.codex.reserveQuota?.plan))
        }
        if showGemini {
            // Antigravity quota is account-wide. Keep it attached to the selected range's Gemini usage.
            cards.append(ToolCardItem(id: "gemini", name: "Gemini / Antigravity", tint: Theme.gemini,
                usage: PanelUsageNumbers(tokens: geminiRange.totalTokens, sessions: geminiRange.sessions,
                    hit: geminiRange.hit, input: geminiRange.in, output: geminiRange.out,
                    cacheRead: geminiRange.cached, reasoning: geminiRange.thoughts,
                    cost: nativeMoney(geminiRange.cost), perf: geminiRange.perf),
                models: geminiRange.models.map { model in
                    PanelModelRow(id: model.id, name: model.name, cost: nativeMoney(model.cost), perf: geminiRange.perf)
                },
                logo: .gemini, plan: u.antigravity.plan))
        }
        if showZcode {
            cards.append(tokenToolCard("zcode", name: "ZCode", tint: Theme.zcode, range: u.zcode.ranges.get(sel)))
        }
        if showPi {
            cards.append(tokenToolCard("pi", name: "Pi Coding Agent", tint: Theme.pi, range: u.pi.ranges.get(sel)))
        }
        if showDeepSeekHarness {
            cards.append(tokenToolCard("deepseek_harness", name: "DeepSeek Harness", tint: Theme.deepseekHarness,
                                       range: u.deepseekHarness.ranges.get(sel), inclusiveIO: true))
        }
        if showOpenCode {
            cards.append(tokenToolCard("opencode", name: "OpenCode", tint: Theme.opencode, range: u.opencode.ranges.get(sel)))
        }
        return cards
    }

    private func tokenToolCard(_ id: String, name: String, tint: Color,
                               range r: TokenUsageRange, inclusiveIO: Bool = false) -> ToolCardItem {
        let tokens = r.in + r.out + r.cr + r.cw + r.reason
        let usage = PanelUsageNumbers(tokens: tokens, sessions: r.sessions, hit: r.hit,
            input: inclusiveIO ? r.in + r.cr + r.cw : r.in,
            output: inclusiveIO ? r.out + r.reason : r.out,
            cacheRead: r.cr, cacheWrite: r.cw, reasoning: r.reason, inclusiveIO: inclusiveIO,
            cost: estimatedCostLabel(r), perf: r.perf)
        return ToolCardItem(id: id, name: name, tint: tint, usage: usage,
                            models: tokenModelRows(r.models, perf: r.perf))
    }

    private func tokenModelRows(_ models: [TokenModelStat], perf: PerfStat?) -> [PanelModelRow] {
        let unpriced = Set(unpricedModels(models).map(\.id))
        return models.map { model in
            let cost: String
            if model.credits > 0 && model.cost == 0 && (model.cost_cny ?? 0) == 0 {
                cost = "\(Fmt.credits(model.credits)) C"
            } else {
                cost = unpriced.contains(model.id) ? "—" : nativeMoney(model.cost, model.cost_cny)
            }
            return PanelModelRow(id: model.id, name: model.name, cost: cost, perf: perf)
        }
    }

    private func overviewCard(_ cards: [ToolCardItem]) -> some View {
        let active = cards.filter { $0.usage.tokens > 0 }
        let total = active.reduce(0) { $0 + $1.usage.tokens }
        let sessions = cards.reduce(0) { $0 + $1.usage.sessions }
        let hit = total > 0 ? active.reduce(0.0) {
            $0 + $1.usage.hit * Double($1.usage.tokens) / Double(total)
        } : 0
        let timed = active.map(\.usage).filter { ($0.perf?.n ?? 0) > 0 }
        let avgTTFT = weightedAverage(timed.compactMap { usage in
            usage.perf?.ttft.map { ($0, max(1, usage.sessions)) }
        })
        let avgSpeed = weightedAverage(timed.compactMap { usage in
            guard let perf = usage.perf, perf.tps > 0 else { return nil }
            return (perf.tps, max(1, usage.output))
        })
        let includesWait = timed.contains { ($0.perf?.en ?? 0) > 0 }

        return PanelCardSurface(tint: nil) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Text(L("%@合计", sel.label))
                        .font(.system(size: Theme.fontSize(14), weight: .semibold))
                        .foregroundStyle(panelPrimary)
                    PanelCountBadge(count: sessions)
                    Spacer(minLength: 0)
                    Text(L("%@ 个活跃工具 · 缓存命中 %@%%", active.count, Int(hit.rounded())))
                        .font(.system(size: Theme.fontSize(10.5)))
                        .monospacedDigit()
                        .foregroundStyle(panelTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                PanelUsageHeadline(tokens: total, ttft: avgTTFT, speed: avgSpeed,
                    includesWait: includesWait, overview: true,
                    ttftHelp: L("各工具首字延迟中位数，按会话数加权"),
                    speedHelp: L("各工具输出速度，按输出 Token 数加权"))
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        ForEach(active) { card in
                            Rectangle().fill(card.tint)
                                .frame(width: geometry.size.width * (Double(card.usage.tokens) / Double(total)))
                                .help("\(card.name) · \(Fmt.grouped(card.usage.tokens))")
                                .accessibilityLabel("\(card.name) · \(Fmt.grouped(card.usage.tokens)) Token")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.09))
                    .clipShape(Capsule())
                }
                .frame(height: 5)
            }
        }
    }

    private func weightedAverage(_ samples: [(value: Double, weight: Int)]) -> Double? {
        let totalWeight = samples.reduce(0) { $0 + $1.weight }
        guard totalWeight > 0 else { return nil }
        return samples.reduce(0) { $0 + $1.value * Double($1.weight) } / Double(totalWeight)
    }

    private func toolCard(_ item: ToolCardItem, usage u: Usage) -> some View {
        let numbers = item.usage
        let hasUsage = numbers.tokens > 0 || numbers.sessions > 0
        let perf = numbers.perf.flatMap { $0.n > 0 ? $0 : nil }
        let includesWait = (perf?.en ?? 0) > 0
        let reserveRows: [PanelModelRow] = item.id == "codex"
            ? u.codex.reserveRanges.map { ranges in
                let range = ranges.get(sel)
                return tokenModelRows(range.models, perf: range.perf)
            } ?? [] : []
        return PanelCardSurface(tint: item.tint, logo: item.logo) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Circle().fill(item.tint).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(item.name)
                        .font(.system(size: Theme.fontSize(14), weight: .semibold))
                        .foregroundStyle(panelPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    PanelCountBadge(count: numbers.sessions, tint: item.tint)
                    if let plan = item.plan, !plan.isEmpty {
                        providerQuotaPill(plan, tint: item.tint)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if hasUsage { cardCopyButton(toolID: item.id, tint: item.tint) }
                }

                PanelUsageHeadline(tokens: numbers.tokens, ttft: perf?.ttft,
                    speed: perf.flatMap { $0.tps > 0 ? $0.tps : nil }, includesWait: includesWait,
                    tint: item.tint, ttftHelp: perf.map {
                        L("首字延迟：从发出请求到收到第一个 token 的时间，%@ 个请求的中位数", $0.tn ?? $0.n)
                    } ?? "", speedHelp: perf.map {
                        includesWait
                            ? L("输出 token 总数 ÷ 记录耗时；%@ 个请求中，%@ 个包含首字等待，无法还原纯生成速度", $0.n, $0.en ?? 0)
                            : L("输出 token 总数 ÷ 生成总时长，来自 %@ 个请求；拿不到首字时间的请求按整个请求的耗时算", $0.n)
                    } ?? "")

                PanelModelTable(models: item.models, reserveModels: reserveRows, tint: item.tint)

                if !hasUsage {
                    usageEmptyHint(recent: recentUsageHint {
                        UsageCardOrdering.tokens(for: item.id, usage: u, range: $0)
                    })
                }

                thinDivider
                toolMetrics(numbers, tint: item.tint)
                switch item.id {
                case "claude":
                    claudeQuota(u.claude, hasUsage: hasUsage)
                case "codex":
                    codexQuota(u.codex, hasUsage: hasUsage, hasQuotaData: item.hasQuota)
                case "gemini":
                    if u.antigravity.available {
                        thinDivider
                        providerQuotaContent(u.antigravity, tint: item.tint)
                    }
                case "zcode":
                    unpricedModelsNote(u.zcode.ranges.get(sel).models)
                case "pi":
                    unpricedModelsNote(u.pi.ranges.get(sel).models)
                case "deepseek_harness":
                    unpricedModelsNote(u.deepseekHarness.ranges.get(sel).models)
                case "opencode":
                    unpricedModelsNote(u.opencode.ranges.get(sel).models)
                default:
                    EmptyView()
                }
            }
        }
    }

    @ViewBuilder
    func claudeQuota(_ c: ClaudeStat, hasUsage: Bool) -> some View {
        let quotaState = SubscriptionQuotaState.resolve([
            (value: c.q5, stale: c.q5_stale),
            (value: c.q7, stale: c.q7_stale),
            (value: c.qf, stale: c.qf_stale),
        ])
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
        } else if hasUsage {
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

    @ViewBuilder
    func codexQuota(_ x: CodexStat, hasUsage: Bool, hasQuotaData: Bool) -> some View {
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
        if x.p5_stale == true || x.pw_stale == true || x.reserveQuota?.stale == true {
            staleQuotaFootnote(
                updated: x.q_updated,
                help: L("窗口重置后本机又用过 Codex，旧读数不再准确；等下一条额度记录更新。"))
        }
        if let cards = x.reset_cards, cards.count > 0 {
            codexResetCardsRow(cards)
        }
        if hasUsage && !hasQuotaData {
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
                    .foregroundStyle(panelSecondary)
                Text(L("%@ 张", cards.count))
                    .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                    .foregroundStyle(panelPrimary)
                Spacer(minLength: 4)
                if let nearest = expirations.first {
                    // 按系统时区显示，再带上还剩多久；单行放不下时略缩小，不折行
                    Text(L("%@ · %@后", Fmt.localTime(nearest), Fmt.remaining(nearest)))
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(panelTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Image(systemName: codexResetCardsOpen ? "chevron.down" : "chevron.right")
                    .font(.system(size: Theme.fontSize(8), weight: .bold))
                    .foregroundStyle(panelTertiary)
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
                        .foregroundStyle(panelTertiary)
                    Spacer()
                    Text(Fmt.localTimeZoneCaption())
                        .font(.system(size: Theme.fontSize(9), design: .monospaced))
                        .foregroundStyle(panelTertiary)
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
                            .foregroundStyle(panelSecondary)
                        Spacer()
                        Text(L("%@ · %@后", Fmt.localTime(expiry), Fmt.remaining(expiry)))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(panelPrimary)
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

    @ViewBuilder
    func providerQuotaContent(_ quota: ProviderQuotaStat, tint: Color) -> some View {
        if let account = quota.account, !account.isEmpty {
            Text(account)
                .font(.system(size: Theme.fontSize(9), design: .monospaced))
                .foregroundStyle(panelTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }

        let now = Int(Date().timeIntervalSince1970)
        let ranked = quota.windows.sorted { left, right in
            func remaining(_ window: ProviderQuotaWindow) -> Double {
                guard window.usage_known, let used = window.used_pct,
                      window.reset.map({ $0 > now }) ?? true else { return .infinity }
                return 100 - used
            }
            return remaining(left) < remaining(right)
        }
        let windows = antigravityQuotasOpen ? quota.windows : Array(ranked.prefix(2))

        ForEach(windows) { window in
            let expired = window.reset.map { $0 <= now } ?? false
            if window.usage_known, let used = window.used_pct {
                // 采集器给的窗口名、说明是中文原文，显示时才翻译。
                quotaRow(
                    title: L10n.data(window.title),
                    pct: max(0, min(100, 100 - used)),
                    detail: window.detail.map { L10n.data($0) },
                    reset: window.reset,
                    tint: tint,
                    stale: quota.stale || expired
                )
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L10n.data(window.title))
                        .font(.system(size: Theme.fontSize(11)))
                        .foregroundStyle(panelSecondary)
                    Spacer(minLength: 6)
                    Text(expired ? L("已重置") : window.detail.map { L10n.data($0) } ?? L("额度比例未知"))
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(panelTertiary)
                        .multilineTextAlignment(.trailing)
                }
            }
        }

        if quota.windows.count > 2 {
            Button {
                antigravityQuotasOpen.toggle()
            } label: {
                Label(
                    antigravityQuotasOpen ? L("收起其余窗口") : L("展开全部 %@ 个额度窗口", quota.windows.count),
                    systemImage: antigravityQuotasOpen ? "chevron.up" : "chevron.down"
                )
                .font(.system(size: Theme.fontSize(10.5), weight: .medium))
                .foregroundStyle(panelSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
        }

        if !quota.details.isEmpty {
            thinDivider
            VStack(spacing: 6) {
                ForEach(Array(quota.details.prefix(12).enumerated()), id: \.offset) { item in
                    let detail = item.element
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(L10n.data(detail.label))
                            .font(.system(size: Theme.fontSize(10)))
                            .foregroundStyle(panelTertiary)
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(providerQuotaDetailValue(detail))
                                .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                                .foregroundStyle(panelPrimary)
                            if let secondary = detail.secondary, !secondary.isEmpty {
                                Text(L10n.data(secondary))
                                    .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                                    .foregroundStyle(panelTertiary)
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
            .foregroundStyle(panelTertiary)
        }
    }

    func providerQuotaPill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
            .foregroundStyle(panelSecondary)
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
                .foregroundStyle(panelTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toolMetrics(_ usage: PanelUsageNumbers, tint: Color) -> some View {
        let cache = usage.inclusiveIO ? L("其中缓存读") : L("缓存读")
        let reasoning = usage.inclusiveIO ? L("其中推理") : L("推理")
        let cacheWrite = usage.inclusiveIO ? L("其中缓存写") : L("缓存写")
        return metricGrid(
            [.init("dollarsign.circle", L("≈成本"), usage.tokens > 0 ? usage.cost : "—",
                   help: L("成本按 API 价估算,非订阅实付"))],
            hit: usage.hit,
            extra: [
                .init("arrow.down", L("输入"), usage.metricTokens(usage.input)),
                .init("arrow.up", L("输出"), usage.metricTokens(usage.output)),
                .init("bolt.fill", cache, usage.metricTokens(usage.cacheRead)),
                usage.reasoning > 0
                    ? .init("brain", reasoning, usage.metricTokens(usage.reasoning))
                    : .init("square.stack.3d.up.fill", cacheWrite, usage.metricTokens(usage.cacheWrite)),
            ],
            tint: tint
        )
    }

    @ViewBuilder
    private func inactiveToolsLine(_ cards: [ToolCardItem], usage: Usage) -> some View {
        if !cards.isEmpty {
            let names = cards.map(\.name).joined(separator: " · ")
            let headline = store.isRefreshing ? L("正在刷新%@用量…", sel.label) : L("%@无用量", sel.label)
            VStack(alignment: .leading, spacing: 9) {
                Button {
                    idleToolsOpen.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Text("\(headline) · \(names)")
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Image(systemName: idleToolsOpen ? "chevron.down" : "chevron.right")
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(idleToolsOpen ? L("收起") : L("展开"))
                if idleToolsOpen {
                    thinDivider
                    ForEach(cards) { item in
                        HStack(spacing: 6) {
                            Circle().fill(item.tint).frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(item.name).foregroundStyle(panelSecondary)
                            Spacer(minLength: 4)
                            if let recent = recentUsageHint({
                                UsageCardOrdering.tokens(for: item.id, usage: usage, range: $0)
                            }) {
                                Text(L("最近一次 · %@", recent)).monospacedDigit()
                            }
                        }
                    }
                }
            }
            .font(.system(size: Theme.fontSize(10.5)))
            .foregroundStyle(panelTertiary)
            .padding(10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
        }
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
        .foregroundStyle(panelTertiary)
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
                .foregroundStyle(panelSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(.system(size: Theme.fontSize(8.5)))
                Text("\(source) · \(updatedLabel)")
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                Spacer(minLength: 4)
            }
            .foregroundStyle(panelTertiary)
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

    struct Metric {
        let icon, label, value: String
        let help: String?

        init(_ icon: String, _ label: String, _ value: String, help: String? = nil) {
            self.icon = icon
            self.label = label
            self.value = value
            self.help = help
        }
    }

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

    @ViewBuilder
    private func cardCopyButton(toolID: String, tint: Color) -> some View {
        let done = copiedToolID == toolID
        Button {
            copySingleToolImage(id: toolID)
        } label: {
            Image(systemName: done ? "checkmark" : "photo.on.rectangle")
                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                .foregroundStyle(done ? tint : panelTertiary)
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
            + [.cacheHit(hit)]
            + extra.map(MetricGridCell.metric)
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)],
                  alignment: .leading, spacing: 9) {
            ForEach(cells) { cell in
                switch cell {
                case .metric(let metric):
                    MetricCell(icon: metric.icon, label: metric.label,
                               value: metric.value, tint: tint, help: metric.help, mainPanel: true)
                case .cacheHit(let value):
                    RingMetricCell(value: value, label: "Cache Hit", tint: tint, mainPanel: true)
                }
            }
        }
    }

    var thinDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
    }

    var disclaimer: some View {
        Text(mode == .settings ? "Made by lank" : L("成本按 API 价估算,非订阅实付"))
            .font(.system(size: Theme.fontSize(9)))
            .foregroundStyle(panelTertiary)
    }

    func quotaRow(title: String, pct: Double, detail: String? = nil, reset: Int?,
                  tint: Color, stale: Bool = false, dimWhenStale: Bool = true) -> some View {
        let low = pct <= 15 && !stale
        let dimmed = stale && dimWhenStale
        let resetSinceReading = SubscriptionQuotaPresentation.hasResetSinceReading(
            stale: stale, reset: reset)
        return VStack(spacing: 4) {
            HStack {
                Text(title).font(.system(size: Theme.fontSize(11))).foregroundStyle(panelSecondary)
                if let d = detail {
                    Text(d)
                        .font(.system(size: Theme.fontSize(10), design: .monospaced))
                        .foregroundStyle(panelTertiary)
                }
                Spacer()
                if resetSinceReading {
                    Text(L("已重置"))
                        .font(.system(size: Theme.fontSize(11), weight: .semibold))
                        .foregroundStyle(panelTertiary)
                } else {
                    Text(SubscriptionQuotaPresentation.remainingLabel(pct))
                        .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                        .foregroundStyle(low ? AnyShapeStyle(.red)
                                             : AnyShapeStyle(dimmed ? panelTertiary : panelPrimary))
                    // 无重置时间时不显示「· ?」，避免分产品行误导。
                    if reset != nil {
                        Text("· \(Fmt.reset(reset))")
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(panelTertiary)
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
                    .foregroundStyle(panelSecondary)
                    .lineLimit(1)
                    .fixedSize()
                Text(L("自 %@", Fmt.day(cycle.start)))
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                    .foregroundStyle(panelTertiary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                // 金额和 token 数不许折行，窄的时候让「自 xx-xx」去截断
                Text("≈ \(cost)")
                    .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                    .foregroundStyle(panelPrimary)
                    .fixedSize()
                Text("· \(cycle.approx ? "≈" : "")\(Fmt.human(cycle.tokens))")
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                    .foregroundStyle(panelTertiary)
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
            .foregroundStyle(panelTertiary)
            .help(L("来自 Claude Code CLI 或 Desktop"))
        } else if claudeCLIQuotaEnabled && ClaudeCLIQuotaBridge.isWaitingForClaudeCodeLogin {
            // Tokei never renews Claude Code's token, so say why the reading is frozen.
            staleQuotaFootnote(
                updated: stat.q_updated,
                suffix: L("Claude Code 登录已过期"),
                help: L("Meterly 不替 Claude Code 续期登录，下次使用 Claude Code 后自动恢复"))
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
        .foregroundStyle(panelTertiary)
        .help(help)
    }

    private var cardsFooter: some View {
        VStack(spacing: 7) {
            thinDivider
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    updateStatus.fixedSize()
                    Spacer(minLength: 0)
                    cardsFooterActions.fixedSize()
                }
                VStack(alignment: .leading, spacing: 5) {
                    updateStatus
                    HStack {
                        Spacer(minLength: 0)
                        cardsFooterActions
                    }
                }
            }
        }
    }

    private var updateStatus: some View {
        let count = hasMultipleDevices && store.showAllDevices && store.allDevicesUsage != nil
            ? store.peers.count + 1 : 1
        return Text(store.lastUpdated + " · " + L("%@ 台设备", count))
            .font(.system(size: Theme.fontSize(10)))
            .monospacedDigit()
            .foregroundStyle(panelTertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private var cardsFooterActions: some View {
        HStack(spacing: 2) {
            KeepAwakeMenu(ka: store.keepAwake)
            IconButton(icon: "arrow.clockwise", label: L("刷新")) {
                DataLoader.requestClaudeQuotaRefresh()
                store.refresh()
            }
            IconButton(icon: "chart.bar", label: L("明细")) { mode = .dashboard }
            footerIcon(copyFeedback ? "checkmark" : "photo.on.rectangle",
                       label: copyFeedback ? L("已复制") : L("复制"), action: copyUsageImage)
            footerIcon("power", label: L("退出")) { NSApp.terminate(nil) }
        }
    }

    private func footerIcon(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: Theme.fontSize(11), weight: .medium))
                .foregroundStyle(panelTertiary)
                .frame(width: 22, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .tip(label)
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
    private func copySingleToolImage(id: String) {
        guard let usage = store.usage,
              let line = UsageSummaryBuilder.line(
                forToolID: id, usage: usage, range: sel, visibility: toolVisibility
              ) else { return }
        let ok = UsageShareImage.copyToPasteboard(
            line: line, range: sel, updated: store.lastUpdated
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
                    // Stop the repeating animation while the retained popover is hidden.
                    if store.popoverVisible && !reduceMotion {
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
                        .foregroundStyle(panelPrimary)
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("升级 %@", tag))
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
                    .foregroundStyle(panelSecondary)
            }
            .accessibilityLabel(L("下载中 %@%%", Int(p * 100)))
        case .installing:
            ZStack {
                Circle()
                    .strokeBorder(
                        AngularGradient(colors: [.clear, Theme.claude], center: .center),
                        lineWidth: 2
                    )
                    .frame(width: 26, height: 26)
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: Theme.fontSize(9), weight: .bold))
                    .foregroundStyle(Theme.claude)
            }
            .accessibilityLabel(L("正在安装"))
        case .failed:
            Button { updater.checkForUpdate(userInitiated: true) } label: {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(.red)
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("重试"))
            .tip(L("重试"))
        default:
            EmptyView()
        }
    }

    @ObservedObject private var updater = Updater.shared
    @ObservedObject private var loginItem = (Shot.isOffline || Shot.isPanelPreview) ? Shot.offlineLoginItem : LoginItemManager.shared
    @State private var priceUpdating = false
    @State private var priceResult = ""
    @State private var debugRunning = false
    @State private var debugOutput = ""
    @State private var debugExpanded = false
    @State private var syncURL = ""
    @State private var syncToken = ""
    @State private var hasSavedSyncToken = false
    @AppStorage("deviceName") private var deviceName = ""
    @State private var configuredDeviceID: String?
    @State private var autoSync = false
    @State private var syncInterval = SyncManager.defaultSyncInterval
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
                }
                .frame(width: settingsColumnWidth, alignment: .top)
            }

        }
        .onAppear {
            guard !Shot.isOffline else { return }
            loginItem.refresh()
            let cfg = store.syncManager.config
            configuredDeviceID = cfg.flatMap { SyncManager.validDeviceID($0.device_id) }
            let hostname = ProcessInfo.processInfo.hostName.components(separatedBy: ".").first
            deviceName = configuredDeviceID ?? (deviceName.isEmpty ? (hostname ?? "mac") : deviceName)
            syncURL = cfg?.sync_url ?? ""
            updateSavedSyncToken()
            autoSync = cfg?.auto_sync ?? false
            syncInterval = SyncManager.normalizedSyncInterval(cfg?.sync_interval)
        }
        .onDisappear { syncToken = "" }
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
            settingsStackedValue(L("主面板布局")) {
                Picker(L("主面板布局"), selection: $mainPanelLayout) {
                    ForEach(MainPanelLayout.allCases) { layout in
                        Text(layout.label).tag(layout.rawValue)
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
                    Text(L("当前版本 %@", AppVersion.releaseTag))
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
            settingsToggleRow(L("Claude Code CLI 额度查询"), isOn: $claudeCLIQuotaEnabled)
            Text(L("默认关闭。开启后仅在 Claude Desktop 缓存不可用时，使用 Claude Code CLI 已有登录态向 Anthropic 查询 5h、周及模型额度，并缓存 5 分钟。登录 Token 只在内存中使用，不写入 Meterly 文件。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)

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
                .disabled(store.syncing)
                .onChange(of: store.syncEnabled) { on in
                    if on && autoSync {
                        store.startAutoSync(minutes: syncInterval)
                    } else {
                        store.stopAutoSync()
                    }
                    store.refresh()
                }

            if store.syncEnabled {
                settingsValueRow(L("设备名")) {
                    TextField("hostname", text: $deviceName)
                        .textFieldStyle(.roundedBorder)
                        .disabled(store.syncing || configuredDeviceID != nil)
                }
                settingsValueRow(L("服务器地址")) {
                    TextField(L("服务器地址"), text: $syncURL, prompt: Text("https://"))
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: syncURL) { _ in updateSavedSyncToken() }
                        .disabled(store.syncing)
                }
                settingsValueRow(L("访问密钥")) {
                    SecureField(L("访问密钥"), text: $syncToken,
                                prompt: Text(hasSavedSyncToken ? L("已保存") : L("访问密钥")))
                        .textFieldStyle(.roundedBorder)
                        .disabled(store.syncing)
                }
                settingsToggleRow(L("自动同步"), isOn: $autoSync)
                    .disabled(store.syncing)
                if autoSync {
                    settingsValueRow(L("同步间隔")) {
                        Picker(L("同步间隔"), selection: $syncInterval) {
                            ForEach(SyncManager.supportedSyncIntervals, id: \.self) { minutes in
                                Text(L("%@ 分钟", minutes)).tag(minutes)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .disabled(store.syncing)
                    }
                }
                HStack(spacing: 6) {
                    settingsActionButton(icon: "checkmark", title: L("保存")) {
                        if saveSync() {
                            store.syncSucceeded = true
                            store.syncStatus = L("同步设置已保存")
                            store.syncDetail = ""
                            store.refresh()
                        }
                    }
                    settingsActionButton(
                        icon: "arrow.triangle.2.circlepath",
                        title: store.syncing ? L("同步中") : L("同步")
                    ) {
                        if saveSync() { store.doSync() }
                    }
                }
                .disabled(store.syncing || syncURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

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
            }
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
                    Text(L("Meterly 设置"))
                        .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.tPrimary)
                    Text("\(AppVersion.releaseTag) · \(Self.buildVersion)")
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

    private func saveSync() -> Bool {
        let address = syncURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = SyncManager.serverHost(address) else {
            return syncSettingError(L("请填写有效的同步服务器地址"))
        }
        let existing = SyncManager.loadConfig()
        guard let device = existing.flatMap({ SyncManager.validDeviceID($0.device_id) })
                ?? SyncManager.validDeviceID(deviceName) else {
            return syncSettingError(L("设备名不合法"))
        }
        let token = syncToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            guard token.utf8.allSatisfy({ (33...126).contains($0) }),
                  SyncManager.saveToken(token, host: host) else {
                return syncSettingError(L("无法保存同步访问密钥"))
            }
            syncToken = ""
            hasSavedSyncToken = true
        }
        let cfg = SyncConfig(device_id: device,
                             sync_dir: existing?.sync_dir ?? "",
                             auto_sync: autoSync,
                             sync_interval: SyncManager.normalizedSyncInterval(syncInterval),
                             sync_url: address)
        guard store.syncManager.saveConfig(cfg) else {
            return syncSettingError(L("同步配置保存失败"))
        }
        configuredDeviceID = device
        deviceName = device
        if autoSync { store.startAutoSync(minutes: syncInterval) }
        else { store.stopAutoSync() }
        return true
    }

    private func updateSavedSyncToken() {
        let address = syncURL.trimmingCharacters(in: .whitespacesAndNewlines)
        hasSavedSyncToken = SyncManager.serverHost(address).map(SyncManager.hasSavedToken) ?? false
    }

    private func syncSettingError(_ message: String) -> Bool {
        store.syncSucceeded = false
        store.syncStatus = message
        store.syncDetail = ""
        return false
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
