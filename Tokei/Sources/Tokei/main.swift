import AppKit
import SwiftUI
import Combine
import ServiceManagement

final class Store: ObservableObject {
    @Published var usage: Usage?
    @Published var localUsage: Usage?
    @Published var allDevicesUsage: Usage?
    @Published var lastUpdated: String = L("加载中…")
    @Published var loadError: String?
    @Published var peers: [PeerDevice] = []
    @Published private(set) var deviceScope: DeviceScope
    @Published private(set) var localLastSync: Date?
    @Published var syncing = false
    @Published var syncStatus = ""
    @Published var syncSucceeded: Bool?
    @Published var syncDetail = ""
    @Published var syncFailStreak = 0
    @Published var peerLoadIssues: [PeerLoadIssue] = []
    // popover 的视图树启动时建好后就不再释放,面板关上也还活着。
    // 动画类视图得靠这个标志判断自己是不是真的能被看见。
    @Published var popoverVisible = false
    /// 正在跑刷新。空态卡片靠它区分「这个区间真没用量」和「还没刷出来」——
    /// 两者长得一模一样，但一个是结论，一个只是还没轮到。
    @Published var isRefreshing = false

    lazy var syncManager = SyncManager()
    let quotaHistory: QuotaHistoryStore
    @Published private(set) var exchangeRate: ExchangeRate?
    @Published private(set) var rateLoading = false
    private var nextRateAttempt = Date.distantPast
    @Published var displayCurrency: DisplayCurrency {
        didSet {
            defaults.set(displayCurrency.rawValue, forKey: DisplayCurrency.key)
            if !offline { (NSApp.delegate as? AppDelegate)?.updateStatusTitle() }
        }
    }
    var money: DisplayMoney { DisplayMoney(currency: displayCurrency, rate: exchangeRate?.value) }

    @Published var quotaTabs: QuotaTabs {
        didSet { quotaTabs.save(to: defaults) }
    }
    private let offline: Bool
    @Published private(set) var claudeQuotaSource: ClaudeQuotaSource
    @Published private(set) var t3ClaudeInstances: [T3ClaudeQuota.Instance] = []
    @Published private(set) var t3ClaudeInstanceID: String
    @Published private(set) var sharedClaudeHistoryInstanceID: String?
    @Published private(set) var t3ClaudeDidRead = false
    private var t3ClaudeReading = false
    private let defaults: UserDefaults
    let keepAwake = KeepAwake()
    let sitReminder = SitReminder()
    var autoSyncTimer: Timer?
    private var autoSyncStartupWorkItem: DispatchWorkItem?

    @AppStorage("syncEnabled") var syncEnabled = false

    private var retryCount = 0
    private var refreshInFlight = false { didSet { isRefreshing = refreshInFlight } }
    private var refreshPending = false
    private var dashboardPrewarmStarted = false
    private var quotaDetailPrewarmPending = false
    /// 上一次刷新开跑的时刻。调度按它算间隔，所以「面板打开顺手刷的那次」
    /// 也算数，不会开完面板立刻又被定时器刷一遍。
    private(set) var lastRefreshStartedAt = Date.distantPast
    /// 上一次刷新实际耗时。间隔要按它退避——扫描在数据量大的机器上可能十几秒，
    /// 固定 10 秒会让刷新首尾相接，还会和自己抢扫描缓存的文件锁，越刷越慢。
    private(set) var lastRefreshDuration: TimeInterval = 0

    init(offline: Bool = false, defaults: UserDefaults? = nil, quotaHistoryURL: URL? = nil) {
        self.offline = offline
        let preferences = defaults ?? .standard
        self.defaults = preferences
        displayCurrency = DisplayCurrency.load(preferences)
        exchangeRate = ExchangeRate.load(preferences)
        quotaTabs = QuotaTabs(preferences)
        claudeQuotaSource = preferences.string(forKey: ClaudeQuotaSource.defaultsKey)
            .flatMap(ClaudeQuotaSource.init(rawValue:)) ?? .claudeLogin
        t3ClaudeInstanceID = preferences.string(forKey: ClaudeQuotaSource.instanceDefaultsKey) ?? ""
        sharedClaudeHistoryInstanceID = preferences.string(forKey: ClaudeQuotaSource.sharedHistoryInstanceDefaultsKey)
        deviceScope = offline ? .all : DeviceScope.load(from: preferences)
        localLastSync = preferences.object(forKey: "localLastSync") as? Date
        if let defaults {
            _syncEnabled = AppStorage(wrappedValue: false, "syncEnabled", store: defaults)
        }
        quotaHistory = offline ? QuotaHistoryStore(
            fileURL: quotaHistoryURL ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("tokei-shot-\(UUID().uuidString)/quota_history.json")
        ) : .shared
    }

    var canSelectDeviceScope: Bool { syncEnabled && !peers.isEmpty }

    var effectiveDeviceScope: DeviceScope {
        deviceScope.effective(syncEnabled: syncEnabled, peerIDs: peers.map(\.deviceId))
    }

    var scopedLedgerDeviceKey: String? {
        // The collector can retain peer ledgers after sync is turned off.
        canSelectDeviceScope ? effectiveDeviceScope.ledgerDeviceKey : DeviceScope.localLedgerKey
    }

    var scopedPeers: [PeerDevice] {
        guard syncEnabled else { return [] }
        switch effectiveDeviceScope {
        case .all: return peers
        case .local: return []
        case .peer(let id): return peers.filter { $0.deviceId == id }
        }
    }

