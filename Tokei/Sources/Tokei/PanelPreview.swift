#if DEBUG
import AppKit
import SwiftUI

enum PanelPreview {
    private static let expandedModel = "GPT-6.1 Sol"
    private static let offlinePeerName = "old-intel-mini-archive-server-with-a-long-device-name"

    @MainActor
    static func run(directory: String) -> Never {
        do {
            try render(to: URL(fileURLWithPath: directory, isDirectory: true))
            exit(0)
        } catch {
            fputs("Tokei --panel-preview: \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor
    private static func render(to output: URL) throws {
        // Stay off the regular startup path, which launches the collector and reads local caches.
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        QuotaDetailRepository.fixtureMode = true
        OffscreenRender.suppressTips = true
        if L10n.forcedLanguage == nil {
            L10n.forcedLanguage = .zh
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let fixtures = FileManager.default.temporaryDirectory
            .appendingPathComponent("meterly-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtures) }
        let now = Int(Date().timeIntervalSince1970)
        let quotaFixture = fixtures.appendingPathComponent("quota-detail.json")
        try JSONEncoder().encode(quotaDetail(now: now)).write(to: quotaFixture)
        QuotaDetailRepository.fixtureURL = quotaFixture
        Updater.shared.showAvailableUpdateForPreview()

        let defaults = UserDefaults(suiteName: "com.tokei.panel-preview.\(UUID())")!
        defaults.register(defaults: ["syncEnabled": true, "deviceName": "Preview Mac",
                                     "localLastSync": Date(timeIntervalSince1970: Double(now - 30)), "sitReminderOn": true])
        defaults.register(defaults: ["insights.monthlyFee.claude.USD": "100", "insights.monthlyFee.codex.USD": "20",
                                     "insights.monthlyFee.gemini.USD": "20"])
        if CommandLine.arguments.contains("--cny") {
            defaults.set("CNY", forKey: DisplayCurrency.key)
        }
        if !CommandLine.arguments.contains("--no-rate") {
            ExchangeRate(value: 7.2, date: "2026-01-02", fetched: Date()).save(defaults)
        }
        let store = Store(offline: true, defaults: defaults, quotaHistoryURL: fixtures.appendingPathComponent("quota-history.json"))
        var usage = try fixture(now: now)
        if CommandLine.arguments.contains("--long-cost") {
            usage.opencode.ranges.month.cost = 101698.01
            usage.opencode.ranges.month.cost_cny = 5.02
        }
        usage.collectorVersion = String(AppVersion.releaseTag.dropFirst())
        let dashboard = dashboardFixture(now: now)
        store.localUsage = usage
        var homeUsage = usage
        homeUsage.collectorVersion = "1.1.9"
        homeUsage.pi.ranges = .empty
        for key in RangeKey.allCases {
            homeUsage.claude.ranges.set(key, ClaudeRange(hit: 0, in: 0, out: 0, cr: 0, cw: 0, cost: 0))
        }
        func peer(_ name: String, age: Int, usage: Usage, platform: String) -> PeerDevice {
            let lastSync = Date(timeIntervalSince1970: Double(now - age))
            let bounds = SyncManager.currentRangeBounds(now: lastSync)
            return PeerDevice(deviceId: name, lastSync: lastSync, usage: usage,
                              rangeBounds: Dictionary(uniqueKeysWithValues: bounds.map { ($0.key.rawValue, $0.value) }),
                              platform: platform)
        }
        store.peers = [
            peer("Preview Home", age: 120, usage: homeUsage, platform: "darwin"),
            peer("Preview Office", age: 8 * 3600, usage: usage, platform: "win32"),
            peer(offlinePeerName, age: 12 * 86400, usage: usage, platform: "darwin"),
        ]
        store.allDevicesUsage = SyncManager.merge(local: usage, peers: store.peers)
        store.applyDisplayMode(updateStatusTitle: false)
        store.lastUpdated = L("更新 %@", "14:28")
        store.syncSucceeded = true
        store.syncStatus = L("同步设置已保存")
        if CommandLine.arguments.contains("--all-quota-tabs") {
            store.quotaTabs.setVisible(true, .claude)
        }
        seedHistory(store.quotaHistory, now: now)
        defer { store.quotaHistory.flushPendingWrites() }

        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            let layout = PanelLayoutContext()
            let visibleFrame = NSRect(x: 0, y: 0, width: 1440, height: 960)
            for cards in MainPanelLayout.allCases {
                let probe = PanelView(store: store, scrollable: false,
                                      initiallyExpandedCodexModel: expandedModel, layoutOverride: cards)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                let host = NSHostingController(rootView: probe)
                host.view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let fitting = host.sizeThatFits(in: CGSize(width: cards.width, height: .greatestFiniteMagnitude))
                layout.update(fitting: fitting, anchorVisibleFrame: visibleFrame, fallbackVisibleFrame: nil)
                let content = PanelView(store: store, layout: layout,
                                        initiallyExpandedCodexModel: expandedModel, layoutOverride: cards)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                try renderPanel(content, size: layout.contentSize, scheme: scheme,
                                to: output, name: "panel-\(cards.rawValue)-\(name)")
            }
            let wideSize = CGSize(width: PanelPage.detail.width(cardWidth: layout.contentSize.width),
                                  height: layout.contentSize.height)
            for pane in DashboardView.Pane.allCases {
                let height: CGFloat = pane == .wrapped ? 1540 : pane == .insights ? 990 : wideSize.height
                let size = CGSize(width: wideSize.width, height: height)
                // A previous card host can still observe its layout during the next render.
                // Isolate detail navigation so that host never starts a live dashboard load.
                let detailLayout = PanelLayoutContext(contentSize: size)
                detailLayout.page = .detail
                let content = PanelView(
                    store: store, layout: detailLayout, detailPane: pane,
                    insightFixture: .preview, dashboardFixture: dashboard, preview: true)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                try renderPanel(content, size: size, scheme: scheme,
                                to: output, name: "detail-\(pane.rawValue)-\(name)")
            }
            for tool in [QuotaHistoryTool.antigravity, .go] {
                let quotaLayout = PanelLayoutContext(contentSize: wideSize)
                quotaLayout.page = .detail
                let quota = PanelView(store: store, layout: quotaLayout, detailPane: .quota, historySelection: tool,
                                      dashboardFixture: dashboard, preview: true)
                    .defaultAppStorage(defaults).environment(\.colorScheme, scheme)
                let id = tool == .go ? "go" : "antigravity"
                try renderPanel(quota, size: wideSize, scheme: scheme, to: output, name: "detail-\(id)-\(name)")
            }
            for section in InsightsView.Section.allCases where section != .models {
                let page = ScrollView {
                    InsightsView(store: store, fixture: .preview, section: section)
                        .font(.system(size: Theme.fontSize(13))).monospacedDigit().padding(14)
                }.defaultAppStorage(defaults).environment(\.colorScheme, scheme)
                    .environment(\.displayMoney, store.money)
                try renderPanel(page, size: wideSize, scheme: scheme, to: output,
                                name: "insights-\(section.rawValue)-\(name)")
            }
            // A shorter viewport makes the maintenance scroll position visible in the preview.
            let maintenanceSize = CGSize(width: wideSize.width, height: 460)
            let maintenanceLayout = PanelLayoutContext(contentSize: maintenanceSize)
            maintenanceLayout.page = .settings
            layout.page = .settings
            for tab in SettingsView.Tab.allCases {
                let tabLayout = tab == .general ? maintenanceLayout : layout
                let content = PanelView(store: store, layout: tabLayout, settingsTab: tab, preview: true)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                try renderPanel(content, size: tab == .general ? maintenanceSize : wideSize, scheme: scheme,
                                to: output, name: "settings-\(tab.rawValue)-\(name)")
            }
            for (suffix, scope) in [("peer", DeviceScope.peer("Preview Home")), ("offline", .peer(offlinePeerName))] {
                store.selectDeviceScope(scope, updateStatusTitle: false)
                let cardLayout = PanelLayoutContext()
                let cards: MainPanelLayout = scope == .peer(offlinePeerName) ? .single : .double
                let probe = PanelView(store: store, scrollable: false, layoutOverride: cards)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                let host = NSHostingController(rootView: probe)
                let fitting = host.sizeThatFits(in: CGSize(width: cards.width, height: .greatestFiniteMagnitude))
                cardLayout.update(fitting: fitting, anchorVisibleFrame: visibleFrame, fallbackVisibleFrame: nil)
                let content = PanelView(store: store, layout: cardLayout, layoutOverride: cards)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                try renderPanel(content, size: cardLayout.contentSize, scheme: scheme,
                                to: output, name: "panel-device-\(suffix)-\(name)")
            }
            store.selectDeviceScope(.all, updateStatusTitle: false)
            let diagnostics = PanelView(store: store, layout: maintenanceLayout, settingsTab: .general,
                                        preview: true, previewShowsDiagnostics: true)
                .defaultAppStorage(defaults)
                .environment(\.colorScheme, scheme)
            try renderPanel(diagnostics, size: maintenanceSize, scheme: scheme,
                            to: output, name: "settings-diagnostics-\(name)")
        }
        try renderMenuBarMarks(to: output.appendingPathComponent("menubar-marks.png"))
    }

    @MainActor
    private static func renderPanel<Content: View>(
        _ content: Content, size: CGSize, scheme: ColorScheme, to output: URL, name: String
    ) throws {
        // AppKit-backed controls need a window to draw, even when the preview stays offscreen.
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let backdrop = scheme == .dark ? Theme.mainPanelSurface(.dark) : Theme.mainPanelLightBackground
        let host = NSHostingView(rootView: content.background(backdrop))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try write(bitmap, to: output, name: name)
    }

    private static func write(_ bitmap: NSBitmapImageRep, to output: URL, name: String) throws {
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let url = output.appendingPathComponent(name + ".png")
        try png.write(to: url, options: .atomic)
        print(url.path)
    }

    private static func dashboardFixture(now: Int) -> DashboardPayload {
        let today = Date(timeIntervalSince1970: Double(now))
        let levels = [23, 49, 29, 18, 0, 52, 79, 37, 89, 26, 24, 61, 17, 57, 0, 43, 0]
        let daily = (0..<91).reversed().compactMap { offset -> DailyCost? in
            guard let day = Calendar.current.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let amount = Double(levels[offset % levels.count])
            return DailyCost(date: dayKey(day), claude: amount * 0.24, codex: amount * 0.67,
                             gemini: amount * 0.05, pi: amount * 0.04, total: amount,
                             c_in: Int(amount * 17_000), c_out: Int(amount * 4_400),
                             x_in: Int(amount * 36_000), x_out: Int(amount * 3_200),
                             p_in: Int(amount * 8_000), tokens: Int(amount * 68_600))
        }
        return DashboardPayload(daily: daily, models: [], wrapped: wrappedFixture(today: today))
    }

    private static func wrappedFixture(today: Date) -> WrappedData {
        var counters = WrappedCounters(
            tool_ids: (1...7).map(String.init), model_ids: (1...18).map(String.init))
        let projects = ["meterly", "nexus-api", "pulse-web", "agent-eval", "sync-daemon",
                        "dotfiles", "workbench", "collector"]
        let hours = [42, 28, 14, 6, 0, 0, 10, 22, 40, 48, 66, 72, 44, 38, 74, 82, 86, 76,
                     52, 46, 68, 84, 91, 100].map { $0 * 5_000_000 }
        let mask = hours.indices.reduce(0) { hours[$1] > 0 ? $0 | (1 << $1) : $0 }
        let peaks = [25: 342_000_000, 44: 286_000_000, 8: 241_000_000,
                     78: 218_000_000, 51: 194_000_000]
        let gaps = Set([14, 61, 87, 106, 121, 140, 158, 177, 195, 205])
        for offset in (0..<222).reversed() where !gaps.contains(offset) {
            guard let day = Calendar.current.date(byAdding: .day, value: -offset, to: today) else { continue }
            let key = dayKey(day)
            let tokens = peaks[offset] ?? (offset > 211 ? 35 + (221 - offset) * 4 : 22 + offset % 28) * 1_000_000
            counters.day_tokens[key] = tokens
            counters.hour_masks[key] = key.hasSuffix("-01-01") ? mask & ~1 : mask
            let start = offset % projects.count
            let count = offset == 25 ? 6 : 3
            for rank in 0..<count {
                counters.project_days[key, default: [:]][projects[(start + rank) % projects.count]] = tokens / (rank + 5)
            }
        }
        return WrappedData(cost_cny: 618, total_cost: 12_480, hours: hours, review: counters)
    }

    private static func dayKey(_ day: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day)
    }

    private static func quotaDetail(now: Int) -> QuotaDetailPayload {
        let duration = 7 * 24 * 3_600
        let end = now + 4 * 24 * 3_600
        // Typed intermediates keep this literal-heavy expression within the type checker's budget.
        let cycles = (0..<5).flatMap { (index: Int) -> [QuotaCycle] in
            let start: Int = end - (index + 1) * duration
            let usedPct: Double = index == 0 ? 17 : Double(55 + index * 8)
            let devices: [String: Int] = [DeviceScope.localLedgerKey: 38_400_000 + index * 23_000_000,
                                          "Preview Home": 15_600_000, "Preview Office": 7_200_000]
            return ["claude", "codex"].map { (tool: String) -> QuotaCycle in
                QuotaCycle(tool: tool, window: "week", start: start,
                           end: end - index * duration, used_pct: tool == "codex" && index == 0 ? 57 : usedPct,
                           tokens: 61_200_000 + index * 23_000_000, cost: 78.40 + Double(index) * 32,
                           devices: devices, approx: false, current: index == 0)
            }
        }
        let window = AntigravityHistoryWindow.geminiWeek
        let start = now - duration * 18 / 100
        let gemini = QuotaCycle(tool: "antigravity", window: "week", start: start,
                                end: start + duration, used_pct: 39.73 / 1_319 * 100,
                                tokens: 109_399_667, cost: 39.73,
                                devices: [DeviceScope.localLedgerKey: 105_699_667, "Preview Home": 3_700_000],
                                approx: false, current: true, window_id: window.rawValue,
                                window_title: window.title, projection_available: true)
        return QuotaDetailPayload(daily: [], cycles: cycles + [gemini],
                                  devices: [DeviceScope.localLedgerKey, "Preview Home", "Preview Office"], missing: [], now: now)
    }

    private static func seedHistory(_ history: QuotaHistoryStore, now: Int) {
        for step in (0...144).reversed() {
            let sampled = now - step * 600
            let reading = GoReading(account: "preview", updated: sampled, remaining: [
                GoWindow.rolling.rawValue: 100 - Double((16 + 150 - step) % 30) * 2,
                GoWindow.week.rawValue: 15 + Double(step / 2),
                GoWindow.month.rawValue: 44 + Double(step / 4)
            ])
            var capture = QuotaCapture(go: reading)
            if step.isMultiple(of: 6) {
                let used = Double(24 - step / 6)
                capture.claudeFiveHourRemaining = 100 - (used.truncatingRemainder(dividingBy: 12) * 4)
                capture.claudeWeekRemaining = 100 - used * 0.7
                capture.claudeFableWeekRemaining = 100 - used * 0.9
                capture.codexWeekRemaining = 100 - used * 1.2
            }
            history.record(capture, at: Date(timeIntervalSince1970: Double(sampled)))
        }
    }

    /// Menu bar glyphs at 8x on light and dark bars: monochrome, coloured, and with the keep-awake dot.
    @MainActor
    private static func renderMenuBarMarks(to url: URL) throws {
        let zoom: CGFloat = 8, cell: CGFloat = 26 * zoom
        let rows: [(NSColor, NSColor)] = [(.init(white: 0.93, alpha: 1), .black), (.init(white: 0.13, alpha: 1), .white)]
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(cell * 4), pixelsHigh: Int(cell * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw CocoaError(.fileWriteUnknown)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for (row, (background, ink)) in rows.enumerated() {
            let y = CGFloat(1 - row) * cell
            background.setFill()
            NSRect(x: 0, y: y, width: cell * 4, height: cell).fill()
            let marks = [MenuBarArtwork.brand(color: ink), MenuBarArtwork.brand(color: ink, active: true),
                         MenuBarArtwork.signature(), MenuBarArtwork.signature(active: true)]
            for (column, mark) in marks.enumerated() {
                let side = 18 * zoom
                mark.draw(in: NSRect(x: CGFloat(column) * cell + (cell - side) / 2, y: y + (cell - side) / 2,
                                     width: side, height: side))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url, options: .atomic)
        print(url.path)
    }

    private static func fixture(now: Int) throws -> Usage {
        typealias JSON = [String: Any]
        func ranges(_ today: JSON, empty: JSON) -> JSON {
            [
                "today": today, "yesterday": empty, "week": today,
                "last_week": empty, "month": today, "year": today,
            ]
        }
        func model(_ name: String, cost: Double) -> JSON {
            ["name": name, "in": 12800, "out": 8200, "cr": 180000, "cw": 0,
             "cached": 180000, "thoughts": 3500, "cost": cost, "pin": 2.0, "pout": 12.0]
        }

        let claudeEmpty: JSON = ["in": 0, "out": 0, "cr": 0, "cw": 0, "hit": 0, "cost": 0, "models": [], "sessions": 0]
        let claude: JSON = [
            "in": 780_000, "out": 210_000, "cr": 9_400_000, "cw": 790_000, "hit": 85.7,
            "cost": 14.85, "sessions": 4,
            "models": [
                ["name": "Opus 5.5", "in": 490_000, "out": 130_000, "cr": 5_720_000, "cw": 560_000,
                 "cost": 10.60, "pin": 4, "pout": 20, "pcr": 0.2],
                ["name": "Sonnet 5.5", "in": 290_000, "out": 80_000, "cr": 3_680_000, "cw": 230_000,
                 "cost": 4.25, "pin": 2, "pout": 10, "pcr": 0.2],
            ],
            "perf": [
                "tps": 69.0, "ttft": 1.5, "n": 86, "tn": 72,
                "models": [
                    "Opus 5.5": ["tps": 58.0, "ttft": 1.8, "n": 34],
                    "Sonnet 5.5": ["tps": 84.0, "ttft": 1.2, "n": 52],
                ],
            ],
        ]
        func codexModel(_ name: String, input: Int, output: Int, cached: Int, reasoning: Int) -> JSON {
            let cost = (Double(input) * 10 + Double(output) * 26 + Double(cached) * 0.5) / 1_000_000
            return ["name": name, "in": input, "out": output, "cr": cached, "reason": reasoning,
                    "cost": cost, "pin": 10, "pout": 26, "pcr": 0.5]
        }

        let codexModels = [
            codexModel(expandedModel, input: 1_480_000, output: 510_000, cached: 20_620_000, reasoning: 240_000),
            codexModel("GPT-6.2 Sol", input: 180_000, output: 50_000, cached: 4_070_000, reasoning: 31_000),
            codexModel("GPT-6.1 Terra", input: 100_000, output: 40_000, cached: 1_360_000, reasoning: 20_000),
        ]
        let codex: JSON = [
            "in": 1_760_000, "out": 600_000, "cached": 26_050_000, "reason": 291_000,
            "hit": 93.7, "cost": codexModels.compactMap { $0["cost"] as? Double }.reduce(0, +), "sessions": 41,
            "models": codexModels,
            "perf": [
                "tps": 118.0, "ttft": 1.1, "n": 155,
                "models": [
                    expandedModel: ["tps": 118.0, "ttft": 1.1, "n": 100],
                    "GPT-6.2 Sol": ["tps": 146.0, "ttft": 0.7, "n": 35],
                    "GPT-6.1 Terra": ["tps": 94.0, "ttft": 1.4, "n": 20],
                ],
            ],
        ]
        let reserve: JSON = [
            "in": 83000, "out": 61000, "cached": 329000, "reason": 31000, "hit": 79.9,
            "cost": 1.79, "sessions": 2,
            "models": [["name": "GPT-Reserve", "in": 83_000, "out": 61_000, "cr": 329_000,
                        "reason": 31_000, "cost": 1.79]],
        ]
        let geminiEmpty: JSON = ["in": 0, "out": 0, "cached": 0, "thoughts": 0, "hit": 0, "cost": 0, "models": [], "sessions": 0]
        let gemini: JSON = [
            "in": 860000, "out": 230000, "cached": 5220000, "thoughts": 150000,
            "hit": 85.9, "cost": 6.82, "sessions": 12,
            "models": [model("Gemini 3.5 Flash", cost: 4.75), model("Claude Sonnet 4.6", cost: 2.07)],
            "perf": [
                "tps": 109.2, "ttft": 1.24, "n": 32,
                "models": [
                    "Gemini 3.5 Flash": ["tps": 144.3, "ttft": 0.74, "n": 22],
                    "Claude Sonnet 4.6": ["tps": 60.1, "ttft": 1.57, "n": 10],
                ],
            ],
        ]
        let pi: JSON = [
            "in": 144000, "out": 92000, "cr": 2790000, "cw": 281000, "reason": 0,
            "hit": 86.8, "cost": 0.55, "sessions": 12,
            "models": [model("DeepSeek V4 Flash", cost: 0.55), model("Unknown model", cost: 0)],
            "perf": ["tps": 63.1, "n": 25, "en": 25,
                     "models": ["DeepSeek V4 Flash": ["tps": 63.1, "n": 25, "en": 25]]],
        ]
        let windows: [JSON] = [
            ["id": "antigravity-gemini-weekly", "title": "Gemini 周", "usage_known": true, "used_pct": 38, "reset": now + 249000], // l10n-ignore
            ["id": "antigravity-gemini-5h", "title": "Gemini 5h", "usage_known": true, "used_pct": 78, "reset": now + 4500],
            ["id": "antigravity-3p-weekly", "title": "Claude/GPT 周", "usage_known": true, "used_pct": 74, "reset": now + 529000], // l10n-ignore
            ["id": "antigravity-3p-5h", "title": "Claude/GPT 5h", "usage_known": true, "used_pct": 90, "reset": now - 120],
            ["id": "antigravity-gemini-argon-weekly", "title": "Gemini 4 Argon 周", "usage_known": true, "used_pct": 5, "reset": now + 249000], // l10n-ignore
        ]
        let snapshot: JSON = [
            "claude": [
                "ranges": ranges(claude, empty: claudeEmpty), "session_name": "", "session_total": 0,
                "q5": 76, "q5_reset": now - 600, "q5_stale": true,
                "q7": 32, "q7_reset": now + 382000,
                "qf": 26, "qf_reset": now + 382000, "q_updated": now - 960,
            ] as JSON,
            "codex": [
                "ranges": ranges(codex, empty: [:]), "reserve_ranges": ranges(reserve, empty: [:]),
                "p5": 57, "r5": now + 6400, "pw": 22, "rw": now + 268000, "plan": "Pro",
                "reserve_quota": ["used_percent": 11.5, "resets_at": now + 268000],
                "reset_cards": ["count": 2, "expires": [now + 150000, now + 545000]],
            ] as JSON,
            "gemini": ["ranges": ranges(gemini, empty: geminiEmpty)],
            "antigravity": ["available": true, "plan": "Ultra", "updated": now - 231, "windows": windows] as JSON,
            "pi": ["ranges": ranges(pi, empty: [:])],
            "opencode": ["ranges": ranges([:], empty: [:]), "quota": [
                "available": true, "account_key": "preview", "updated": now,
                "windows": [
                    ["id": GoWindow.rolling.rawValue, "used_pct": 32, "reset": now + 8400],
                    ["id": GoWindow.week.rawValue, "used_pct": 85, "reset": now + 144000],
                    ["id": GoWindow.month.rawValue, "used_pct": 56, "reset": now + 1296000]
                ] as [JSON]
            ] as JSON] as JSON,
        ]
        return try Usage.decode(from: JSONSerialization.data(withJSONObject: snapshot))
    }
}
#endif

#if DEBUG
extension InsightData {
    static var preview: InsightData {
        let models = [("opencode", "Muse Ember 1.1", 360.2, 1.91), ("opencode", "DeepSeek V4.1 Flash Fast", 346.4, 9.48),
                      ("gemini", "Gemini 3.5 Flash Lite", 326.6, 0.98), ("opencode", "DeepSeek V4.1 Flash 1214", 252.9, 5.48),
                      ("gemini", "Gemini 4 Neon", 162.3, 5.56), ("codex", "GPT-6.1 Sol", 108.2, 1.3),
                      ("claude", "Opus", 86.4, 1.7)]
        var rows: [Row] = []
        var sessions: [Session] = []
        for offset in 0..<14 {
            let date = InsightDates.key(InsightDates.calendar.date(byAdding: .day, value: -offset, to: Date()) ?? Date())
            for (index, item) in models.enumerated() {
                let speed = item.2 + sin(Double(offset * 4 + index)) * 14
                let bucket = Int(log(item.3 / 0.05) / log(1.05)) + 1
                let stats = PerfModelStat(tps: speed, ttft: item.3, n: 100, o: 10000, g: 10000 / speed, tn: 100,
                                          th: [String(bucket): 85, String(bucket+6): 8, String(bucket+10): 7])
                let device = DeviceScope.localLedgerKey
                let tokens = 35000 + (offset * 79391 + index * 5267) % 175000
                let cost = Double(tokens) * (0.000015 + Double(index) * 0.000002)
                let thinking = 7390 - index * 840
                rows.append(Row(date: date, device: device, tool: item.0, model: item.1, tokens: tokens,
                                cost: cost, input: 7500, read: tokens - 17500, output: 10000 - thinking,
                                thinking: thinking, uncachedCost: 0.05, perf: stats))
                sessions.append(Session(date: date, device: device, tool: item.0, name: "sample-\(index)-\(offset)",
                                        project: "Meterly", model: item.1, tokens: tokens, cost: cost,
                                        seconds: index == 2 ? nil : Double(tokens / 240)))
            }
        }
        return .init(rows: rows, sessions: sessions, spikes: [], warnings: [])
    }
}
#endif
