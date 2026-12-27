import SwiftUI
import AppKit

private struct DisplayMoneyKey: EnvironmentKey {
    static let defaultValue = DisplayMoney()
}

extension EnvironmentValues {
    var displayMoney: DisplayMoney {
        get { self[DisplayMoneyKey.self] }
        set { self[DisplayMoneyKey.self] = newValue }
    }
}

struct PanelView: View {
    @ObservedObject var store: Store
    @ObservedObject var layout: PanelLayoutContext = PanelLayoutContext()
    @ObservedObject private var cycleDetail = QuotaDetailRepository.shared
    var scrollable = true
    @State var detailPane: DashboardView.Pane = .summary
    @State var historySelection: QuotaHistoryTool? = nil
    @State var settingsTab: SettingsView.Tab = .general
    @State private var revealClaudeCard = false
    var insightFixture: InsightData?
    var dashboardFixture: DashboardPayload?
    var preview = false
    var previewShowsDiagnostics = false
    var initiallyExpandedCodexModel: String? = nil
    /// 一次性量尺寸的 probe 从哪个页签画起；平时的面板总是从「今日」开始。
    static var initialRange: RangeKey = .today
    @State private var sel: RangeKey = PanelView.initialRange
    @State private var codexResetCardsOpen = false
    @AppStorage(SubscriptionQuotaPresentation.decimalKey) private var quotaDecimal = false
    @State private var antigravityQuotasOpen = false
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

    private var panelPrimary: Color { Theme.panelPrimary }
    private var panelSecondary: Color { Theme.panelSecondary }
    private var panelTertiary: Color { Theme.panelTertiary }

    @AppStorage("showClaude") private var showClaude = true
    @AppStorage("showCodex") private var showCodex = true
    @AppStorage("showGemini") private var showGemini = true
    @AppStorage("showZcode") private var showZcode = true
    @AppStorage("showPi") private var showPi = true
    @AppStorage("showDeepSeekHarness") private var showDeepSeekHarness = true
    @AppStorage("showOpenCode") private var showOpenCode = true
    @AppStorage("claudeCLIQuotaEnabled") private var claudeCLIQuotaEnabled = false
    @AppStorage(PanelFontSize.defaultsKey) private var fontSize = PanelFontSize.small.rawValue
    @State private var copyFeedback = false
    @State private var copiedToolID: String?

    private var toolVisibility: UsageToolVisibility {
        UsageToolVisibility(
            claude: showClaude, codex: showCodex, gemini: showGemini,
            zcode: showZcode, pi: showPi, deepseekHarness: showDeepSeekHarness,
            opencode: showOpenCode
        )
    }

    private var showsAccountQuotas: Bool { store.effectiveDeviceScope.showsAccountQuotas }

    @State private var diagnostics = false
    @State private var diagnosticsCopyID: UUID?