    var localDeviceName: String {
        let configuredName = offline ? nil : syncManager.config?.device_id
        if let configuredName, !configuredName.isEmpty { return configuredName }
        if let savedName = defaults.string(forKey: "deviceName"), !savedName.isEmpty { return savedName }
        return Host.current().localizedName ?? L("本机")
    }

    func selectDeviceScope(_ scope: DeviceScope, updateStatusTitle: Bool = true) {
        guard deviceScope != scope else { return }
        defaults.set(scope.preference, forKey: DeviceScope.defaultsKey)
        deviceScope = scope
        applyDisplayMode(updateStatusTitle: updateStatusTitle)
    }

    func usageForDisplay(_ usage: Usage?) -> Usage? {
        guard claudeQuotaSource == .t3Code, var displayed = usage else { return usage }
        let instance = t3ClaudeInstance
        let now = Date()
        let checkedAt = instance?.checkedAt
        func stale(_ reading: T3ClaudeQuota.Reading?) -> Bool? {
            guard let reading, let checkedAt else { return nil }
            return reading.isStale(checkedAt: checkedAt, now: now)
        }
        displayed.claude.q5 = instance?.session?.usedPercent
        displayed.claude.q7 = instance?.weekly?.usedPercent
        displayed.claude.qf = instance?.fable?.usedPercent
        displayed.claude.q5_reset = instance?.session?.resetsAt.map { Int($0.timeIntervalSince1970) }
        displayed.claude.q7_reset = instance?.weekly?.resetsAt.map { Int($0.timeIntervalSince1970) }
        displayed.claude.qf_reset = instance?.fable?.resetsAt.map { Int($0.timeIntervalSince1970) }
        displayed.claude.q5_stale = stale(instance?.session)
        displayed.claude.q7_stale = stale(instance?.weekly)
        displayed.claude.qf_stale = stale(instance?.fable)
        displayed.claude.q_updated = instance?.hasReading == true ? checkedAt.map { Int($0.timeIntervalSince1970) } : nil
        return displayed
    }

    var t3ClaudeInstance: T3ClaudeQuota.Instance? {
        t3ClaudeInstances.first { $0.id == t3ClaudeInstanceID }
    }

    var t3ClaudeStatus: String {
        if !t3ClaudeDidRead { return L("正在读取 T3 Claude 实例…") }
        if t3ClaudeInstance == nil { return L("未检测到 T3 Claude 实例") }
        return L("等待 T3 的额度数据")
    }

    var t3ClaudeHint: String? {
        if !t3ClaudeDidRead { return nil }
        if t3ClaudeInstance == nil { return L("在本机 T3 Code 中启用一个 Claude 实例") }
        return L("在 T3 中用此 Claude 实例完成一轮对话")
    }

    func setClaudeQuotaSource(_ source: ClaudeQuotaSource) {
        guard source != claudeQuotaSource else { return }
        defaults.set(source.rawValue, forKey: ClaudeQuotaSource.defaultsKey)
        claudeQuotaSource = source
        t3ClaudeInstances = []
        t3ClaudeDidRead = false
        applyDisplayMode()
        if source == .t3Code {
            refreshT3ClaudeQuota()
        } else {
            refresh()
        }
    }

    func selectT3ClaudeInstance(_ id: String) {
        guard id != t3ClaudeInstanceID, t3ClaudeInstances.contains(where: { $0.id == id }) else { return }
        t3ClaudeInstanceID = id
        defaults.set(id, forKey: ClaudeQuotaSource.instanceDefaultsKey)
        applyDisplayMode()
    }

    func setClaudeHistorySharing(_ enabled: Bool, for instanceID: String) {
        guard claudeQuotaSource == .t3Code, t3ClaudeInstance?.id == instanceID else { return }
        if !enabled && sharedClaudeHistoryInstanceID != instanceID { return }
        let sharedID = enabled ? instanceID : nil
        defaults.set(sharedID, forKey: ClaudeQuotaSource.sharedHistoryInstanceDefaultsKey)
        sharedClaudeHistoryInstanceID = sharedID
    }

