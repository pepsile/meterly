import AppKit
import SwiftUI

struct SettingsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general, tools, menubar, sync

        var id: Self { self }
        var title: String {
            switch self {
            case .general: L("通用")
            case .tools: L("工具卡片")
            case .menubar: L("菜单栏")
            case .sync: L("多设备同步")
            }
        }
    }

    @ObservedObject var store: Store
    @ObservedObject private var cycleDetail = QuotaDetailRepository.shared
    @Environment(\.colorScheme) private var scheme
    let tab: Tab
    var preview = false
    let onViewClaude: () -> Void
    let onRunDiagnostics: () -> Void

    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

    @AppStorage(MainPanelLayout.defaultsKey) private var mainPanelLayout = MainPanelLayout.double.rawValue
    @AppStorage("showClaude") private var showClaude = true
    @AppStorage("showCodex") private var showCodex = true
    @AppStorage("showGemini") private var showGemini = true
    @AppStorage("showZcode") private var showZcode = true
    @AppStorage("showPi") private var showPi = true
    @AppStorage("showDeepSeekHarness") private var showDeepSeekHarness = true
    @AppStorage("showOpenCode") private var showOpenCode = true
    @AppStorage(SubscriptionQuotaPresentation.decimalKey) private var quotaDecimal = false
    @AppStorage(QuotaNotifications.lowKey) private var quotaLow = false
    @AppStorage(QuotaNotifications.fullKey) private var quotaFull = false
    @AppStorage(QuotaNotifications.thresholdsKey) private var quotaThresholds = QuotaAlerts.initial
    @State private var quotaDenied = false
    @State private var quotaDraft = ""
    @AppStorage("claudeCLIQuotaEnabled") private var claudeCLIQuotaEnabled = false
    // Preserve the existing default sources so upgrading does not change the status item.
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
    @ObservedObject private var updater = Updater.shared
    @ObservedObject private var loginItem = (Shot.isOffline || Shot.isPanelPreview) ? Shot.offlineLoginItem : LoginItemManager.shared
    @State private var priceUpdating = false
    @State private var priceResult = ""
    @State private var syncURL = ""
    @State private var syncToken = ""
    @State private var hasSavedSyncToken = false
    @State private var deviceName = ""
    @State private var configuredDeviceID: String?
    @State private var autoSync = false
    @State private var syncInterval = SyncManager.defaultSyncInterval
    @AppStorage("sitReminderOn") private var sitReminderOn = false
    @AppStorage("sitReminderInterval") private var sitReminderInterval = 90
    @AppStorage(MenuBarStyle.defaultsKey) private var menuBarStyle = MenuBarStyle.system.rawValue
    @AppStorage(MenuBarDensity.defaultsKey) private var menuBarDensity = MenuBarDensity.full.rawValue
    @AppStorage(MenuBarContent.defaultsKey) private var menuBarContent = MenuBarContent.quota.rawValue
    @AppStorage(MenuBarCombination.defaultsKey) private var menuBarCombination = MenuBarCombination.initial
    @AppStorage(MenuBarTokenPeriod.defaultsKey) private var menuBarTokenPeriod = MenuBarTokenPeriod.today.rawValue
    @AppStorage("menuBarTokenClaude") private var menuBarTokenClaude = true
    @AppStorage("menuBarTokenCodex") private var menuBarTokenCodex = true
    @AppStorage("menuBarTokenAntigravity") private var menuBarTokenAntigravity = false
    /// 空字符串表示没选过，见 AppLanguage.selected。
    @AppStorage(PanelFontSize.defaultsKey) private var panelFontSize = PanelFontSize.small.rawValue
    @AppStorage(AppLanguage.defaultsKey) private var appLanguage = ""

    @AppStorage(InterfaceAppearance.defaultsKey) private var appearance = InterfaceAppearance.system.rawValue
    @State private var revealSyncToken = false

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch tab {
                    case .general:
                        generalSettings
                    case .tools:
                        toolSettings
                    case .menubar:
                        menuBarSettings
                    case .sync:
                        syncSettings
                    }
                }
                .padding(.bottom, 2)
            }
            .onAppear {
                if preview && tab == .general {
                    reader.scrollTo("maintenance", anchor: .bottom)
                }
            }
        }
        .id(tab)
        .font(.system(size: Theme.fontSize(13)))
        .monospacedDigit()
        .tint(palette.accentFill)
        .foregroundStyle(palette.primary)
        .onAppear(perform: loadSyncSettings)
        .onChange(of: appearance) { _ in
            (NSApp.delegate as? AppDelegate)?.applyInterfaceAppearance()
        }
    }

    private var generalSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            formGroup(L("系统与外观")) {
                formRow(L("登录时启动"), caption: loginItem.requiresApproval ? L("需要在系统设置中允许") : loginItem.errorMessage) {
                    if loginItem.requiresApproval {
                        settingsActionButton(title: L("打开设置")) {
                            loginItem.openSystemSettings()
                        }
                    }
                    toggle(L("登录时启动"), Binding(
                        get: { loginItem.enabled }, set: { loginItem.setEnabled($0) }
                    ))
                }
                rule
                formRow(L("界面外观")) {
                    segment(L("界面外观"), selection: $appearance) {
                        ForEach(InterfaceAppearance.allCases) { item in
                            Text(item.label).tag(item.rawValue)
                        }
                    }
                    .frame(width: 215)
                }
                rule
                formRow(L("语言")) {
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
                    .frame(width: 150)
                }
                rule
                formRow(L("字体大小")) {
                    segment(L("字体大小"), selection: $panelFontSize) {
                        Text(L("标准")).tag(PanelFontSize.small.rawValue)
                        Text(L("偏大")).tag(PanelFontSize.large.rawValue)
                    }
                    .frame(width: 120)
                }
            }

            formGroup(L("额度与提醒"), actionTitle: L("查看 Claude 卡片"), action: onViewClaude) {
                claudeQuotaSettings
                rule
                quotaAlertSettings
                rule
                formRow(L("久坐提醒")) {
                    if sitReminderOn {
                        segment(L("间隔"), selection: $sitReminderInterval) {
                            ForEach([45, 60, 90], id: \.self) { minutes in
                                Text("\(minutes)m").tag(minutes)
                            }
                        }
                        .frame(width: 136)
                        .onChange(of: sitReminderInterval) { _ in store.sitReminder.updateRunning() }
                        settingsActionButton(title: L("测试提醒")) {
                            store.sitReminder.testPing()
                        }
                    }
                    toggle(L("久坐提醒"), $sitReminderOn)
                        .onChange(of: sitReminderOn) { _ in store.sitReminder.updateRunning() }
                }
                .help(L("基于系统空闲判断连续用机时长,看视频或开会不操作会被当作离开。"))
            }

            formGroup(L("维护与版本")) {
                formRow(L("模型价格表"), caption: priceResult.isEmpty ? nil : priceResult) {
                    if priceUpdating { ProgressView().controlSize(.small) }
                    settingsActionButton(title: L("查漏补缺")) {
                        runPriceUpdate("--update-unknown", L("查漏补缺中…"))
                    }
                    .disabled(priceUpdating)
                    settingsActionButton(title: L("全量更新")) {
                        runPriceUpdate("--update-prices", L("全量更新中…"))
                    }
                    .disabled(priceUpdating)
                }
                rule
                formRow("Meterly", caption: "\(AppVersion.releaseTag) (\(Self.buildVersion))") {
                    updateControl
                }
                .help(Updater.isLocalBuild ? L("本地验证版不自动检查，可手动检查") : L("启动时自动检查，也可在这里手动检查"))
                rule
                formRow(L("采集与额度诊断")) {
                    settingsActionButton(title: L("运行诊断"), action: onRunDiagnostics)
                }
            }
            .id("maintenance")
        }
    }

    private var toolSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            formGroup(L("主面板")) {
                formRow(L("卡片布局")) {
                    segment(L("卡片布局"), selection: $mainPanelLayout) {
                        ForEach(MainPanelLayout.allCases) { layout in
                            Text(layout.label).tag(layout.rawValue)
                        }
                    }
                    .frame(width: 130)
                }
            }

            let tools: [(id: String, label: String, tint: Color, isOn: Binding<Bool>)] = [
                ("codex", "Codex", Theme.codex, $showCodex),
                ("claude", "Claude Code", Theme.claude, $showClaude),
                ("gemini", "Gemini / Antigravity", Theme.gemini, $showGemini),
                ("deepseek_harness", "DeepSeek Harness", Theme.deepseekHarness, $showDeepSeekHarness),
                ("pi", "Pi Coding Agent", Theme.pi, $showPi),
                ("opencode", "OpenCode", Theme.opencode, $showOpenCode),
                ("zcode", "ZCode", Theme.zcode, $showZcode),
            ]
            let monthly = monthlyToolLines
            let enabled = tools.filter { $0.isOn.wrappedValue }.count
            formGroup(L("主面板显示的工具"), note: L("已启用 %@ / %@", enabled, tools.count)) {
                ForEach(tools, id: \.id) { tool in
                    if tool.id != tools.first?.id { rule }
                    let lines = monthly[tool.id] ?? []
                    formRow(tool.label, caption: monthlyCaption(lines), marker: tool.tint) {
                        toggle(tool.label, tool.isOn)
                    }
                }
            }
        }
        .onChange(of: showGemini) { enabled in
            SyncManager.setAntigravityQuotaEnabled(enabled)
            store.refresh()
        }
    }

    private var monthlyToolLines: [String: [UsageSummaryBuilder.Line]] {
        guard let usage = store.usage else { return [:] }
        return Dictionary(grouping: UsageSummaryBuilder.toolLines(usage: usage, range: .month, visibility: .allVisible)) {
            // Reserve is included in the Codex card's totals.
            $0.id == "codex_reserve" ? "codex" : $0.id
        }
    }

    private func monthlyCaption(_ lines: [UsageSummaryBuilder.Line]) -> String? {
        guard store.usage != nil else { return nil }
        guard !lines.isEmpty else { return L("本月暂无用量") }
        let total = UsageSummaryBuilder.totals(for: lines)
        return L("本月 %@ · %@", Fmt.human(total.tokens), nativeMoney(total.cost, total.cost_cny))
    }

    private var menuBarSettings: some View {
        let content = MenuBarContent(rawValue: menuBarContent) ?? .quota
        let tokens = content == .tokens
        let combined = content == .combined
        return VStack(alignment: .leading, spacing: 18) {
            menuBarArtwork(MenuBarStyle(rawValue: menuBarStyle) ?? .system)
                .frame(maxWidth: .infinity, minHeight: 46)
                .modifier(InsetSurface())

            formGroup(L("显示方式")) {
                formRow(L("显示内容")) {
                    segment(L("显示内容"), selection: $menuBarContent) {
                        ForEach(MenuBarContent.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .frame(width: 245)
                }
                rule
                formRow(L("信息密度")) {
                    segment(L("信息密度"), selection: $menuBarDensity) {
                        ForEach(MenuBarDensity.allCases) {
                            Text($0.label(for: content)).tag($0.rawValue)
                        }
                    }
                    .frame(width: 230)
                }
                if tokens {
                    rule
                    formRow(L("用量范围")) {
                        segment(L("用量范围"), selection: $menuBarTokenPeriod) {
                            ForEach(MenuBarTokenPeriod.allCases) { Text($0.label).tag($0.rawValue) }
                        }
                        .frame(width: 205)
                    }
                }
                rule
                HStack(spacing: 8) {
                    ForEach(MenuBarStyle.allCases, content: menuBarStyleTile)
                }
                .padding(10)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L("菜单栏样式"))
            }
            if combined {
                formGroup(L("组合")) {
                    ForEach(MenuBarCombination.allCases, id: \.rawValue) { item in
                        if item != .quota { rule }
                        formRow(item.label) {
                            toggle(item.label, Binding(
                                get: { menuBarCombination & item.rawValue != 0 },
                                set: { enabled in
                                    if enabled { menuBarCombination |= item.rawValue }
                                    else { menuBarCombination &= ~item.rawValue }
                                }
                            ))
                        }
                    }
                }
            }
            if tokens {
                formGroup(L("用量来源")) {
                    ForEach(MenuBarTokenSource.allCases) { source in
                        if source != MenuBarTokenSource.allCases.first { rule }
                        formRow(source.label, marker: source.themeColor) {
                            toggle(source.label, menuBarTokenBinding(source))
                        }
                    }
                }
                Text(L("双用量按顺序显示前两项，单用量显示用量最大的工具。鼠标悬停可看工具、范围和精确 Token 数；全部关闭时只留图标。"))
                Text(L("今日沿用卡片的统计范围。本周期按实际额度重置时间统计：Claude、Codex 为周周期，Antigravity 按各账号窗口。没有匹配的周期记录时显示「—」。"))
                if menuBarTokenAntigravity {
                    Text(L("Gemini / Antigravity 的今日用量包含 Gemini CLI；本周期为 Antigravity 各周额度池的本机用量合计。"))
                }
            } else if !combined || menuBarCombination & MenuBarCombination.quota.rawValue != 0 {
                VStack(alignment: .leading, spacing: 8) {
                    groupTitle(L("额度来源"), note: combined ? L("单额度显示剩余最少的一项。") : menuBarQuotaHint)
                    quotaGroup("Claude", tint: Theme.claude, sources: [.claude5h, .claudeWeek, .claudeFable])
                    quotaGroup("Codex", tint: Theme.codex, sources: [.codex5h, .codexWeek])
                    quotaGroup("Antigravity", tint: Theme.gemini, sources: [
                        .antigravityGemini5h, .antigravityClaudeGPT5h, .antigravityGeminiWeek,
                        .antigravityClaudeGPTWeek, .antigravityArgonWeek
                    ])
                }
                if !combined {
                    Text(L("双额度按顺序显示前两项，单额度显示剩余最少的一项。悬停图标可查看额度窗口；读数过期时变淡，重置后显示「—」。"))
                }
            }
        }
        .font(.system(size: Theme.fontSize(11)))
        .foregroundStyle(palette.secondary)
        .onChange(of: menuBarStyle) { _ in refreshMenuBar() }
        .onChange(of: menuBarDensity) { _ in refreshMenuBar() }
        .onChange(of: menuBarQuotaDigest) { _ in refreshMenuBar() }
        .onChange(of: menuBarCombination) { _ in refreshMenuBar() }
        .onChange(of: menuBarContent) { _ in refreshMenuBar() }
        .onChange(of: menuBarTokenPeriod) { _ in refreshMenuBar() }
        .onChange(of: menuBarTokenDigest) { _ in refreshMenuBar() }
    }

    private func quotaGroup(_ name: String, tint: Color, sources: [MenuBarQuotaSource]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Circle().fill(tint).frame(width: 6, height: 6)
                Text(name).fontWeight(.semibold)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(palette.sunken)
            ForEach(sources) { source in
                rule
                formRow(source.label) {
                    if let usage = store.usage {
                        let reading = source.reading(in: usage)
                        if let used = reading.value {
                            let reset = SubscriptionQuotaPresentation.hasResetSinceReading(
                                stale: reading.stale == true, reset: source.reset(in: usage))
                            Text(reset ? "—" : L("剩 %@%%", SubscriptionQuotaPresentation.number(100 - used, key: source.antigravityWindowID ?? source.id, reset: source.reset(in: usage))))
                                .font(.system(size: Theme.fontSize(11)))
                                .foregroundStyle(palette.tertiary)
                        } else if store.claudeQuotaSource == .t3Code &&
                                  (source == .claude5h || source == .claudeWeek) {
                            Text("—")
                                .font(.system(size: Theme.fontSize(11)))
                                .foregroundStyle(palette.tertiary)
                        }
                    }
                    toggle(source.label, menuBarQuotaBinding(source))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .modifier(InsetSurface(radius: 11))
    }

    private func menuBarArtwork(_ style: MenuBarStyle) -> some View {
        Image(nsImage: MenuBarTitleRenderer.render(
            style: style,
            density: MenuBarDensity(rawValue: menuBarDensity) ?? .full,
            keepAwake: store.keepAwake.active,
            metrics: AppDelegate.menuBarMetrics(store: store, detail: cycleDetail.payload)
        ))
        .resizable().scaledToFit().frame(maxHeight: 18)
        .foregroundStyle(palette.primary)
        .accessibilityHidden(true)
    }

    private func menuBarStyleTile(_ style: MenuBarStyle) -> some View {
        let selected = menuBarStyle == style.rawValue
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button { menuBarStyle = style.rawValue } label: {
            VStack(spacing: 6) {
                menuBarArtwork(style)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.sunken, in: RoundedRectangle(cornerRadius: 5))
                Text(style.label)
                    .font(.system(size: Theme.fontSize(11.5), weight: selected ? .semibold : .medium))
            }
            .frame(maxWidth: .infinity, minHeight: 66)
            .background(selected ? palette.selection : palette.sunken, in: shape)
            .overlay { shape.strokeBorder(selected ? palette.accent : .clear, lineWidth: 1) }
            .foregroundStyle(selected ? palette.accent : palette.secondary)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func refreshMenuBar() {
        (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
    }

    private var syncSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            formGroup(nil) {
                formRow(L("启用多设备同步"), caption: L("合并多台设备上的用量统计")) {
                    toggle(L("启用多设备同步"), $store.syncEnabled)
                        .disabled(store.syncing)
                        .onChange(of: store.syncEnabled) { on in
                            if on && autoSync {
                                store.startAutoSync(minutes: syncInterval)
                            } else {
                                store.stopAutoSync()
                            }
                            store.applyDisplayMode()
                            store.refresh()
                        }
                }
            }
            if store.syncEnabled {
                formGroup(L("连接配置")) {
                    formRow(L("设备名")) {
                        TextField(L("设备名"), text: $deviceName)
                            .modifier(ConnectionFieldStyle(scheme: scheme))
                            .disabled(store.syncing || configuredDeviceID != nil)
                            .frame(width: 225)
                    }
                    rule
                    formRow(L("服务器地址")) {
                        TextField(L("服务器地址"), text: $syncURL, prompt: Text("https://"))
                            .modifier(ConnectionFieldStyle(scheme: scheme))
                            .onChange(of: syncURL) { _ in if !preview { updateSavedSyncToken() } }
                            .disabled(store.syncing)
                            .frame(width: 225)
                    }
                    rule
                    formRow(L("访问密钥")) {
                        let prompt = Text(hasSavedSyncToken ? L("已保存") : L("访问密钥"))
                        Group {
                            if revealSyncToken {
                                TextField(L("访问密钥"), text: $syncToken, prompt: prompt)
                            } else {
                                SecureField(L("访问密钥"), text: $syncToken, prompt: prompt)
                            }
                        }
                        .modifier(ConnectionFieldStyle(scheme: scheme))
                        .disabled(store.syncing)
                        .frame(width: 180)
                        Button(revealSyncToken ? L("隐藏") : L("显示")) { revealSyncToken.toggle() }
                            .buttonStyle(PopoverButtonStyle())
                            .disabled(syncToken.isEmpty || store.syncing)
                    }
                    rule
                    formRow(L("自动同步")) {
                        if autoSync {
                            segment(L("同步间隔"), selection: $syncInterval) {
                                ForEach(SyncManager.supportedSyncIntervals, id: \.self) { minutes in
                                    Text(L("%@ 分钟", minutes)).tag(minutes)
                                }
                            }
                            .frame(width: 172)
                            .disabled(store.syncing)
                        }
                        toggle(L("自动同步"), $autoSync).disabled(store.syncing)
                    }
                    rule
                    formRow(store.syncStatus, marker: store.syncStatus.isEmpty ? nil :
                                (store.syncSucceeded == false ? .orange : palette.ok)) {
                        HStack(spacing: 6) {
                            Button(L("保存")) {
                                if saveSync() {
                                    store.syncSucceeded = true
                                    store.syncStatus = L("同步设置已保存")
                                    store.syncDetail = ""
                                    store.refresh()
                                }
                            }
                            .buttonStyle(PopoverButtonStyle())
                            Button(store.syncing ? L("同步中") : L("立即同步")) {
                                if saveSync() { store.doSync() }
                            }
                            .buttonStyle(PopoverButtonStyle(prominent: true))
                        }
                        .disabled(store.syncing || syncURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .help(store.syncDetail)

                    if !store.peerLoadIssues.isEmpty {
                        rule
                        formRow(L("有 %@ 个设备快照读取异常", store.peerLoadIssues.count), marker: .orange) {}
                            .help(store.peerLoadIssues.map(\.summary).joined(separator: "\n"))
                    }
                }
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let rows = DeviceOverview.ranked(localName: store.localDeviceName, local: store.localUsage,
                                                     lastSync: store.localLastSync, peers: store.peers, now: context.date)
                    formGroup(L("已同步设备 · 今日 Token")) {
                        ForEach(Array(rows.enumerated()), id: \.element.name) { rank, row in
                            if rank > 0 { rule }
                            deviceRow(row, now: context.date)
                        }
                        if store.peers.isEmpty {
                            rule
                            formRow(L("等待其他设备…")) {}
                        }
                    }
                }
            }
        }
    }

    private func deviceRow(_ row: DeviceOverview, now: Date) -> some View {
        let status = row.lastSync.map { DeviceStatus(lastSync: $0, now: now) }
        let relative = row.lastSync.map { RelativeSyncTime.formatted(date: $0, relativeTo: now) }
        let details = [row.isLocal ? L("本机") : nil, row.platform.isEmpty ? L("未知") : row.platform,
                       row.version.map { "v" + $0 } ?? L("版本未知"), status?.label, relative ?? L("尚未同步")]
        var warnings: [String] = []
        if row.outdated { warnings.append(L("采集器版本落后")) }
        if row.failed || (row.isLocal && store.loadError != nil) { warnings.append(L("采集失败")) }
        if row.today?.invalid == true || (row.lastSync?.timeIntervalSince(now) ?? 0) > 300 ||
            store.peerLoadIssues.contains(where: { $0.file == row.name + ".json" }) {
            warnings.append(L("数据异常"))
        }
        return formRow(row.name, caption: details.compactMap { $0 }.joined(separator: " · "), deviceStatus: status) {
            VStack(alignment: .trailing, spacing: 2) {
                if let today = row.today, !today.invalid {
                    Text(Fmt.human(today.tokens) + String(format: " · %.1f%%", row.share * 100))
                        .foregroundStyle(palette.primary)
                    Text(today.cost).foregroundStyle(palette.secondary)
                } else {
                    Text("—")
                }
                if !warnings.isEmpty {
                    Text(warnings.joined(separator: " · ")).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: Theme.fontSize(11))).monospacedDigit()
        }
    }

    private func loadSyncSettings() {
        guard !Shot.isOffline, !preview else {
            if preview {
                deviceName = "Preview Mac"
                syncURL = "https://sync.example.test"
                hasSavedSyncToken = true
                autoSync = true
            }
            return
        }
        loginItem.refresh()
        let cfg = store.syncManager.config
        configuredDeviceID = cfg.flatMap { SyncManager.validDeviceID($0.device_id) }
        let hostname = ProcessInfo.processInfo.hostName.components(separatedBy: ".").first
        let savedName = UserDefaults.standard.string(forKey: "deviceName")
        deviceName = configuredDeviceID ?? savedName.flatMap { $0.isEmpty ? nil : $0 } ?? hostname ?? "mac"
        syncURL = cfg?.sync_url ?? ""
        updateSavedSyncToken()
        autoSync = cfg?.auto_sync ?? false
        syncInterval = SyncManager.normalizedSyncInterval(cfg?.sync_interval)
    }

    private var rule: some View { Rectangle().fill(palette.rule).frame(height: 0.5) }

    private func groupTitle(_ title: String, note: String?,
                            actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack {
            Text(title).fontWeight(.semibold)
            Spacer()
            if let note { Text(note).foregroundStyle(palette.tertiary) }
            if let actionTitle, let action { settingsActionButton(title: actionTitle, action: action) }
        }
        .font(.system(size: Theme.fontSize(11.5)))
        .foregroundStyle(palette.secondary)
        .padding(.horizontal, 4)
    }

    private func formGroup<Content: View>(
        _ title: String?, note: String? = nil, actionTitle: String? = nil, action: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title { groupTitle(title, note: note, actionTitle: actionTitle, action: action) }
            VStack(alignment: .leading, spacing: 0, content: content)
                .modifier(InsetSurface(radius: 11))
        }
    }

    @ViewBuilder
    private var claudeQuotaSettings: some View {
        formRow(L("Claude 额度来源")) {
            segment(L("Claude 额度来源"), selection: Binding(
                get: { store.claudeQuotaSource }, set: store.setClaudeQuotaSource
            )) {
                Text(L("Claude 登录")).tag(ClaudeQuotaSource.claudeLogin)
                Text("T3 Code").tag(ClaudeQuotaSource.t3Code)
            }
            .frame(width: 200)
        }
        rule
        if store.claudeQuotaSource == .claudeLogin {
            formRow(L("Claude Code CLI 额度查询"), caption: L("Desktop 缓存不可用时使用本地 CLI 登录态查询")) {
                toggle(L("Claude Code CLI 额度查询"), $claudeCLIQuotaEnabled)
                    .onChange(of: claudeCLIQuotaEnabled) { _ in store.refresh() }
            }
            .help(L("默认关闭。开启后仅在 Claude Desktop 缓存不可用时，使用 Claude Code CLI 已有登录态向 Anthropic 查询 5h、周及模型额度，并缓存 5 分钟。登录 Token 只在内存中使用，不写入 Meterly 文件。"))
        } else {
            if store.t3ClaudeInstances.count > 1 {
                formRow(L("T3 Claude 实例")) {
                    Picker(L("T3 Claude 实例"), selection: Binding(
                        get: { store.t3ClaudeInstanceID }, set: store.selectT3ClaudeInstance
                    )) {
                        ForEach(store.t3ClaudeInstances) { instance in
                            Text(instance.name).tag(instance.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }
            } else if let instance = store.t3ClaudeInstance {
                formRow(L("T3 Claude 实例")) {
                    Text(instance.name).foregroundStyle(palette.secondary)
                }
            }
            if let instance = store.t3ClaudeInstance {
                rule
                formRow(L("与 Claude 登录共用额度历史"), caption: L("仅在此实例使用同一份 Claude 订阅时开启。")) {
                    toggle(L("与 Claude 登录共用额度历史"), Binding(
                        get: { store.sharedClaudeHistoryInstanceID == instance.id },
                        set: { store.setClaudeHistorySharing($0, for: instance.id) }
                    ))
                }
            }
            if store.t3ClaudeInstance?.hasReading != true {
                if store.t3ClaudeInstance != nil { rule }
                formRow(store.t3ClaudeStatus, caption: store.t3ClaudeHint) {}
            }
        }
    }

    private func permissionBinding(_ enabled: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { enabled.wrappedValue }, set: { value in
            guard value else { enabled.wrappedValue = false; return }
            QuotaNotifications.request { granted in
                quotaDenied = !granted
                enabled.wrappedValue = granted
            }
        })
    }

    @ViewBuilder
    private var quotaAlertSettings: some View {
        formRow(L("剩余额度显示一位小数")) {
            toggle(L("剩余额度显示一位小数"), $quotaDecimal)
                .onChange(of: quotaDecimal) { _ in refreshMenuBar() }
        }
        rule
        formRow(L("低额度提醒")) {
            toggle(L("低额度提醒"), permissionBinding($quotaLow))
        }
        if quotaLow {
            rule
            let levels = QuotaAlerts.parse(quotaDraft)
            formRow(L("提醒阈值（%）"), caption: levels == nil ? L("输入 1–99 的整数，用逗号分隔") : nil) {
                TextField(QuotaAlerts.initial, text: $quotaDraft)
                    .frame(width: 105)
                    .onAppear { quotaDraft = quotaThresholds }
                settingsActionButton(title: L("保存")) {
                    guard let levels else { return }
                    quotaThresholds = levels.map(String.init).joined(separator: ",")
                    quotaDraft = quotaThresholds
                }
                .disabled(levels == nil || quotaDraft == quotaThresholds)
            }
        }
        rule
        formRow(L("额度回满提醒"), caption: quotaDenied ? L("请在系统设置中允许通知") : nil) {
            toggle(L("额度回满提醒"), permissionBinding($quotaFull))
        }
    }

    private func formRow<Control: View>(
        _ title: String, caption: String? = nil, marker: Color? = nil, deviceStatus: DeviceStatus? = nil,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 9) {
            if let deviceStatus { deviceStatus.dot }
            if let marker { Circle().fill(marker).frame(width: 6, height: 6) }
            VStack(alignment: .leading, spacing: 2) {
                if !title.isEmpty {
                    Text(title).font(.system(size: Theme.fontSize(13))).foregroundStyle(palette.primary)
                }
                if let caption {
                    Text(caption)
                        .font(.system(size: Theme.fontSize(11)))
                        .foregroundStyle(palette.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 5)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(minHeight: 40)
    }

    private func segment<Value: Hashable, Options: View>(
        _ title: String, selection: Binding<Value>, @ViewBuilder options: () -> Options
    ) -> some View {
        Picker(title, selection: selection, content: options)
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
    }

    private func toggle(_ title: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .labelsHidden()
            .toggleStyle(SettingsSwitchStyle())
    }

    private func settingsActionButton(title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(PopoverButtonStyle())
    }

    private static var buildVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "TokeiBuildDate") as? String ?? L("未打包")
    }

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

    /// The source hint reflects renderable quota windows so it matches the status item.
    private var menuBarQuotaSelectedSources: [MenuBarQuotaSource] {
        MenuBarQuotaSource.allCases.filter {
            guard menuBarQuotaBinding($0).wrappedValue else { return false }
            guard let usage = store.usage else { return true }
            return $0.isRenderable(in: usage)
        }
    }

    /// A single change observer refreshes the status item for every source toggle.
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

    @ViewBuilder
    private var updateControl: some View {
        switch updater.state {
        case .idle:
            settingsActionButton(title: L("检查更新")) {
                updater.checkForUpdate(userInitiated: true)
            }
        case .checking:
            HStack(spacing: 5) {
                ProgressView().controlSize(.small)
                Text(L("正在检查"))
            }
            .font(.system(size: Theme.fontSize(9), weight: .medium))
            .foregroundStyle(palette.tertiary)
        case .upToDate:
            Label(L("已是最新版本"), systemImage: "checkmark.circle.fill")
                .font(.system(size: Theme.fontSize(9), weight: .medium))
                .foregroundStyle(.green)
        case .available(let tag, _, _):
            settingsActionButton(title: L("升级到 %@", tag)) {
                updater.performUpdate()
            }
        case .downloading(let progress):
            Text(L("下载中 %@%%", Int(progress * 100)))
                .font(.system(size: Theme.fontSize(9), weight: .medium, design: .monospaced))
                .foregroundStyle(palette.secondary)
        case .installing:
            HStack(spacing: 5) {
                ProgressView().controlSize(.small)
                Text(L("正在安装"))
            }
            .font(.system(size: Theme.fontSize(9), weight: .medium))
            .foregroundStyle(palette.secondary)
        case .failed(let message):
            VStack(alignment: .trailing, spacing: 3) {
                settingsActionButton(title: L("重试")) {
                    updater.checkForUpdate(userInitiated: true)
                }
                Text(message)
                    .font(.system(size: Theme.fontSize(8)))
                    .foregroundStyle(.red.opacity(0.85))
                    .lineLimit(2)
            }
        }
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
            revealSyncToken = false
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
        UserDefaults.standard.set(device, forKey: "deviceName")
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

}

private struct ConnectionFieldStyle: ViewModifier {
    let scheme: ColorScheme

    func body(content: Content) -> some View {
        let palette = PopoverPalette(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: 6)
        content
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(.system(size: Theme.fontSize(11.5), design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(palette.sunken, in: shape)
            .overlay { shape.strokeBorder(palette.rule, lineWidth: 0.5).allowsHitTesting(false) }
    }
}

private struct SettingsSwitchStyle: ToggleStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let palette = PopoverPalette(scheme: scheme)
        Button {
            configuration.isOn.toggle()
        } label: {
            Capsule()
                .fill(configuration.isOn ? palette.accentFill : palette.sunken)
                .overlay { Capsule().strokeBorder(palette.rule, lineWidth: 0.75) }
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).shadow(color: .black.opacity(0.16), radius: 1, y: 0.5)
                        .frame(width: 16, height: 16)
                        .padding(2)
                }
                .frame(width: 34, height: 20)
                .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}
