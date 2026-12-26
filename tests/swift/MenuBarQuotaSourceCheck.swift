import AppKit
import SwiftUI
import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure.assertion(message) }
}

/// main.swift 有顶层语句，无法 -parse-as-library 编入；这里只补 MenuBarStyle 用到的颜色常量。
final class AppDelegate {
    static let claudeColor = NSColor(red: 0.92, green: 0.52, blue: 0.40, alpha: 1)
    static let codexColor  = NSColor(red: 0.42, green: 0.68, blue: 0.98, alpha: 1)
}

enum Theme {
    static let claude = Color.orange
    static let codex = Color.blue
    static let gemini = Color.purple
    static let opencode = Color.cyan
}

enum DataLoader {
    static func runScriptRaw(args: [String], timeout: Double) -> (stdout: String, exitCode: Int32, timedOut: Bool) {
        fatalError("Menu bar model checks must never invoke the collector")
    }
}

@main
struct MenuBarQuotaSourceCheck {
    static func main() throws {
        // 断言的是中文输出，不能随跑测试那台机器的系统语言变化。
        L10n.forcedLanguage = .zh
        _ = NSApplication.shared

        try checkSourceIdentity()
        try checkDefaults()
        try checkDefaultMetricsUnchanged()
        try checkReading()
        try checkAntigravity()
        try checkGeminiWeekJitter()
        try checkRenderable()
        try checkDensity()
        try checkSlots()
        try checkLogosAndStyles()
        try checkTokenUsage()
        try checkNotificationTargets()

        print("menu bar quota source checks passed")
    }

    private static func checkNotificationTargets() throws {
        var usage = try decodeFixture(fixtureJSON)
        usage.claude.q_updated = 1001
        usage.codex.q_updated = 1002
        usage.codex.plan = "pro"
        usage.antigravity.account_key = "ag00112233445566"
        usage.antigravity.updated = 1003
        usage.opencode.quota?.account_key = "oc00112233445566"
        usage.opencode.quota?.updated = 1004

        try expect(
            QuotaNotifications.alertTarget(for: .claude5h, in: usage, claude: "claude-login")
                == .init(account: "claude-login", updated: 1001),
            "Claude alert target should use Claude source and q_updated"
        )
        try expect(
            QuotaNotifications.alertTarget(for: .codexWeek, in: usage, claude: "claude-login")
                == .init(account: "pro", updated: 1002),
            "Codex alert target should use Codex plan and q_updated"
        )
        try expect(
            QuotaNotifications.alertTarget(for: .antigravityGeminiWeek, in: usage, claude: "claude-login")
                == .init(account: "ag00112233445566", updated: 1003),
            "Antigravity alert target should use Antigravity account_key and updated"
        )
        for source: MenuBarQuotaSource in [.opencodeGo5h, .opencodeGoWeek, .opencodeGoMonth] {
            try expect(
                QuotaNotifications.alertTarget(for: source, in: usage, claude: "claude-login")
                    == .init(account: "oc00112233445566", updated: 1004),
                "OpenCode Go alert target must use OpenCode Go account_key and updated, not Antigravity"
            )
        }

        // OpenCode Go notifications must still resolve even when Antigravity is unconfigured.
        usage.antigravity.account_key = nil
        usage.antigravity.account = nil
        usage.antigravity.updated = nil
        try expect(
            QuotaNotifications.alertTarget(for: .antigravityGeminiWeek, in: usage, claude: "claude-login") == nil,
            "Antigravity alert target requires an account identity"
        )
        try expect(
            QuotaNotifications.alertTarget(for: .opencodeGo5h, in: usage, claude: "claude-login")
                == .init(account: "oc00112233445566", updated: 1004),
            "OpenCode Go alert target must work without Antigravity"
        )

        // Legacy OpenCode Go readings without account_key fall back cleanly to plan/default.
        usage.opencode.quota?.account_key = nil
        try expect(
            QuotaNotifications.alertTarget(for: .opencodeGoWeek, in: usage, claude: "claude-login")
                == .init(account: "Go", updated: 1004),
            "OpenCode Go alert target should fall back to plan when account_key is absent"
        )

        usage.opencode.quota?.available = false
        try expect(
            QuotaNotifications.alertTarget(for: .opencodeGoMonth, in: usage, claude: "claude-login") == nil,
            "Unavailable OpenCode Go quota must not produce an alert target"
        )
    }