    private func refreshT3ClaudeQuota() {
        guard !offline, claudeQuotaSource == .t3Code, !t3ClaudeReading else { return }
        t3ClaudeReading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let instances = T3ClaudeQuota.read()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.t3ClaudeReading = false
                guard self.claudeQuotaSource == .t3Code else { return }
                self.t3ClaudeDidRead = true
                self.t3ClaudeInstances = instances
                if self.t3ClaudeInstance == nil,
                   let next = instances.first(where: { $0.id == "claudeAgent" }) ?? instances.first {
                    self.selectT3ClaudeInstance(next.id)
                } else {
                    self.applyDisplayMode()
                }
            }
        }
    }

    func applyDisplayMode(updateStatusTitle: Bool = true) {
        let accountUsage = (syncEnabled ? allDevicesUsage : nil) ?? localUsage
        let displayed: Usage?
        switch effectiveDeviceScope {
        case .all:
            displayed = accountUsage
        case .local:
            displayed = accountUsage?.replacingRanges(with: localUsage)
        case .peer(let id):
            let peerUsage = peers.first { $0.deviceId == id }.map { SyncManager.alignedUsage(for: $0) }
            displayed = accountUsage?.replacingRanges(with: peerUsage) ?? peerUsage
        }
        usage = usageForDisplay(displayed)
        if !offline, let usage {
            let source = claudeQuotaSource == .t3Code ? "t3:" + t3ClaudeInstanceID : "claudeLogin"
            SubscriptionQuotaPresentation.prepare(for: usage, claude: source)
            QuotaNotifications.refresh(usage, claude: source, defaults: defaults)
        }
        if updateStatusTitle {
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
    }

    func primeCachedUsage() {
        guard !offline else { return }
        guard usage == nil, let local = DataLoader.loadCachedUsage() else { return }
        localUsage = local
        var allDevices = local
        if syncEnabled {
            let report = syncManager.loadPeers()
            peers = report.peers
            peerLoadIssues = report.issues
            if !peers.isEmpty {
                allDevices = SyncManager.merge(local: local, peers: peers)
            }
        }
        allDevicesUsage = allDevices
        applyDisplayMode()
        lastUpdated = L("缓存数据 · 后台更新中")
    }

    func refreshRate(retry: Bool = false) {
        let now = Date()
        guard !offline, !rateLoading,
              retry || (now >= nextRateAttempt && exchangeRate?.needsRefresh(at: now) != false) else { return }
        rateLoading = true
        Task { @MainActor [weak self] in
            let rate = await ExchangeRate.fetch()
            guard let self else { return }
            self.rateLoading = false
            guard let rate, self.exchangeRate?.accepts(rate) != false else {
                self.nextRateAttempt = Date().addingTimeInterval(1800)
                return
            }
            rate.save(self.defaults)
            self.exchangeRate = rate
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
    }

    func refresh(prewarmQuotaDetail: Bool = false) {
        guard !offline else { return }
        refreshRate()
        refreshT3ClaudeQuota()
        quotaDetailPrewarmPending = quotaDetailPrewarmPending || prewarmQuotaDetail
        if refreshInFlight {
            refreshPending = true
            return
        }
        refreshInFlight = true
        performRefresh()
    }

    /// 打开额度曲线页时立刻取数。
    ///
    /// 原本在主刷新进行中会改为「等刷新完再说」，可那个延后链路有两个漏口：
    /// prewarmQuotaDetailIfReady 见到还有排队的刷新就直接返回，而刷新失败的分支
    /// 压根不会走到它。面板开着时刷新变密之后，这两个口子叠起来足以让页面一天
    /// 都不取一次数，只对着上次的缓存。
    ///
    /// 取数本身很便宜——脚本会复用 60 秒内的 last_usage.json，实测 3 秒出头，
    /// 而且 QuotaDetailRepository 自己有 refreshing 门闩挡重入，不需要外面再挡一层。
    func loadQuotaDetail() {
        guard !offline else { return }
        QuotaDetailRepository.shared.load(force: true)
    }

    private func performRefresh() {
        lastRefreshStartedAt = Date()
        let startedAt = lastRefreshStartedAt
        DataLoader.load { [weak self] u in
            guard let self = self else { return }
            guard let local = u else {
                self.localUsage?.collectionFailed = true
                let hadPendingRefresh = self.refreshPending
                let willRetry = self.usage == nil && self.retryCount < 3
                if willRetry {
                    self.retryCount += 1
                    self.lastUpdated = L("加载中…(%@)", self.retryCount)
                    if !hadPendingRefresh {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.refresh() }
                    }
                } else if self.usage == nil {
                    self.loadError = L("读取用量失败")
                    self.lastUpdated = L("加载失败")
                } else {
                    self.loadError = nil
                    self.lastUpdated = L("缓存数据 · 等待刷新")
                }
                (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
                if !willRetry { self.prewarmQuotaDetailIfReady() }
                self.finishRefresh()
                return
            }
            self.prepareRefreshedUsage(local, startedAt: startedAt)
        }
    }

    private func prepareRefreshedUsage(_ local: Usage, startedAt: Date) {
        guard syncEnabled else {
            publishRefreshedUsage(local, allDevices: local,
                report: PeerLoadReport(peers: [], issues: []), startedAt: startedAt)
            return
        }
        let config = syncManager.config
        // 同步中仍优先使用上一份完整的 peer 快照；首次无缓存时也会读盘。
        let cachedReport = syncing && !peers.isEmpty
            ? PeerLoadReport(peers: peers, issues: peerLoadIssues) : nil
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let report = cachedReport ?? SyncManager.loadPeers(config: config)
            let allDevices = report.peers.isEmpty ? local : SyncManager.merge(local: local, peers: report.peers)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // 设置可能在后台读取期间变化，避免旧目录的快照覆盖当前范围。
                guard self.syncEnabled, self.syncManager.config == config else {
                    self.prepareRefreshedUsage(local, startedAt: startedAt)
                    return
                }
                self.publishRefreshedUsage(local, allDevices: allDevices, report: report, startedAt: startedAt)
            }
        }
    }

    private func publishRefreshedUsage(
        _ local: Usage, allDevices: Usage, report: PeerLoadReport, startedAt: Date
    ) {
        lastRefreshDuration = Date().timeIntervalSince(startedAt)
        retryCount = 0
        loadError = nil
        localUsage = local
        peers = report.peers
        peerLoadIssues = report.issues
        allDevicesUsage = allDevices
        applyDisplayMode(updateStatusTitle: false)
        let quotaUsage = claudeQuotaSource == .t3Code ? usage ?? local : allDevices
        recordQuotaHistory(local, quotaUsage: quotaUsage)
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        lastUpdated = L("更新 %@", formatter.string(from: Date()))
        (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        if !refreshPending && !dashboardPrewarmStarted {
            dashboardPrewarmStarted = true
            DashboardRepository.shared.load(.all, force: true)
        }
        prewarmQuotaDetailIfReady()
        finishRefresh()
    }

    private func prewarmQuotaDetailIfReady() {
        // 不再要求「没有排队中的刷新」：面板开着时刷新很密，那个条件几乎总为真，
        // 预热就一直轮空。重入由 QuotaDetailRepository 自己的门闩挡。
        guard quotaDetailPrewarmPending, popoverVisible else { return }
        quotaDetailPrewarmPending = false
        QuotaDetailRepository.shared.load(force: true)
    }

    private func finishRefresh() {
        if refreshPending {
            refreshPending = false
            performRefresh()
        } else {
            refreshInFlight = false
        }
    }

    /// Codex 额度和模型 token 统计只用本机；Claude 额度本机读不到时，由其他设备合并进来，
    /// 所以三个 Claude 额度取合并后的值（没开同步或没有 peer 时，两者相同）。
    private func recordQuotaHistory(_ usage: Usage, quotaUsage: Usage) {
        let claudeRange = usage.claude.ranges.get(.today)
        let codexRange = usage.codex.ranges.get(.today)
        let claudeModels = claudeRange.models.reduce(into: [String: Int]()) { totals, model in
            guard model.name != "合成" else { return } // l10n-ignore
            totals[model.name, default: 0] += model.in + model.out + model.cr + model.cw
        }
        let codexModels = codexRange.models.reduce(into: [String: Int]()) { totals, model in
            totals[model.name, default: 0] +=
                model.in + model.out + model.cr + model.cw
        }
        quotaHistory.record(QuotaCapture(
            claudeFiveHourRemaining: quotaUsage.claude.q5_stale == true
                ? nil : quotaUsage.claude.q5.map { 100 - $0 },
            claudeWeekRemaining: quotaUsage.claude.q7_stale == true
                ? nil : quotaUsage.claude.q7.map { 100 - $0 },
            claudeFableWeekRemaining: quotaUsage.claude.qf_stale == true
                ? nil : quotaUsage.claude.qf.map { 100 - $0 },
            codexWeekRemaining: usage.codex.pw_stale == true
                ? nil : usage.codex.pw.map { 100 - $0 },
            claudeWeekReset: quotaUsage.claude.q7_reset,
            codexWeekReset: usage.codex.rw,
            claudeModelTotals: claudeModels,
            codexModelTotals: codexModels,
            antigravityRemaining: usage.antigravity.remainingByWindow().filter {
                $0.key.hasPrefix("antigravity-") && $0.key.hasSuffix("-weekly")
            },
            antigravityAccountKey: usage.antigravity.account_key,
            t3ClaudeInstanceID: claudeQuotaSource == .t3Code ? t3ClaudeInstance?.id : nil,
            go: quotaUsage.opencode.quota?.goHistoryReading()
        ))
    }

    func doSync() {
        guard !offline else { return }
        guard syncEnabled, !syncing else { return }
        guard let address = syncManager.config?.sync_url, SyncManager.serverHost(address) != nil else {
            syncStatus = L("同步配置不可用")
            syncSucceeded = false
            syncDetail = L("请先完成多设备同步配置")
            return
        }
        syncing = true
        syncStatus = L("正在同步")
        syncSucceeded = nil
        syncDetail = ""
        syncManager.synchronize { [weak self] result in
            guard let self else { return }
            self.syncing = false
            self.syncDetail = L10n.dataLines(result.output)
            if result.succeeded {
                self.syncSucceeded = true
                self.syncFailStreak = 0
                let completedAt = Date()
                self.localLastSync = completedAt
                self.defaults.set(completedAt, forKey: "localLastSync")
                let formatter = DateFormatter()
                formatter.dateFormat = "HH:mm"
                self.syncStatus = L("已同步 %@", formatter.string(from: completedAt))
                self.refresh()
            } else if result.status == .busy {
                self.syncSucceeded = nil
                self.syncStatus = L("同步任务已在运行")
            } else {
                self.syncSucceeded = false
                self.syncFailStreak += 1
                self.syncStatus = self.syncFailStreak > 1
                    ? L("同步失败（连续 %@ 次）", self.syncFailStreak)
                    : (self.syncDetail.isEmpty ? L("同步失败") : self.syncDetail)
            }
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
    }

    func startAutoSync(minutes: Int) {
        guard !offline else { return }
        stopAutoSync()
        guard syncEnabled, let address = syncManager.config?.sync_url,
              SyncManager.serverHost(address) != nil else { return }
        autoSyncTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60),
                                             repeats: true) { [weak self] _ in self?.doSync() }
        let startupWorkItem = DispatchWorkItem { [weak self] in
            self?.autoSyncStartupWorkItem = nil
            self?.doSync()
        }
        autoSyncStartupWorkItem = startupWorkItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: startupWorkItem)
    }

    func stopAutoSync() {
        autoSyncStartupWorkItem?.cancel()
        autoSyncStartupWorkItem = nil
        autoSyncTimer?.invalidate()
        autoSyncTimer = nil
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let store = Store()
    let panelLayout = PanelLayoutContext()
    var statusItem: NSStatusItem!
    var popover = NSPopover()
    private var pageObserver: AnyCancellable?
    /// 每次右键现建，跟随当前界面语言。
    var statusMenu: NSMenu {
        let menu = NSMenu()
        let aboutItem = NSMenuItem(title: L("关于 Meterly"), action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: L("退出"), action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        return menu
    }
    var timer: Timer?
    /// 面板关着时按 30 秒刷；开着时用户正盯着看，30 秒的空窗会让人以为统计坏了，
    /// 所以加密到 10 秒。关上就退回去，免得白白每 10 秒拉起一次 Python。
    static let idleRefreshInterval: TimeInterval = 30
    static let visibleRefreshInterval: TimeInterval = 10
    var globalMouseMonitor: Any?
    weak var popoverAnchorButton: NSStatusBarButton?
    private let popoverAnchor = PopoverAnchor()
    private var anchorWindowObservers: [NSObjectProtocol] = []
    private var anchorSpaceObserver: NSObjectProtocol?
    private var menuBarCycleObserver: AnyCancellable?

    static let claudeColor = NSColor(red: 0.92, green: 0.52, blue: 0.40, alpha: 1)
    static let codexColor  = NSColor(red: 0.42, green: 0.68, blue: 0.98, alpha: 1)

    func applicationDidFinishLaunching(_ note: Notification) {
        // macOS 26 上用可变宽度初始化时，状态栏项偶发在按钮拿到标题、图标之前就被压没，
        // 进程在跑、菜单栏却看不到图标（issue #8，用户在 26.5 上复现并验证了这套处理）。
        // 先按正方形占位并显式设为可见；拿到内容后 fitStatusItemWidth 再按内容定宽。
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.isVisible = true
        if let b = statusItem.button {
            b.action = #selector(handleStatusItemClick(_:))
            b.target = self
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateStatusTitle()
        DispatchQueue.main.async { [weak self] in
            self?.statusItem?.isVisible = true
            self?.updateStatusTitle()
        }
        NotificationCenter.default.addObserver(
            forName: L10n.languageDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            // 菜单栏标题与「更新于」这类状态文字是按旧语言写好的，换语言后重来一遍。
            self?.updateStatusTitle()
            self?.store.refresh()
        }
        menuBarCycleObserver = QuotaDetailRepository.shared.$payload
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard MenuBarContent.current == .tokens, MenuBarTokenPeriod.current == .cycle else { return }
                self?.updateStatusTitle()
            }

        let host = NSHostingController(rootView: PanelView(store: store, layout: panelLayout))
        // Only explicit page switches may resize the frame while it is visible.
        host.sizingOptions = []
        popover.contentViewController = host
        popover.contentSize = panelLayout.contentSize
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.delegate = self
        pageObserver = panelLayout.$page.removeDuplicates().dropFirst().sink { [weak self] page in
            guard let self, self.popover.isShown else { return }
            let rawLayout = UserDefaults.standard.string(forKey: MainPanelLayout.defaultsKey) ?? ""
            let cards = MainPanelLayout(rawValue: rawLayout) ?? .double
            let size = CGSize(width: page.width(cardWidth: cards.width), height: self.panelLayout.contentSize.height)
            if self.popover.contentSize != size { self.popover.contentSize = size }
        }

        applyInterfaceAppearance()
        SyncManager.setAntigravityQuotaEnabled(UserDefaults.standard.object(forKey: "showGemini") as? Bool ?? true)
        if var syncConfig = store.syncManager.config {
            let interval = SyncManager.normalizedSyncInterval(syncConfig.sync_interval)
            if syncConfig.sync_interval != interval {
                syncConfig.sync_interval = interval
                store.syncManager.saveConfig(syncConfig)
            }
            if store.syncEnabled && syncConfig.auto_sync == true {
                store.startAutoSync(minutes: interval)
            }
        }
        store.primeCachedUsage()
        store.refresh()
        store.sitReminder.updateRunning()
        Updater.shared.checkForUpdate()
        autoFetchPricing()
        // 用 .common 模式而不是 Timer.scheduledTimer 的默认 .default：
        // 后者在你滚动或拖动面板时 runloop 进入 .eventTracking，定时器直接停摆——
        // 越是盯着面板翻看越不更新。这里每 2 秒空转一次，到点了才真去刷。
        let tick = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            // 想要的节奏，再按上次耗时退避：一次刷新至少要留出同样长的空闲，
            // 否则扫描慢的机器上刷新会连成一片。快的机器不受影响。
            let wanted = self.store.popoverVisible
                ? Self.visibleRefreshInterval : Self.idleRefreshInterval
            let due = max(wanted, self.store.lastRefreshDuration * 2)
            guard Date().timeIntervalSince(self.store.lastRefreshStartedAt) >= due else { return }
            self.store.refresh()
        }
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
        if !Updater.isLocalBuild {
            Timer.scheduledTimer(withTimeInterval: Updater.automaticCheckInterval, repeats: true) { _ in
                Updater.shared.checkForUpdate()
            }
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self, self.popover.isShown else { return }
            if let popoverWindow = self.popover.contentViewController?.view.window,
               popoverWindow == event.window { return }
            // Recent macOS hosts status items in a system process, so a click on our own
            // icon also arrives here. Closing on that mouse-down makes the mouse-up in
            // handleStatusItemClick see a closed panel and reopen it, so the icon could
            // never hide the panel. Leave clicks on the icon to handleStatusItemClick.
            let point = event.window?.convertPoint(toScreen: event.locationInWindow)
                ?? event.locationInWindow
            if let button = self.statusItem?.button,
               PopoverAnchor.statusItem(button, contains: point) { return }
            self.popover.close()
        }

        if CommandLine.arguments.contains("--autoshow") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.togglePopover()
            }
        }
    }

    func updateStatusTitle() {
        guard let b = statusItem?.button else { return }
        let style = MenuBarStyle.current
        let density = MenuBarDensity.current
        if MenuBarContent.current == .tokens, MenuBarTokenPeriod.current == .cycle,
           MenuBarTokenSource.allCases.contains(where: { $0.isEnabled }) {
            QuotaDetailRepository.shared.load()
        }
        let metrics = Self.menuBarMetrics(store: store, detail: QuotaDetailRepository.shared.payload)
        b.image = MenuBarTitleRenderer.render(
            style: style, density: density, keepAwake: store.keepAwake.active, metrics: metrics
        )
        let displayedMetrics = MenuBarTitleRenderer.metricsForDisplay(metrics, density: density)
        b.imageScaling = .scaleNone
        if store.syncFailStreak >= 3 {
            b.imagePosition = .imageLeading
            b.attributedTitle = NSAttributedString(string: "⚠", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.systemOrange,
                .baselineOffset: 1,
            ])
        } else {
            b.imagePosition = .imageOnly
            b.attributedTitle = NSAttributedString()
        }
        b.contentTintColor = nil
        fitStatusItemWidth(b)
        var summaryParts = displayedMetrics.map(\.accessibilitySummary)
        if store.keepAwake.active {
            summaryParts.insert(L("保持唤醒已开启"), at: 0)
        }
        if store.syncFailStreak >= 3 {
            summaryParts.insert(L("多设备同步已连续失败 %@ 次，请打开设置查看", store.syncFailStreak), at: 0)
        }
        let summary = summaryParts.joined(separator: " · ")
        let accessibility = summary.isEmpty ? "Meterly" : "Meterly · \(summary)"
        b.toolTip = accessibility
        b.setAccessibilityLabel(accessibility)
    }

    static func menuBarMetrics(store: Store, detail: QuotaDetailPayload?) -> [MenuBarMetric] {
        guard let u = store.usage else { return [.init(kind: .total, value: "…")] }
        if MenuBarContent.current == .tokens {
            var tokenDetail = detail
            if store.claudeQuotaSource == .t3Code {
                tokenDetail?.cycles.removeAll { $0.tool == "claude" }
            }
            return MenuBarTokenSource.metrics(
                in: u, period: .current, detail: tokenDetail,
                ledgerDeviceKey: store.scopedLedgerDeviceKey
            )
        }
        let quotas = MenuBarQuotaSource.metrics(in: u, waitingForT3Claude:
            store.claudeQuotaSource == .t3Code && store.t3ClaudeInstance?.hasReading != true)
        if MenuBarContent.current == .combined {
            let defaults = UserDefaults.standard
            let selection = defaults.object(forKey: MenuBarCombination.defaultsKey) == nil
                ? MenuBarCombination.initial : defaults.integer(forKey: MenuBarCombination.defaultsKey)
            return MenuBarCombination.metrics(quotas: quotas, today: TodayUsage(u), selection: selection, money: store.money)
        }
        guard quotas.isEmpty else { return quotas }
        // Only fall back to tokens when at least one quota source is enabled.
        guard !MenuBarQuotaSlots.selectedSources().isEmpty else { return [] }
        let ud = UserDefaults.standard
        let showC = ud.object(forKey: "showClaude") as? Bool ?? true
        let showX = ud.object(forKey: "showCodex") as? Bool ?? true
        let showP = ud.object(forKey: "showPi") as? Bool ?? true
        let showD = ud.object(forKey: "showDeepSeekHarness") as? Bool ?? true
        let showO = ud.object(forKey: "showOpenCode") as? Bool ?? true
        let showZ = ud.object(forKey: "showZcode") as? Bool ?? true
        var total = 0
        if showC { let r = u.claude.ranges.get(.today); total += Int(r.in + r.out + r.cr + r.cw) }
        if showX {
            let r = u.codex.ranges.get(.today)
            let reserve = u.codex.reserveRanges?.get(.today) ?? CodexRange()
            total += r.tokens + reserve.tokens
        }
        if showP { let r = u.pi.ranges.get(.today); total += Int(r.in + r.out + r.cr + r.cw + r.reason) }
        if showD { let r = u.deepseekHarness.ranges.get(.today); total += Int(r.in + r.out + r.cr + r.cw + r.reason) }
        if showO { let r = u.opencode.ranges.get(.today); total += Int(r.in + r.out + r.cr + r.cw + r.reason) }
        if showZ { let r = u.zcode.ranges.get(.today); total += Int(r.in + r.out + r.cr + r.cw + r.reason) }
        return total > 0 ? [.init(kind: .total, value: Fmt.human(total))] : []
    }

    private func fitStatusItemWidth(_ button: NSStatusBarButton) {
        button.invalidateIntrinsicContentSize()
        let compactWidth = ceil(button.intrinsicContentSize.width) + 4
        statusItem.length = max(NSStatusBar.system.thickness, compactWidth)
        // 菜单栏图标是唯一入口，每次定宽都确认一次可见（issue #8）。
        statusItem.isVisible = true
    }

    /// 独立透明窗口提供稳定锚点，菜单栏自动收起时面板继续留在原位。
    /// 按钮宽度变化仍跟随横向位置；切换 Space 或原屏幕被移除时关闭面板。
    private func followAnchorWindow(of button: NSStatusBarButton) {
        stopFollowingAnchorWindow()
        guard let window = button.window else { return }
        anchorWindowObservers = [NSWindow.didMoveNotification, NSWindow.didResizeNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                [weak self, weak button] _ in
                guard let self, let button, self.popover.isShown else { return }
                self.popoverAnchor.update(from: button)
            }
        }
        anchorWindowObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.popover.isShown, let frame = self.popoverAnchor.screenFrame,
                  !NSScreen.screens.contains(where: { $0.frame == frame }) else { return }
            self.popover.performClose(nil)
        })
        anchorSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.popover.performClose(nil)
        }
    }

    private func stopFollowingAnchorWindow() {
        anchorWindowObservers.forEach(NotificationCenter.default.removeObserver)
        anchorWindowObservers = []
        if let anchorSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(anchorSpaceObserver)
            self.anchorSpaceObserver = nil
        }
    }

    /// 已经在运行时，再从访达、启动台或 Spotlight 打开 Tokei 就直接唤出面板。
    /// 菜单栏图标被挤掉或系统没显示出来时（issue #8），这是唯一还能进来的入口。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusItem?.isVisible = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.popover.isShown,
                  let button = self.statusItem?.button, button.window != nil else { return }
            self.popoverAnchorButton = button
            self.togglePopover(anchorButton: button)
        }
        return false
    }

    func autoFetchPricing() {
        let pricingURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".tokei/pricing.json")
        if let attributes = try? FileManager.default.attributesOfItem(atPath: pricingURL.path),
           let modifiedAt = attributes[.modificationDate] as? Date,
           Date().timeIntervalSince(modifiedAt) < 24 * 3600 {
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["python3", DataLoader.scriptPath, "--update-prices"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
            DispatchQueue.main.async { self?.store.refresh() }
        }
    }

    @objc func handleStatusItemClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp,
           let event = NSApp.currentEvent {
            if popover.isShown { popover.performClose(nil) }
            NSMenu.popUpContextMenu(statusMenu, with: event, for: sender)
            return
        }
        popoverAnchorButton = sender
        togglePopover(anchorButton: sender)
    }

    @objc func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Meterly"])
    }

    @objc func quitApp() {
        NSApp.terminate(nil)
    }

    @objc func togglePopover() {
        guard let b = statusItem.button else { return }
        popoverAnchorButton = b
        togglePopover(anchorButton: b)
    }

    private func togglePopover(anchorButton b: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            guard popoverAnchor.update(from: b), let anchorView = popoverAnchor.view else { return }
            store.refresh(prewarmQuotaDetail: true)
            updatePanelLayout(for: b)
            popover.contentSize = panelLayout.contentSize
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            followAnchorWindow(of: b)
        }
    }

    func applyInterfaceAppearance() {
        // The status item inherits the menu bar's appearance independently.
        popover.appearance = InterfaceAppearance.current.appearance
    }

    private func updatePanelLayout(for button: NSStatusBarButton) {
        let ceiling = PanelPlacement.maximumHeight(
            anchorVisibleFrame: button.window?.screen?.visibleFrame,
            fallbackVisibleFrame: NSScreen.screens.first?.visibleFrame)
        panelLayout.update(
            fitting: measuredPanelSize(ceiling: ceiling),
            anchorVisibleFrame: button.window?.screen?.visibleFrame,
            fallbackVisibleFrame: NSScreen.screens.first?.visibleFrame
        )
    }

    /// 量一次面板内容的自然尺寸。
    ///
    /// 用一个一次性的 host 渲染 `scrollable: false` 的同一个视图——那个分支不套
    /// 滚动视图、也不把自己钉到 layout 的尺寸上，所以报出来的就是内容本身要多大。
    /// 直接问正在显示的 host 是问不出来的：它被固定画布钉死，只会回答画布的尺寸。
    ///
    /// Height is measured before opening so switching pages keeps the header and footer in place.
    private func measuredPanelSize(ceiling: CGFloat) -> CGSize {
        let previousRange = PanelView.initialRange
        defer { PanelView.initialRange = previousRange }
        // Size for the tallest range while keeping the live popover anchored.
        let ranges = RangeKey.displayCases.reversed()
        var best = CGSize.zero
        for range in ranges {
            PanelView.initialRange = range
            let probe = NSHostingController(
                rootView: PanelView(store: store, layout: panelLayout, scrollable: false))
            probe.view.appearance = InterfaceAppearance.current.appearance
            probe.view.layoutSubtreeIfNeeded()
            let size = probe.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude))
            guard size.width > 0 && size.height > 0 else { continue }
            best = CGSize(width: max(best.width, size.width), height: max(best.height, size.height))
            if best.height >= ceiling { break }
        }
        return best
    }

    func popoverDidShow(_ notification: Notification) {
        store.popoverVisible = true
    }

    func popoverDidClose(_ notification: Notification) {
        store.popoverVisible = false
        panelLayout.page = .cards
        stopFollowingAnchorWindow()
        popoverAnchor.close()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.quotaHistory.flushPendingWrites()
    }
}