    var body: some View {
        panel
            .environment(\.displayMoney, store.money)
            .frame(width: layout.page.width(cardWidth: cardLayout.width))
            .id(appLanguage)
            .id(fontSize)
            .frame(
                height: scrollable ? layout.contentSize.height : nil,
                alignment: .top
            )
            .background {
                let useLight = colorScheme == .light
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
            .accessibilityHidden(diagnostics)
            .disabled(diagnostics)
            .overlay { diagnosticsOverlay }
            .overlay(alignment: .bottomTrailing) { diagnosticsToast }
            .task(id: diagnosticsCopyID) {
                guard diagnosticsCopyID != nil else { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if !Task.isCancelled { diagnosticsCopyID = nil }
            }
            .onAppear {
                if preview && previewShowsDiagnostics { diagnostics = true }
            }
            .onChange(of: layout.page) { page in
                diagnostics = false
                if page != .detail { historySelection = nil }
            }
            .onChange(of: detailPane) { pane in
                if pane != .quota { historySelection = nil }
            }
    }

    @ViewBuilder
    private var diagnosticsOverlay: some View {
        if diagnostics {
            ZStack(alignment: .top) {
                Color.black.opacity(0.28)
                    .onTapGesture { diagnostics = false }
                    .accessibilityHidden(true)
                DiagnosticsView(store: store, onClose: { diagnostics = false }) {
                    diagnosticsCopyID = UUID()
                }
                .frame(maxWidth: 420, maxHeight: 390)
                .padding(.horizontal, 16)
                .padding(.top, 56)
                .padding(.bottom, 10)
            }
        }
    }

    @ViewBuilder
    private var diagnosticsToast: some View {
        if diagnosticsCopyID != nil {
            Label(L("已复制诊断"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(PopoverPalette(scheme: colorScheme).ok)
                .font(.system(size: Theme.fontSize(12), weight: .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .modifier(InsetSurface(radius: 9))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                .padding(16)
                .allowsHitTesting(false)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    private var panel: some View {
        VStack(spacing: 12) {
            VStack(spacing: 10) {
                header
                pageControls
            }
            pageBody
            footer
        }
        .padding(Theme.outerPad)
        .fixedSize(horizontal: false, vertical: !scrollable)
    }

    @ViewBuilder
    private var pageControls: some View {
        switch layout.page {
        case .cards:
            SegmentedTabs(selection: $sel, items: RangeKey.displayCases, title: \.label)
        case .detail:
            SegmentedTabs(selection: $detailPane, items: DashboardView.Pane.allCases, title: \.title)
        case .settings:
            SegmentedTabs(selection: $settingsTab, items: SettingsView.Tab.allCases, title: \.title)
        }
    }

    @ViewBuilder
    private var pageBody: some View {
        switch layout.page {
        case .cards:
            if scrollable {
                ScrollViewReader { reader in
                    ScrollView(.vertical) { cardsContent }
                        .onAppear {
                            guard revealClaudeCard else { return }
                            revealClaudeCard = false
                            DispatchQueue.main.async { reader.scrollTo("claude", anchor: .top) }
                        }
                }
            } else {
                cardsContent
            }
        case .detail:
            DashboardView(store: store, pane: $detailPane, quotaTool: Binding(
                get: { historySelection ?? store.quotaTabs.initial },
                set: { tool in
                    historySelection = tool
                    store.quotaTabs.select(tool)
                }
            ), manageQuota: {
                settingsTab = .quota
                layout.page = .settings
            }, insightFixture: insightFixture, fixture: dashboardFixture)
        case .settings:
            SettingsView(store: store, tab: settingsTab, preview: preview, onViewHistory: { tool in
                if let tool { store.quotaTabs.select(tool) }
                historySelection = tool
                detailPane = .quota
                layout.page = .detail
            }, onViewClaude: {
                showClaude = true
                revealClaudeCard = scrollable
                layout.page = .cards
            }) {
                diagnostics = true
            }
        }
    }

    private func togglePage(_ page: PanelPage) {
        layout.page = layout.page == page ? .cards : page
    }

    @ViewBuilder
    private var cardsContent: some View {
        if let usage = store.usage {
            let cards = toolCards(for: usage)
            let ordered = UsageCardOrdering.sorted(cards.filter(\.active)) { $0.usage.tokens }
            VStack(spacing: 10) {
                // 只有一个活跃工具时合计数字与下方卡片完全重复，直接展示该工具卡。
                if ordered.count != 1 {
                    overviewCard(ordered, usage: usage)
                }
                if !ordered.isEmpty {
                    EqualHeightGrid(columns: ordered.count == 1 ? 1 : cardLayout.columns, hSpacing: 10, vSpacing: 10) {
                        ForEach(ordered) { item in
                            toolCard(item, usage: usage).id(item.id)
                        }
                    }
                }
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

    // MARK: - 品牌头部
    // 节日皮肤:特定日期 logo 旁挂个小角标。
    static func festiveEmoji(on date: Date = Date()) -> String? {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        switch (c.month ?? 0, c.day ?? 0) {
        case (12, 24), (12, 25): return "🎄"
        case (1, 1):             return "🎉"
        case (10, 31):           return "🎃"
        case (2, 14):            return "❤️"
        default:                 break
        }
        var lunarCalendar = Calendar(identifier: .chinese)
        lunarCalendar.timeZone = Calendar.current.timeZone
        let lunar = lunarCalendar.dateComponents([.month, .day], from: date)
        if lunar.month == 1, lunar.isLeapMonth != true, let day = lunar.day, (1...3).contains(day) {
            return "🧧"
        }
        return nil
    }

    var header: some View {
        HStack(spacing: 9) {
            if layout.page == .cards {
                brand
            } else {
                Button {
                    layout.page = .cards
                } label: {
                    brand
                }
                .buttonStyle(.plain)
            }
            updatePill
            if store.syncFailStreak >= 3 {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(.orange)
                    .help(L("多设备同步已连续失败 %@ 次：%@\n%@", store.syncFailStreak, store.syncStatus, store.syncDetail))
            }
            Spacer()
            if store.canSelectDeviceScope {
                DeviceScopePicker(store: store, maxWidth: devicePickerWidth)
            }
            ViewThatFits(in: .horizontal) {
                pageButtons(iconOnly: false)
                pageButtons(iconOnly: true)
            }
        }
    }

    private var devicePickerWidth: CGFloat {
        guard layout.page == .cards, cardLayout == .single else { return 144 }
        return store.syncFailStreak >= 3 ? 86 : 108
    }

    private func pageButtons(iconOnly: Bool) -> some View {
        HStack(spacing: 9) {
            detailButton(iconOnly: iconOnly)
            IconButton(icon: "gearshape", label: L("设置"),
                       selected: layout.page == .settings, iconOnly: iconOnly) {
                togglePage(.settings)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func detailButton(iconOnly: Bool = false) -> some View {
        IconButton(icon: "chart.bar", label: L("明细"),
                   selected: layout.page == .detail, iconOnly: iconOnly) {
            togglePage(.detail)
        }
    }

    private var brand: some View {
        HStack(spacing: 9) {
            BrandMark(ink: Theme.panelPrimary)
                .frame(width: Theme.fontSize(21))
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

    private func toolCards(for u: Usage) -> [ToolCardItem] {
        let claude = u.claude.ranges.get(sel)
        let codex = u.codex.ranges.get(sel)
        let reserve = u.codex.reserveRanges?.get(sel) ?? CodexRange()
        let geminiRange = u.gemini.ranges.get(sel)
        let codexHasQuota = showsAccountQuotas && (u.codex.p5 != nil || u.codex.pw != nil ||
            u.codex.reserveQuota != nil || (u.codex.reset_cards?.count ?? 0) > 0)
        let input = codex.in + reserve.in
        let cached = codex.cached + reserve.cached
        let codexHit = input + cached > 0 ? 100 * Double(cached) / Double(input + cached) : 0
        let codexTokens = UsageCardOrdering.tokens(for: "codex", usage: u, range: sel)

        var cards: [ToolCardItem] = []
        if showClaude {
            cards.append(ToolCardItem(id: "claude", name: "Claude Code", tint: Theme.claude,
                usage: PanelUsageNumbers(tokens: claude.tokens, sessions: claude.sessions,
                    hit: claude.hit, input: claude.in, output: claude.out, cacheRead: claude.cr, cacheWrite: claude.cw,
                    cost: store.money.text(claude.cost), perf: claude.perf),
                models: claude.models.filter { $0.name != "合成" }.map { model in // l10n-ignore
                    PanelModelRow(id: model.id, name: model.name, cost: store.money.text(model.cost),
                                  perf: claude.perf, usage: ModelUsageBreakdown(model))
                },
                hasQuota: showsAccountQuotas && (store.claudeQuotaSource == .t3Code || u.claude.q5 != nil || u.claude.q7 != nil || u.claude.qf != nil),
                logo: .claude))
        }
        if showCodex {
            cards.append(ToolCardItem(id: "codex", name: "Codex", tint: Theme.codex,
                usage: PanelUsageNumbers(tokens: codexTokens, sessions: codex.sessions + reserve.sessions,
                    hit: codexHit, input: input, output: codex.out + reserve.out, cacheRead: cached,
                    reasoning: codex.reason + reserve.reason, cost: store.money.text(codex.cost + reserve.cost),
                    perf: PerfStat.merged(codex.perf, reserve.perf)),
                models: tokenModelRows(codex.models, perf: codex.perf, reasoningIncluded: true),
                hasQuota: codexHasQuota, logo: .openAI, plan: u.codex.plan ?? u.codex.reserveQuota?.plan))
        }
        if showGemini {
            // Antigravity quota is account-wide. Keep it attached to the selected range's Gemini usage.
            cards.append(ToolCardItem(id: "gemini", name: "Gemini / Antigravity", tint: Theme.gemini,
                usage: PanelUsageNumbers(tokens: geminiRange.totalTokens, sessions: geminiRange.sessions,
                    hit: geminiRange.hit, input: geminiRange.in, output: geminiRange.out,
                    cacheRead: geminiRange.cached, reasoning: geminiRange.thoughts,
                    cost: store.money.text(geminiRange.cost), perf: geminiRange.perf),
                models: geminiRange.models.map { model in
                    PanelModelRow(id: model.id, name: model.name, cost: store.money.text(model.cost),
                                  perf: geminiRange.perf, usage: ModelUsageBreakdown(model))
                },
                hasQuota: showsAccountQuotas && u.antigravity.available && !u.antigravity.windows.isEmpty,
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
            let ocQuota = u.opencode.quota
            let ocHasQuota = showsAccountQuotas && (ocQuota?.available == true) && !(ocQuota?.windows.isEmpty ?? true)
            var ocCard = tokenToolCard("opencode", name: "OpenCode", tint: Theme.opencode, range: u.opencode.ranges.get(sel))
            ocCard.hasQuota = ocHasQuota
            ocCard.logo = .opencode
            ocCard.plan = ocQuota?.plan
            cards.append(ocCard)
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

    private func tokenModelRows(_ models: [TokenModelStat], perf: PerfStat?,
                                reasoningIncluded: Bool = false) -> [PanelModelRow] {
        let unpriced = Set(unpricedModels(models).map(\.id))
        return models.map { model in
            let cost: String
            if model.credits > 0 && model.cost == 0 && (model.cost_cny ?? 0) == 0 {
                cost = "\(Fmt.credits(model.credits)) C"
            } else {
                cost = unpriced.contains(model.id) ? "—" : store.money.text(model.cost, model.cost_cny)
            }
            return PanelModelRow(id: model.id, name: model.name, cost: cost, perf: perf,
                                 usage: ModelUsageBreakdown(model, reasoningIncluded: reasoningIncluded))
        }
    }

    private func overviewCard(_ cards: [ToolCardItem], usage: Usage) -> some View {
        let active = cards.filter { $0.usage.tokens > 0 }
        let total = active.reduce(0) { $0 + $1.usage.tokens }
        let sessions = cards.reduce(0) { $0 + $1.usage.sessions }
        let lines = UsageSummaryBuilder.toolLines(usage: usage, range: sel, visibility: toolVisibility)
        let hit = UsageSummaryBuilder.cacheHit(lines).map { "\(Int($0.rounded()))%" } ?? "—"
        let combined = UsageSummaryBuilder.combinedPerformance(lines.compactMap {
            UsageSummaryBuilder.performance(for: $0.id, usage: usage, range: sel)
        })

        return PanelCardSurface(tint: nil) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Text(L("%@合计", sel.label))
                        .font(.system(size: Theme.fontSize(14), weight: .semibold))
                        .foregroundStyle(panelPrimary)
                    PanelCountBadge(count: sessions)
                    Spacer(minLength: 0)
                    Text(L("%@ 个活跃工具 · 缓存命中 %@", active.count, hit))
                        .font(.system(size: Theme.fontSize(10.5)))
                        .monospacedDigit()
                        .foregroundStyle(panelTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                PanelUsageHeadline(tokens: total, ttft: combined?.ttft, speed: combined?.tps,
                    includesWait: (combined?.en ?? 0) > 0, overview: true,
                    ttftHelp: L("有效请求的首字延迟中位数，旧数据按样本数估算"),
                    speedHelp: L("有效输出 Token 总数 ÷ 总耗时，旧数据按样本数估算"))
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

    private func toolCard(_ item: ToolCardItem, usage u: Usage) -> some View {
        let numbers = item.usage
        let hasUsage = numbers.tokens > 0 || numbers.sessions > 0
        let perf = numbers.perf.flatMap { $0.n > 0 ? $0 : nil }
        let includesWait = (perf?.en ?? 0) > 0
        let reserveRows: [PanelModelRow] = item.id == "codex"
            ? u.codex.reserveRanges.map { ranges in
                let range = ranges.get(sel)
                return tokenModelRows(range.models, perf: range.perf, reasoningIncluded: true)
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

                if hasUsage && perf == nil {
                    Text(L("缺少有效计时。若使用旧快照，请更新采集器后重新同步。"))
                        .font(.system(size: Theme.fontSize(11)))
                        .foregroundStyle(panelTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                PanelModelTable(models: item.models, reserveModels: reserveRows, tint: item.tint,
                                initiallyExpanded: item.id == "codex" ? initiallyExpandedCodexModel : nil)

                if !hasUsage {
                    usageEmptyHint(recent: recentUsageHint {
                        UsageCardOrdering.tokens(for: item.id, usage: u, range: $0)
                    })
                }

                thinDivider
                toolMetrics(numbers, tint: item.tint)
                switch item.id {
                case "claude" where showsAccountQuotas:
                    claudeQuota(u.claude, hasUsage: hasUsage)
                case "codex" where showsAccountQuotas:
                    codexQuota(u.codex, hasUsage: hasUsage, hasQuotaData: item.hasQuota)
                case "gemini":
                    if showsAccountQuotas && u.antigravity.available {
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
                    if showsAccountQuotas, let quota = u.opencode.quota, quota.available, !quota.windows.isEmpty {
                        thinDivider
                        providerQuotaContent(quota, tint: item.tint)
                    }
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
                quotaRow(title: L("5h 剩余"), key: "claude5h", pct: 100 - q5, reset: c.q5_reset,
                         tint: Theme.claude, stale: c.q5_stale == true, dimWhenStale: false)
            }
            if let q7 = c.q7 {
                quotaRow(title: L("周 · 全部剩余"), key: "claudeWeek", pct: 100 - q7, reset: c.q7_reset,
                         tint: Theme.claude, stale: c.q7_stale == true, dimWhenStale: false)
                if store.claudeQuotaSource == .claudeLogin { cycleSpendRow("claude", reset: c.q7_reset) }
            }
            if let qf = c.qf {
                quotaRow(title: L("周 · Fable 剩余"), key: "claudeFable", pct: 100 - qf, reset: c.qf_reset,
                         tint: .orange, stale: c.qf_stale == true, dimWhenStale: false)
            }
            claudeQuotaStatus(c)
        } else if store.claudeQuotaSource == .t3Code {
            thinDivider
            quotaStateNotice(title: store.t3ClaudeStatus, detail: store.t3ClaudeHint ?? "",
                             source: t3ClaudeSourceLabel, updated: nil, tint: Theme.claude)
        } else if hasUsage {
            thinDivider
            quotaStateNotice(
                title: L("暂未获取到额度数据"),
                detail: claudeCLIQuotaEnabled
                    ? L("用量统计不受影响；登录态或网络恢复后会自动重试。")
                    : L("仅使用 CLI 时，可在「额度与提醒」开启 Claude Code CLI 额度查询。"),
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
            quotaRow(title: L("5h 剩余"), key: "codex5h", pct: 100 - p5, reset: x.r5,
                     tint: Theme.codex, stale: x.p5_stale == true)
        }
        if let pw = x.pw {
            quotaRow(title: L("周剩余"), key: "codexWeek", pct: 100 - pw, reset: x.rw,
                     tint: Theme.codex, stale: x.pw_stale == true)
            cycleSpendRow("codex", reset: x.rw)
        }
        // Reserve 常驻:额度行跟 5h/周排在一起;按模型紧跟额度行,不跟重置卡/plan隔开。
        if let q = x.reserveQuota, let pct = q.usedPercent {
            quotaRow(title: L("Reserve 剩余"), key: "reserve", pct: 100 - pct, detail: L("常规额度外"),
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
                    title: L10n.data(window.title), key: window.id,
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
                Text(quota.device.map { L("额度更新于 %@ · 来自 %@", Fmt.reset(updated), $0) }
                     ?? L("额度更新于 %@", Fmt.reset(updated)))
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
        return store.money.text(r.cost, r.cost_cny)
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

    func quotaRow(title: String, key: String, pct: Double, detail: String? = nil, reset: Int?,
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
                    Text(pct <= 0 ? L("已用尽") : SubscriptionQuotaPresentation.number(pct, key: key, reset: reset, decimal: quotaDecimal) + "%")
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
           let cost = cycle.costLabel(in: store.money) {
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
        if store.claudeQuotaSource == .t3Code {
            HStack(spacing: 5) {
                Image(systemName: hasFreshQuota ? "clock" : "clock.arrow.circlepath")
                    .accessibilityHidden(true)
                Text([t3ClaudeSourceLabel, stat.q_updated.map {
                    hasFreshQuota ? L("更新 %@", Fmt.reset($0)) : L("上次更新 %@", Fmt.reset($0))
                }].compactMap { $0 }.joined(separator: " · "))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            .foregroundStyle(panelTertiary)
        } else if hasFreshQuota {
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

    private var t3ClaudeSourceLabel: String {
        ["T3 Code", store.t3ClaudeInstance?.name].compactMap { $0 }.joined(separator: " · ")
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

    private var footer: some View {
        VStack(spacing: 7) {
            thinDivider
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    updateStatus.fixedSize()
                    Spacer(minLength: 0)
                    footerActions.fixedSize()
                }
                VStack(alignment: .leading, spacing: 5) {
                    updateStatus
                    HStack {
                        Spacer(minLength: 0)
                        footerActions
                    }
                }
            }
        }
    }

    private var updateStatus: some View {
        let count = store.canSelectDeviceScope ? store.peers.count + 1 : 1
        let status = showsAccountQuotas ? store.lastUpdated + " · " + L("%@ 台设备", count) : store.lastUpdated
        return Text(status)
            .font(.system(size: Theme.fontSize(10)))
            .monospacedDigit()
            .foregroundStyle(panelTertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private var footerActions: some View {
        HStack(spacing: 2) {
            KeepAwakeMenu(ka: store.keepAwake)
            IconButton(icon: "arrow.clockwise", label: L("刷新")) {
                DataLoader.requestClaudeQuotaRefresh()
                store.refresh()
            }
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

    /// Generate a multi-tool share card image for the current range.
    private func copyUsageImage() {
        guard let usage = store.usage else { return }
        let ok = UsageShareImage.copyToPasteboard(
            usage: usage,
            range: sel,
            visibility: toolVisibility,
            updated: store.lastUpdated, money: store.money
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
            line: line, range: sel, updated: store.lastUpdated, money: store.money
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
    @AppStorage(AppLanguage.defaultsKey) private var appLanguage = ""
}