    private static func checkTokenUsage() throws {
        let ud = UserDefaults.standard
        let keys = [MenuBarContent.defaultsKey, MenuBarTokenPeriod.defaultsKey] + MenuBarTokenSource.allCases.map(\.defaultsKey)
        defer { keys.forEach { ud.removeObject(forKey: $0) } }
        keys.forEach { ud.removeObject(forKey: $0) }
        try expect(MenuBarContent.current == .quota, "existing users retain quota mode")
        try expect(MenuBarTokenPeriod.current == .today, "token mode starts with today")
        try expect(MenuBarTokenSource.allCases.filter(\.isEnabled) == [.claude, .codex], "default token sources")
        ud.set("invalid", forKey: MenuBarContent.defaultsKey)
        try expect(MenuBarContent.current == .quota, "unknown content preference falls back safely")
        ud.set("tokens", forKey: MenuBarContent.defaultsKey)
        ud.set("cycle", forKey: MenuBarTokenPeriod.defaultsKey)
        try expect(MenuBarContent.current == .tokens && MenuBarTokenPeriod.current == .cycle, "preferences persist independently")

        var usage = try decodeFixture(fixtureJSON)
        usage.claude.ranges.today.in = 100
        usage.claude.ranges.today.out = 20
        usage.claude.ranges.today.cr = 30
        usage.claude.ranges.today.cw = 40
        usage.codex.ranges.today = CodexRange(in: 100, cached: 200, out: 50, reason: 40)
        usage.codex.reserveRanges = usage.codex.ranges
        usage.codex.reserveRanges?.today = CodexRange(in: 10, cached: 20, out: 30, reason: 25)
        let claude = MenuBarTokenSource.claude.metric(in: usage, period: .today, detail: nil, ledgerDeviceKey: DeviceScope.localLedgerKey)
        let codex = MenuBarTokenSource.codex.metric(in: usage, period: .today, detail: nil, ledgerDeviceKey: DeviceScope.localLedgerKey)
        try expect(claude.tokens == 190, "Claude input, output, cache read and write counted once")
        try expect(codex.tokens == 410, "Codex reserve included, reasoning never counted twice")
        try expect(codex.accessibilitySummary.contains("Codex 今日 410 Token"), "tooltip identifies tool, period and exact count")
        let single = MenuBarTitleRenderer.metricsForDisplay([claude, codex], density: .lowest)
        try expect(single.first?.tokens == 410, "single token view picks the largest usage")
        for style in MenuBarStyle.allCases {
            let image = MenuBarTitleRenderer.render(style: style, density: .full, keepAwake: false, metrics: [claude, codex])
            try expect(image.size.width > 18, "token mode displays values next to the app icon")
            try expect(image.isTemplate == (style == .system), "token mode follows the selected style")
        }

        usage.claude.q7_reset = 2000
        let json = #"{"daily":[],"cycles":[{"tool":"claude","start":500,"end":2000,"tokens":1000,"devices":{"本机":300,"peer":700},"approx":false,"current":true}],"devices":["本机","peer"],"missing":[],"now":1000}"#
        var detail = try JSONDecoder().decode(QuotaDetailPayload.self, from: Data(json.utf8))
        func current(_ value: QuotaDetailPayload?, key: String? = DeviceScope.localLedgerKey, at: Int = 1000) -> MenuBarMetric {
            MenuBarTokenSource.claude.metric(in: usage, period: .cycle, detail: value, ledgerDeviceKey: key, at: at)
        }
        try expect(current(detail).tokens == 300 && current(detail, key: nil).tokens == 1000, "cycle respects local/all-device scope")
        try expect(current(detail, key: "peer").tokens == 700, "peer cycle selects that peer's ledger")
        try expect(current(detail, key: "missing").tokens == nil, "an unknown peer ledger stays unknown")
        try expect(current(nil).value == "—" && !current(nil).accessibilitySummary.contains("已重置"), "missing cycles never masquerade as zero or quota reset")
        try expect(current(detail, at: 2000).tokens == nil, "expired cycle cannot leak into a new period")
        detail.cycles[0].end = 2120
        try expect(current(detail).tokens == 300, "120-second reset jitter accepted")
        detail.cycles[0].end = 2121
        try expect(current(detail).tokens == nil, "different reset rejected")
        detail.cycles[0].end = 2000
        detail.cycles[0].approx = true
        try expect(current(detail).value == "≈300", "approximate period counts are labeled")
        detail.cycles[0].devices = ["peer": 1000]
        try expect(current(detail).tokens == 0, "zero local usage remains zero")
        detail.cycles[0].devices = [:]
        try expect(current(detail).tokens == nil, "legacy unknown scope cannot use all-device count")

        usage.antigravity = try JSONDecoder().decode(ProviderQuotaStat.self, from: Data(#"{"windows":[{"id":"antigravity-gemini-weekly","reset":2000},{"id":"antigravity-3p-weekly","reset":2500},{"id":"antigravity-gemini-5h","reset":1100}]}"#.utf8))
        let ag = #"{"daily":[],"cycles":[{"tool":"antigravity","window_id":"antigravity-gemini-weekly","start":500,"end":2000,"tokens":100,"devices":{"本机":60,"peer":40},"approx":false,"current":true},{"tool":"antigravity","window_id":"antigravity-3p-weekly","start":500,"end":2500,"tokens":200,"devices":{"本机":200},"approx":true,"current":true},{"tool":"antigravity","window_id":"antigravity-gemini-5h","start":500,"end":1100,"tokens":9999,"devices":{"本机":9999},"approx":false,"current":true}],"devices":["本机","peer"],"missing":[],"now":1000}"#
        var agDetail = try JSONDecoder().decode(QuotaDetailPayload.self, from: Data(ag.utf8))
        let agMetric = MenuBarTokenSource.antigravity.metric(in: usage, period: .cycle, detail: agDetail, ledgerDeviceKey: nil, at: 1000)
        try expect(agMetric.tokens == 300 && agMetric.approximate, "Antigravity sums weekly pools once, never the 5h window")
        try expect(MenuBarTokenSource.antigravity.metric(in: usage, period: .cycle, detail: agDetail,
                                                         ledgerDeviceKey: "peer", at: 1000).tokens == 40,
                   "synced Antigravity events are attributed to the device that produced them")
        try expect(MenuBarTokenSource.antigravity.metric(in: usage, period: .cycle, detail: agDetail,
                                                         ledgerDeviceKey: "offline", at: 1000).tokens == nil,
                   "a device without a synced ledger cannot be attributed")
        agDetail.cycles.remove(at: 1)
        try expect(MenuBarTokenSource.antigravity.metric(in: usage, period: .cycle, detail: agDetail, ledgerDeviceKey: DeviceScope.localLedgerKey, at: 1000).tokens == nil,
                   "missing Antigravity pool cannot silently undercount the tool")
    }

    private static func checkSourceIdentity() throws {
        let order = MenuBarQuotaSource.allCases.map(\.rawValue)
        try expect(order == ["claude5h", "claudeWeek", "claudeFable",
                             "codex5h", "codexWeek",
                             "antigravityGeminiWeek", "antigravityGemini5h", "antigravityClaudeGPTWeek",
                             "antigravityClaudeGPT5h", "antigravityArgonWeek",
                             "opencodeGo5h", "opencodeGoWeek", "opencodeGoMonth"],
                   "quota source order changed: \(order)")

        // 这两个 key 已经发布过，存的本来就是这两个窗口的开关。
        // 改名等于把老用户的选择抹掉，所以在这里钉死。
        try expect(MenuBarQuotaSource.claude5h.defaultsKey == "menuBarQuotaClaude",
                   "claude5h must keep the published key: \(MenuBarQuotaSource.claude5h.defaultsKey)")
        try expect(MenuBarQuotaSource.codexWeek.defaultsKey == "menuBarQuotaCodex",
                   "codexWeek must keep the published key: \(MenuBarQuotaSource.codexWeek.defaultsKey)")
        try expect(MenuBarQuotaSource.codex5h.defaultsKey == "menuBarQuotaCodex5h",
                   "codex5h key wrong: \(MenuBarQuotaSource.codex5h.defaultsKey)")

        let keys = Set(MenuBarQuotaSource.allCases.map(\.defaultsKey))
        try expect(keys.count == MenuBarQuotaSource.allCases.count, "duplicate defaults key")

        // 标签必须写清是哪个窗口，这是用户能分辨谁是谁的前提。
        let labels = MenuBarQuotaSource.allCases.map(\.label)
        try expect(labels == ["Claude 5h", "Claude 周", "Claude Fable",
                              "Codex 5h", "Codex 周",
                              "Antigravity Gemini 周", "Antigravity Gemini 5h", "Antigravity Claude/GPT 周",
                              "Antigravity Claude/GPT 5h", "Antigravity Gemini 4 Argon 周",
                              "OpenCode Go 5h", "OpenCode Go 周", "OpenCode Go 月"],
                   "window labels changed: \(labels)")

        let defaultOn = MenuBarQuotaSource.allCases.filter(\.defaultEnabled).map(\.rawValue)
        try expect(defaultOn == ["claude5h", "codexWeek"],
                   "only the two historically-on windows may default on: \(defaultOn)")

        let logos = MenuBarQuotaSource.allCases.map(\.logo)
        try expect(logos == [.claude, .claude, .claude, .openAI, .openAI,
                             .gemini, .gemini, .gemini, .gemini, .gemini,
                             .opencode, .opencode, .opencode], "provider logo mapping")
    }

    private static func checkDefaults() throws {
        let ud = UserDefaults.standard
        let keys = MenuBarQuotaSource.allCases.map(\.defaultsKey)
        defer { keys.forEach { ud.removeObject(forKey: $0) } }

        keys.forEach { ud.removeObject(forKey: $0) }
        for source in MenuBarQuotaSource.allCases {
            try expect(source.isEnabled == source.defaultEnabled,
                       "unset key must fall back to default: \(source.rawValue)")
        }

        ud.set(true, forKey: MenuBarQuotaSource.claudeWeek.defaultsKey)
        try expect(MenuBarQuotaSource.claudeWeek.isEnabled, "claudeWeek opt-in ignored")
        try expect(MenuBarQuotaSource.claude5h.isEnabled,
                   "opting into the weekly window must not affect Claude 5h")

        ud.set(false, forKey: MenuBarQuotaSource.codexWeek.defaultsKey)
        try expect(!MenuBarQuotaSource.codexWeek.isEnabled, "codexWeek opt-out ignored")
        try expect(!MenuBarQuotaSource.codex5h.isEnabled,
                   "codex5h must stay off on its own key")
    }

    /// 没碰过设置的用户，状态栏必须和改动前一模一样。
    private static func checkDefaultMetricsUnchanged() throws {
        let ud = UserDefaults.standard
        let keys = MenuBarQuotaSource.allCases.map(\.defaultsKey)
        defer { keys.forEach { ud.removeObject(forKey: $0) } }
        keys.forEach { ud.removeObject(forKey: $0) }

        let usage = try decodeFixture(fixtureJSON)
        let metrics = MenuBarQuotaSource.metrics(in: usage)
        try expect(metrics.map(\.kind.displayName) == ["Claude 5h", "Codex 周"],
                   "default pair changed: \(metrics.map(\.kind.displayName))")
        try expect(metrics.map(\.value) == ["80", "65"],
                   "default values changed: \(metrics.map(\.value))")

    }

    private static func checkReading() throws {
        let ud = UserDefaults.standard
        let keys = MenuBarQuotaSource.allCases.map(\.defaultsKey)
        defer { keys.forEach { ud.removeObject(forKey: $0) } }
        keys.forEach { ud.set(true, forKey: $0) }

        let usage = try decodeFixture(fixtureJSON)
        let used = MenuBarQuotaSource.allCases.map { $0.reading(in: usage).value }
        try expect(used == [20, 40, 10, 88, 35, 17, 19, 23, 29, 31, 15, 28, 12], "reading mapped to the wrong field: \(used)")

        // 模型里存已用百分比，状态栏显示剩余，别把 100-x 丢了。
        let metrics = MenuBarQuotaSource.metrics(in: usage)
        try expect(metrics.map(\.value) == ["80", "60", "90", "12", "65", "83", "81", "77", "71", "69", "85", "72", "88"],
                   "remaining conversion or order wrong: \(metrics.map(\.value))")

        // 账号没有这个窗口 → 整项不出现。
        var missingFable = usage
        missingFable.claude.qf = nil
        try expect(MenuBarQuotaSource.metrics(in: missingFable).map(\.kind.displayName)
                    == ["Claude 5h", "Claude 周", "Codex 5h", "Codex 周",
                        "Antigravity Gemini 周",
                        "Antigravity Gemini 5h", "Antigravity Claude/GPT 周",
                        "Antigravity Claude/GPT 5h", "Antigravity Gemini 4 Argon 周",
                        "OpenCode Go 5h", "OpenCode Go 周", "OpenCode Go 月"],
                   "a nil window must drop out entirely")

        // 数据过期 → 照常显示上次读到的数（标记 stale，状态栏变淡），不再整项消失。
        var staleCodex5h = usage
        staleCodex5h.codex.p5_stale = true
        let stale = MenuBarQuotaSource.metrics(in: staleCodex5h)
            .first { $0.kind.displayName == "Codex 5h" }
        try expect(stale?.value == "12" && stale?.stale == true && stale?.remaining == 12,
                   "a stale window keeps its last reading, marked stale")

        // 窗口已经重置：上一个窗口的数不能冒充，写「—」
        staleCodex5h.codex.r5 = Int(Date().timeIntervalSince1970) - 60
        let reset = MenuBarQuotaSource.metrics(in: staleCodex5h)
            .first { $0.kind.displayName == "Codex 5h" }
        try expect(reset?.value == "—" && reset?.remaining == nil && reset?.stale == true,
                   "a window that reset since the reading shows a dash")
    }

    private static func checkAntigravity() throws {
        let ud = UserDefaults.standard
        let keys = MenuBarQuotaSource.allCases.map(\.defaultsKey)
        defer { keys.forEach { ud.removeObject(forKey: $0) } }
        keys.forEach { ud.set(false, forKey: $0) }
        ud.set(true, forKey: MenuBarQuotaSource.codexWeek.defaultsKey)
        let gemini = MenuBarQuotaSource.antigravityGeminiWeek
        ud.set(true, forKey: gemini.defaultsKey)

        var usage = try decodeFixture(fixtureJSON)
        let metrics = MenuBarQuotaSource.metrics(in: usage)
        let displayed = MenuBarTitleRenderer.metricsForDisplay(metrics, density: .full)
        try expect(displayed.map(\.kind.displayName) == ["Codex 周", "Antigravity Gemini 周"]
            && displayed.map(\.value) == ["65", "83"], "Antigravity should fill the second slot next to Codex")
        try expect(displayed[1].accessibilitySummary.contains("Antigravity Gemini 周")
            && displayed[1].accessibilitySummary.contains("83%"), "status item exposes the provider and real quota")

        usage.antigravity.windows[0].used_pct = 100
        try expect(MenuBarQuotaSource.metrics(in: usage).last?.remaining == 0,
                   "exhausted Antigravity still renders as 0% remaining")
        usage.antigravity.windows[0].usage_known = false
        try expect(!gemini.isRenderable(in: usage) && MenuBarQuotaSource.metrics(in: usage).count == 1,
                   "unknown Antigravity value cannot be displayed even if used_pct exists")
        usage.antigravity.windows[0].usage_known = true
        usage.antigravity.windows[0].used_pct = 17
        usage.antigravity.stale = true
        let old = MenuBarQuotaSource.metrics(in: usage).last
        try expect(old?.value == "83" && old?.stale == true,
                   "stale Antigravity quota keeps its last known reading")
        usage.antigravity.stale = false
        usage.antigravity.windows[0].reset = Int(Date().timeIntervalSince1970) - 60
        let reset = MenuBarQuotaSource.metrics(in: usage).last
        try expect(reset?.value == "—" && reset?.stale == true,
                   "expired reset cannot show an old reading during the cache TTL")
        usage.antigravity.available = false
        try expect(!gemini.isRenderable(in: usage), "unavailable Antigravity must stay hidden")
    }

    private static func checkGeminiWeekJitter() throws {
        let defaults = UserDefaults.standard
        let source = MenuBarQuotaSource.antigravityGeminiWeek
        let decimal = SubscriptionQuotaPresentation.decimalKey
        defaults.set(true, forKey: source.defaultsKey)
        defaults.set(true, forKey: decimal)
        defer {
            defaults.removeObject(forKey: source.defaultsKey)
            defaults.removeObject(forKey: decimal)
            SubscriptionQuotaPresentation.setScope("")
        }
        var usage = try decodeFixture(fixtureJSON)
        let now = Int(Date().timeIntervalSince1970)
        usage.antigravity.windows[0].reset = now + 86400
        usage.antigravity.account_key = "first"
        func read(_ value: Double, _ sample: Int) -> MenuBarMetric? {
            usage.antigravity.windows[0].used_pct = 100 - value
            usage.antigravity.updated = now - 3600 + sample * 300
            SubscriptionQuotaPresentation.prepare(for: usage, claude: "login")
            return MenuBarQuotaSource.metrics(in: usage).last
        }
        try expect(read(97.446573, 0)?.value == "97.4", "initial reading")
        let rebound = read(97.719479, 1)
        try expect(rebound?.value == "97.4" && rebound?.remaining == 97.719479,
                   "a single upward spike changes neither the label nor the underlying sample's precision")
        try expect(read(97.719479, 1)?.value == "97.4", "replaying the cache cannot confirm a rebound")
        try expect(read(97.3, 2)?.value == "97.3", "a decrease is immediate")
        try expect(read(97.7, 3)?.value == "97.3", "hold a new small rebound")
        usage.antigravity.stale = true
        try expect(read(97.7, 4)?.value == "97.3", "stale data cannot confirm a rebound")
        usage.antigravity.stale = false
        try expect(read(97.7, 5)?.value == "97.7", "a second fresh reading confirms the rebound")
        try expect(read(99.4, 6)?.value == "99.4" && read(100, 7)?.value == "100.0", "large recoveries and full quota")
        try expect(read(97.3, 8)?.value == "97.3", "use the new baseline")
        usage.antigravity.windows[0].reset = now + 172800
        try expect(read(97.7, 9)?.value == "97.7", "reset starts a new window")
        usage.antigravity.account_key = "second"
        try expect(read(98.1, 10)?.value == "98.1", "account switch starts a new baseline")
    }

    private static func checkRenderable() throws {
        let ud = UserDefaults.standard
        let keys = MenuBarQuotaSource.allCases.map(\.defaultsKey)
        defer { keys.forEach { ud.removeObject(forKey: $0) } }
        keys.forEach { ud.set(true, forKey: $0) }

        let usage = try decodeFixture(fixtureJSON)

        // 过期的窗口照常占位。设置页的提示语和预览走这个谓词，
        // 必须和 metrics(in:) 完全一致，否则又会宣布状态栏没画的组合。
        var staleFable = usage
        staleFable.claude.qf_stale = true
        try expect(MenuBarQuotaSource.claudeFable.isRenderable(in: staleFable),
                   "a stale window keeps its place in the menu bar")
        for source in MenuBarQuotaSource.allCases {
            let rendered = MenuBarQuotaSource.metrics(in: staleFable)
                .contains { $0.kind == .quota(source) }
            try expect(rendered == source.isRenderable(in: staleFable),
                       "isRenderable disagrees with metrics for \(source.rawValue)")
        }

        // 用户的真实 Pro 账号：服务端只下发 7 天窗口，5h 那项压根不存在，
        // 但设置页照样列出开关，只是状态栏跳过它。
        var weeklyOnlyCodex = usage
        weeklyOnlyCodex.codex.p5 = nil
        try expect(!MenuBarQuotaSource.codex5h.isRenderable(in: weeklyOnlyCodex),
                   "codex5h cannot render when the server sends no 5h window")
        try expect(MenuBarQuotaSource.codexWeek.isRenderable(in: weeklyOnlyCodex),
                   "the weekly window must survive a missing 5h window")
    }

    private static func checkDensity() throws {
        let metrics = [
            MenuBarMetric(kind: .quota(.claude5h), value: "80", remaining: 80),
            MenuBarMetric(kind: .quota(.claudeWeek), value: "60", remaining: 60),
            MenuBarMetric(kind: .quota(.codex5h), value: "12", remaining: 12),
            MenuBarMetric(kind: .quota(.opencodeGo5h), value: "85", remaining: 85),
        ]

        let full = MenuBarTitleRenderer.metricsForDisplay(metrics, density: .full)
        try expect(full.map(\.value) == ["80", "60", "12"],
                   "full density must cap at three slots: \(full.map(\.value))")

        let lowest = MenuBarTitleRenderer.metricsForDisplay(metrics, density: .lowest)
        try expect(lowest.map(\.value) == ["12"], "lowest must pick the smallest remaining")

        let icon = MenuBarTitleRenderer.metricsForDisplay(metrics, density: .icon)
        try expect(icon.map(\.value) == ["12"], "icon density must track the lowest metric")

        // 单额度先在新鲜读数里挑：过期的旧数字再低也不抢位置
        var withStale = metrics
        withStale[2].stale = true
        let freshFirst = MenuBarTitleRenderer.metricsForDisplay(withStale, density: .lowest)
        try expect(freshFirst.map(\.value) == ["60"],
                   "lowest prefers fresh readings over a stale one: \(freshFirst.map(\.value))")
    }

    private static func checkSlots() throws {
        let ud = UserDefaults.standard
        let allKeys = MenuBarQuotaSource.allCases.map(\.defaultsKey) + MenuBarQuotaSlots.keys
        defer { allKeys.forEach { ud.removeObject(forKey: $0) } }
        allKeys.forEach { ud.removeObject(forKey: $0) }

        // 未配置槽位时，默认沿用 claude5h + codexWeek + nil
        try expect(MenuBarQuotaSlots.resolved(defaults: ud) == [.claude5h, .codexWeek, nil],
                   "legacy defaults should seed slots 1 and 2")

        // 支持自定义 3 个槽位顺序（含 OpenCode Go）
        MenuBarQuotaSlots.setSlot(0, to: .opencodeGo5h, defaults: ud)
        MenuBarQuotaSlots.setSlot(1, to: .antigravityGemini5h, defaults: ud)
        MenuBarQuotaSlots.setSlot(2, to: .codexWeek, defaults: ud)
        let usage = try decodeFixture(fixtureJSON)
        let ordered = MenuBarQuotaSource.metrics(in: usage)
        try expect(ordered.map(\.kind.displayName) == ["OpenCode Go 5h", "Antigravity Gemini 5h", "Codex 周"],
                   "slot ordering must be preserved: \(ordered.map(\.kind.displayName))")
        try expect(ordered.map(\.value) == ["85", "81", "65"],
                   "3-slot values wrong: \(ordered.map(\.value))")

        // 同一项选到新槽位时自动去重
        MenuBarQuotaSlots.setSlot(0, to: .codexWeek, defaults: ud)
        try expect(MenuBarQuotaSlots.resolved(defaults: ud) == [.codexWeek, .antigravityGemini5h, nil],
                   "moving an existing source to another slot must deduplicate")

        // 全设为空时返回空列表
        MenuBarQuotaSlots.save([nil, nil, nil], defaults: ud)
        try expect(MenuBarQuotaSlots.selectedSources(defaults: ud).isEmpty,
                   "clearing all three slots must disable quota metrics")
    }

    private static func checkLogosAndStyles() throws {
        let defaults = UserDefaults.standard
        defer { defaults.removeObject(forKey: MenuBarStyle.defaultsKey) }
        for old in ["symbols", "dots", "compact", "artistic", "palm"] {
            defaults.set(old, forKey: MenuBarStyle.defaultsKey)
            try expect(MenuBarStyle.current == .system, "obsolete style falls back to white")
        }
        try expect(MenuBarStyle.allCases == [.system, .color], "only two styles remain")

        let metrics = [
            MenuBarMetric(kind: .quota(.claudeWeek), value: "98", remaining: 98),
            MenuBarMetric(kind: .quota(.codexWeek), value: "85", remaining: 85),
        ]
        for style in MenuBarStyle.allCases {
            let dual = MenuBarTitleRenderer.render(style: style, density: .full, keepAwake: false, metrics: metrics)
            let single = MenuBarTitleRenderer.render(style: style, density: .lowest, keepAwake: false, metrics: metrics)
            let icon = MenuBarTitleRenderer.render(style: style, density: .icon, keepAwake: false, metrics: metrics)
            let fallback = MenuBarTitleRenderer.render(style: style, density: .full, keepAwake: false, metrics: [])
            try expect(dual.size.width > single.size.width + 12, "dual mode adds the second logo and value")
            try expect(single.size.width > icon.size.width, "single mode carries its provider logo and value")
            try expect(dual.isTemplate == (style == .system), "the system recolors only the white style")
            try expect(icon.size == fallback.size, "icon-only and empty states use the app icon")
        }
    }
    private static func decodeFixture(_ json: String) throws -> Usage {
        do {
            return try JSONDecoder().decode(Usage.self, from: Data(json.utf8))
        } catch {
            throw TestFailure.assertion("fixture decode failed: \(error)")
        }
    }

    /// 一个把六个窗口都发全了的账号：Claude q5/q7/qf、Codex p5/pw、Grok pct，用量互不相同便于定位串线。
    private static let fixtureJSON = """
    {
      "claude": {
        "ranges": {
          "today": {"hit": 40, "in": 1000, "out": 200, "cr": 100, "cw": 50, "cost": 1.25, "sessions": 2, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 40, "in": 3000, "out": 600, "cr": 300, "cw": 100, "cost": 3.0, "sessions": 5, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []}
        },
        "session_name": "demo",
        "session_total": 2,
        "q5": 20,
        "q7": 40,
        "qf": 10
      },
      "codex": {
        "ranges": {
          "today": {"hit": 20, "in": 100, "cached": 50, "out": 200, "reason": 10, "cost": 0.5, "sessions": 1, "models": []},
          "yesterday": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}
        },
        "p5": 88,
        "pw": 35
      },
      "gemini": {
        "ranges": {
          "today": {"hit": 10, "in": 80, "out": 20, "cached": 10, "thoughts": 5, "cost": 0.1, "sessions": 1, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []}
        }
      },
      "grok": {
        "ranges": {
          "today": {"tokens": 0, "sessions": 0},
          "yesterday": {"tokens": 0},
          "week": {"tokens": 0},
          "last_week": {"tokens": 0},
          "month": {"tokens": 0},
          "year": {"tokens": 0}
        },
        "pct": 25,
        "window": "week"
      },
      "antigravity": {
        "available": true,
        "windows": [
          {"id": "antigravity-gemini-weekly", "used_pct": 17},
          {"id": "antigravity-gemini-5h", "used_pct": 19},
          {"id": "antigravity-3p-weekly", "used_pct": 23},
          {"id": "antigravity-3p-5h", "used_pct": 29},
          {"id": "antigravity-gemini-argon-weekly", "used_pct": 31}
        ]
      },
      "hermes": {
        "ranges": {
          "today": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}
        }
      },
      "openclaw": {
        "ranges": {
          "today": {"tasks": 0, "completed": 0, "failed": 0, "hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []},
          "yesterday": {"tasks": 0, "completed": 0, "failed": 0, "models": []},
          "week": {"tasks": 0, "completed": 0, "failed": 0, "models": []},
          "last_week": {"tasks": 0, "completed": 0, "failed": 0, "models": []},
          "month": {"tasks": 0, "completed": 0, "failed": 0, "models": []},
          "year": {"tasks": 0, "completed": 0, "failed": 0, "models": []}
        }
      },
      "opencode": {
        "ranges": {
          "today": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}
        },
        "quota": {
          "available": true,
          "plan": "Go",
          "windows": [
            {"id": "opencode-go-5h", "title": "Go 5h", "used_pct": 15, "usage_known": true},
            {"id": "opencode-go-weekly", "title": "Go 周", "used_pct": 28, "usage_known": true},
            {"id": "opencode-go-monthly", "title": "Go 月", "used_pct": 12, "usage_known": true}
          ]
        }
      },
      "kimicode": {
        "ranges": {
          "today": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}
        },
        "p5": 15,
        "pw": 55,
        "plan": "LEVEL_INTERMEDIATE"
      }
    }
    """
}
