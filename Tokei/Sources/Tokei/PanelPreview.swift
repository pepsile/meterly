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
        Updater.shared.showAvailableUpdateForPreview()

        let defaults = UserDefaults(suiteName: "com.tokei.panel-preview.\(UUID())")!
        defaults.register(defaults: ["syncEnabled": true, "showAllDevices": true])
        let store = Store(offline: true, defaults: defaults)
        let now = Int(Date().timeIntervalSince1970)
        let usage = try fixture(now: now)
        store.usage = usage
        store.localUsage = usage
        store.allDevicesUsage = usage
        store.peers = ["Preview A", "Preview B"].map {
            PeerDevice(deviceId: $0, lastSync: Date(timeIntervalSince1970: Double(now)),
                       usage: usage, rangeBounds: [:])
        }
        store.lastUpdated = L("更新 %@", "14:28")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        for layout in MainPanelLayout.allCases {
            for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
                let content = PanelView(store: store, scrollable: false, layoutOverride: layout)
                    .defaultAppStorage(defaults)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                guard let image = renderer.cgImage,
                      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let url = output.appendingPathComponent("panel-\(layout.rawValue)-\(name).png")
                try png.write(to: url, options: .atomic)
                print(url.path)
            }
        }
        try renderMenuBarMarks(to: output.appendingPathComponent("menubar-marks.png"))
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
            ["id": "gemini-weekly", "title": "Gemini | 周", "used_pct": 38, "reset": now + 249000], // l10n-ignore
            ["id": "gemini-5h", "title": "Gemini | 5h", "used_pct": 78, "reset": now + 4500],
            ["id": "claude-gpt-weekly", "title": "Claude / GPT-OSS | 周", "used_pct": 74, "reset": now + 529000], // l10n-ignore
            ["id": "claude-gpt-5h", "title": "Claude / GPT-OSS | 5h", "used_pct": 90, "reset": now - 120],
            ["id": "gemini-argon-weekly", "title": "Gemini Argon | 周", "used_pct": 5, "reset": now + 249000], // l10n-ignore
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