// 离屏截图模式:Tokei --shot /path/out.png
// 加 --usage /path/usage.json 时直接渲染这份数据，不跑采集器——用来看过期、空态这类
// 平时不好凑出来的状态。
enum Shot {
    static var isPanelPreview: Bool {
        #if DEBUG
        CommandLine.arguments.contains("--panel-preview")
        #else
        false
        #endif
    }

    static var isOffline: Bool {
        CommandLine.arguments.contains("--usage") &&
            (CommandLine.arguments.contains("--shot") || CommandLine.arguments.contains("--share-shot"))
    }

    private final class OfflineLoginItemService: LoginItemServicing {
        var status: SMAppService.Status { .notRegistered }
        var diagnosticName: String { "offline-shot" }
        func register() throws {}
        func unregister() throws {}
    }

    @MainActor static let offlineLoginItem = LoginItemManager(
        service: OfflineLoginItemService(),
        defaults: UserDefaults(suiteName: "com.tokei.offline-shot.\(UUID().uuidString)")!
    )

    static func loadUsage() -> Usage? {
        if let idx = CommandLine.arguments.firstIndex(of: "--usage") {
            guard CommandLine.arguments.count > idx + 1,
                  !CommandLine.arguments[idx + 1].hasPrefix("--") else {
                fputs("Tokei --usage: missing fixture path\n", stderr)
                return nil
            }
            let url = URL(fileURLWithPath: CommandLine.arguments[idx + 1])
            do {
                return try Usage.decode(from: Data(contentsOf: url))
            } catch {
                fputs("Tokei --usage: \(error)\n", stderr)
                return nil
            }
        }
        let sem = DispatchSemaphore(value: 0)
        var usage: Usage?
        DispatchQueue.global().async { usage = DataLoader.loadSync(); sem.signal() }
        sem.wait()
        return usage
    }

