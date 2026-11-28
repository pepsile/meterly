#if DEBUG
import AppKit
import SwiftUI

enum PanelPreview {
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
        L10n.forcedLanguage = .zh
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
        defaults.register(defaults: ["syncEnabled": true, "showAllDevices": true,
                                     "deviceName": "Preview Mac", "sitReminderOn": true])
        let store = Store(offline: true, defaults: defaults, quotaHistoryURL: fixtures.appendingPathComponent("quota-history.json"))
        let usage = try fixture(now: now)
        let dashboard = dashboardFixture(now: now)
        store.localUsage = usage
        store.allDevicesUsage = usage
        store.peers = ["Preview Home", "Preview Office"].enumerated().map { index, name in
            PeerDevice(deviceId: name, lastSync: Date(timeIntervalSince1970: Double(now - (index + 1) * 120)),
                       usage: usage, rangeBounds: [:])
        }
        store.applyDisplayMode(updateStatusTitle: false)
        store.lastUpdated = L("更新 %@", "14:28")
        store.syncSucceeded = true
        store.syncStatus = L("同步设置已保存")
        seedHistory(store.quotaHistory, now: now)
        defer { store.quotaHistory.flushPendingWrites() }

        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            let layout = PanelLayoutContext()
            let visibleFrame = NSRect(x: 0, y: 0, width: 1440, height: 960)
            for cards in MainPanelLayout.allCases {
                let probe = PanelView(store: store, scrollable: false, layoutOverride: cards)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                let host = NSHostingController(rootView: probe)
                host.view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let fitting = host.sizeThatFits(in: CGSize(width: cards.width, height: .greatestFiniteMagnitude))
                layout.update(fitting: fitting, anchorVisibleFrame: visibleFrame, fallbackVisibleFrame: nil)
                let content = PanelView(store: store, layout: layout, layoutOverride: cards)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                try renderPanel(content, size: layout.contentSize, scheme: scheme,
                                to: output, name: "panel-\(cards.rawValue)-\(name)")
            }
            let wideSize = CGSize(width: PanelPage.detail.width(cardWidth: layout.contentSize.width),
                                  height: layout.contentSize.height)
            for pane in DashboardView.Pane.allCases {
                layout.page = .detail
                let content = PanelView(
                    store: store, layout: layout, detailPane: pane,
                    dashboardFixture: dashboard, projectFixture: projectFixture(now: now), preview: true)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                try renderPanel(content, size: wideSize, scheme: scheme,
                                to: output, name: "detail-\(pane.rawValue)-\(name)")
            }
            for tab in SettingsView.Tab.allCases {
                layout.page = .settings
                let content = PanelView(store: store, layout: layout, settingsTab: tab, preview: true)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                try renderPanel(content, size: wideSize, scheme: scheme,
                                to: output, name: "settings-\(tab.rawValue)-\(name)")
            }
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
        return DashboardPayload(daily: daily, models: [], wrapped: WrappedData())
    }

    private static func projectFixture(now: Int) -> [TrailProject] {
        let today = Date(timeIntervalSince1970: Double(now))
        return ["meterly", "sync-dashboard", "workbench", "collector", "daily-report", "dotfiles"]
            .enumerated().map { index, name in
                let day = Calendar.current.date(byAdding: .day, value: -[0, 0, 1, 5, 13, 18][index], to: today) ?? today
                return TrailProject(path: "~/work/" + name, name: name, last_active: dayKey(day),
                                    sessions: 30 - index * 4, tokens: 204_500_000 / (index + 1),
                                    cost: 524.80 / Double(index + 1),
                                    top_model: index.isMultiple(of: 2) ? "GPT-5.6 Sol" : "Claude Opus 4.7",
                                    tools: index.isMultiple(of: 2) ? ["codex", "claude"] : ["pi", "gemini"],
                                    ports: index == 0 ? [5173] : index == 2 ? [3000, 4000] : nil)
            }
    }

    private static func dayKey(_ day: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day)
    }

    private static func quotaDetail(now: Int) -> QuotaDetailPayload {
        let duration = 7 * 24 * 3_600
        let end = now + 4 * 24 * 3_600
        let cycles = (0..<5).flatMap { index -> [QuotaCycle] in
            ["claude", "codex"].map { tool in
                QuotaCycle(tool: tool, window: "week", start: end - (index + 1) * duration,
                           end: end - index * duration, used_pct: index == 0 ? 17 : Double(55 + index * 8),
                           tokens: 61_200_000 + index * 23_000_000, cost: 78.40 + Double(index) * 32,
                           devices: ["本机": 38_400_000, "Preview Home": 15_600_000, "Preview Office": 7_200_000], // l10n-ignore
                           approx: false, current: index == 0)
            }
        }
        return QuotaDetailPayload(daily: [], cycles: cycles,
                                  devices: ["本机", "Preview Home", "Preview Office"], missing: [], now: now) // l10n-ignore
    }

    private static func seedHistory(_ history: QuotaHistoryStore, now: Int) {
        for step in (0...24).reversed() {
            let date = Date(timeIntervalSince1970: Double(now - step * 3_600))
            let used = Double(24 - step)
            history.record(QuotaCapture(claudeFiveHourRemaining: 100 - (used.truncatingRemainder(dividingBy: 12) * 4),
                                        claudeWeekRemaining: 100 - used * 0.7,
                                        claudeFableWeekRemaining: 100 - used * 0.9,
                                        codexWeekRemaining: 100 - used * 1.2), at: date)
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
            "in": 264000, "out": 820000, "cr": 68540000, "cw": 7120000, "hit": 90.3,
            "cost": 48.65, "sessions": 23,
            "models": [model("Claude Opus 4.7", cost: 35.30), model("Claude Sonnet 4.6", cost: 13.35)],
            "perf": [
                "tps": 54.2, "ttft": 1.84, "n": 86, "tn": 72,
                "models": [
                    "Claude Opus 4.7": ["tps": 48.1, "ttft": 2.04, "n": 34],
                    "Claude Sonnet 4.6": ["tps": 67.4, "ttft": 1.19, "n": 52],
                ],
            ],
        ]
        let codex: JSON = [
            "in": 2610000, "out": 710000, "cached": 29600000, "reason": 440000,
            "hit": 91.9, "cost": 29.43, "sessions": 41,
            "models": [model("GPT-5.6 Sol", cost: 24.35), model("GPT-5.6 Luna", cost: 5.08)],
            "perf": [
                "tps": 97.4, "ttft": 0.82, "n": 155,
                "models": [
                    "GPT-5.6 Sol": ["tps": 84.8, "ttft": 1.12, "n": 120],
                    "GPT-5.6 Luna": ["tps": 132.7, "ttft": 0.55, "n": 35],
                ],
            ],
        ]
        let reserve: JSON = [
            "in": 83000, "out": 61000, "cached": 329000, "reason": 31000, "hit": 79.9,
            "cost": 1.79, "sessions": 2, "models": [model("GPT-Reserve", cost: 1.79)],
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
            ["id": "antigravity-gemini-weekly", "title": "Gemini | 周", "usage_known": true, "used_pct": 38, "reset": now + 249000], // l10n-ignore
            ["id": "antigravity-gemini-5h", "title": "Gemini | 5h", "usage_known": true, "used_pct": 78, "reset": now + 4500],
            ["id": "antigravity-3p-weekly", "title": "Claude / GPT-OSS | 周", "usage_known": true, "used_pct": 74, "reset": now + 529000], // l10n-ignore
            ["id": "antigravity-3p-5h", "title": "Claude / GPT-OSS | 5h", "usage_known": true, "used_pct": 90, "reset": now - 120],
            ["id": "antigravity-gemini-argon-weekly", "title": "Gemini Argon | 周", "usage_known": true, "used_pct": 5, "reset": now + 249000], // l10n-ignore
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
            "opencode": ["ranges": ranges([:], empty: [:])],
        ]
        return try Usage.decode(from: JSONSerialization.data(withJSONObject: snapshot))
    }
}
#endif