    static func run(path: String) {
        _ = NSApplication.shared
        guard let usage = loadUsage() else { exit(1) }
        OffscreenRender.suppressTips = true
        defer { OffscreenRender.suppressTips = false }
        MainActor.assumeIsolated {
            let store = Store(offline: isOffline)
            store.usage = usage
            store.lastUpdated = L("预览")
            let content = PanelView(store: store, scrollable: false)
                .background(Color(red: 0.22, green: 0.23, blue: 0.26))
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            if let cg = renderer.cgImage {
                let rep = NSBitmapImageRep(cgImage: cg)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
            }
        }
        exit(0)
    }
}

// PR / 文档用单工具分享图（与卡片「复制此工具用量图」同一路径，避免 --shot 整面板截图）。
enum ShareShot {
    static func run(path: String) {
        _ = NSApplication.shared
        guard let usage = Shot.loadUsage() else { exit(1) }
        guard let toolIdx = CommandLine.arguments.firstIndex(of: "--tool"),
              CommandLine.arguments.count > toolIdx + 1 else {
            fputs("Tokei --share-shot: missing --tool <id>\n", stderr)
            exit(1)
        }
        let toolID = CommandLine.arguments[toolIdx + 1]
        let range: RangeKey = {
            if let rIdx = CommandLine.arguments.firstIndex(of: "--range"),
               CommandLine.arguments.count > rIdx + 1,
               let key = RangeKey(rawValue: CommandLine.arguments[rIdx + 1]) {
                return key
            }
            return .today
        }()
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        MainActor.assumeIsolated {
            guard let line = UsageSummaryBuilder.line(
                forToolID: toolID, usage: usage, range: range, visibility: .allVisible
            ) else {
                fputs("Tokei --share-shot: no usage for tool \(toolID)\n", stderr)
                exit(1)
            }
            guard let png = UsageShareImage.pngData(
                line: line, range: range, updated: L("更新于 %@", stamp)
            ) else {
                fputs("Tokei --share-shot: render failed\n", stderr)
                exit(1)
            }
            do {
                try png.write(to: URL(fileURLWithPath: path))
            } catch {
                fputs("Tokei --share-shot: \(error)\n", stderr)
                exit(1)
            }
        }
        exit(0)
    }
}

if let idx = CommandLine.arguments.firstIndex(of: "--lang"),
   CommandLine.arguments.count > idx + 1 {
    // Allow offscreen previews and shots to verify any supported language layout.
    L10n.forcedLanguage = AppLanguage(rawValue: CommandLine.arguments[idx + 1])
}

#if DEBUG
if let index = CommandLine.arguments.firstIndex(of: "--panel-preview") {
    guard CommandLine.arguments.count > index + 1 else {
        fputs("Tokei --panel-preview requires an output directory\n", stderr)
        exit(64)
    }
    // The command-line entry point runs on the process's main thread.
    MainActor.assumeIsolated {
        PanelPreview.run(directory: CommandLine.arguments[index + 1])
    }
}
#endif

if LoginItemCommandLine.runIfRequested() {
    exit(0)
}

// 只读 fixture 只能用于卡片/额度离屏截图，不进入常规应用启动路径。
let offlineShot = Shot.isOffline
QuotaDetailRepository.fixtureMode = offlineShot
if let idx = CommandLine.arguments.firstIndex(of: "--quota-detail-json") {
    guard offlineShot, CommandLine.arguments.contains("--shot"),
          CommandLine.arguments.count > idx + 1,
          !CommandLine.arguments[idx + 1].hasPrefix("--") else {
        fputs("Tokei --quota-detail-json requires --usage <file> --shot <file>\n", stderr)
        exit(64)
    }
    let url = URL(fileURLWithPath: CommandLine.arguments[idx + 1])
    do {
        _ = try JSONDecoder().decode(QuotaDetailPayload.self, from: Data(contentsOf: url))
        QuotaDetailRepository.fixtureURL = url
    } catch {
        fputs("Tokei --quota-detail-json: \(error)\n", stderr)
        exit(65)
    }
}

if let idx = CommandLine.arguments.firstIndex(of: "--share-shot") {
    let out = CommandLine.arguments.count > idx + 1
        ? CommandLine.arguments[idx + 1] : "/tmp/tokei_share.png"
    ShareShot.run(path: out)
}

if let idx = CommandLine.arguments.firstIndex(of: "--shot") {
    let out = CommandLine.arguments.count > idx + 1
        ? CommandLine.arguments[idx + 1] : "/tmp/tokei_shot.png"
    Shot.run(path: out)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
