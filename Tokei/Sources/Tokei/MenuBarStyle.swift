import AppKit
import SwiftUI

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case system
    case color

    static let defaultsKey = "menuBarStyle"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return L("白色")
        case .color: return L("彩色")
        }
    }

    static var current: MenuBarStyle {
        guard let raw = UserDefaults.standard.string(forKey: defaultsKey) else { return .system }
        return MenuBarStyle(rawValue: raw) ?? .system
    }
}

enum MenuBarDensity: String, CaseIterable, Identifiable {
    case full
    case lowest
    case icon

    static let defaultsKey = "menuBarDensity"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .full: return L("多额度")
        case .lowest: return L("单额度")
        case .icon: return L("仅图标")
        }
    }

    func label(for content: MenuBarContent) -> String {
        if content == .combined {
            switch self {
            case .full: return L("全部")
            case .lowest: return L("单项")
            case .icon: return label
            }
        }
        guard content == .tokens else { return label }
        switch self {
        case .full: return L("多用量")
        case .lowest: return L("单用量")
        case .icon: return label
        }
    }

    static var current: MenuBarDensity {
        guard let raw = UserDefaults.standard.string(forKey: defaultsKey) else { return .full }
        return MenuBarDensity(rawValue: raw) ?? .full
    }
}

/// 额度窗口类型，决定菜单栏上画哪个符号。
/// 菜单栏额度来源（与面板「显示卡片」独立；只控制状态栏显示哪些剩余额度）。
/// 每一项都是一个具体窗口，`allCases` 的顺序即状态栏的显示优先级。
enum MenuBarQuotaSource: String, CaseIterable, Identifiable {
    case claude5h
    case claudeWeek
    case claudeFable
    case codex5h
    case codexWeek
    case antigravityGeminiWeek
    case antigravityGemini5h
    case antigravityClaudeGPTWeek
    case antigravityClaudeGPT5h
    case antigravityArgonWeek
    case opencodeGo5h
    case opencodeGoWeek
    case opencodeGoMonth

    var id: String { rawValue }

    var label: String {
        switch self {
        case .claude5h: return "Claude 5h"
        case .claudeWeek: return L("Claude 周")
        case .claudeFable: return "Claude Fable"
        case .codex5h: return "Codex 5h"
        case .codexWeek: return L("Codex 周")
        case .antigravityGeminiWeek: return "Antigravity \(L("Gemini 周"))"
        case .antigravityGemini5h: return "Antigravity Gemini 5h"
        case .antigravityClaudeGPTWeek: return "Antigravity \(L("Claude/GPT 周"))"
        case .antigravityClaudeGPT5h: return "Antigravity Claude/GPT 5h"
        case .antigravityArgonWeek: return "Antigravity \(L("Gemini 4 Argon 周"))"
        case .opencodeGo5h: return "OpenCode Go 5h"
        case .opencodeGoWeek: return "OpenCode Go \(L("周"))"
        case .opencodeGoMonth: return "OpenCode Go \(L("月"))"
        }
    }

    /// `claude5h` 与 `codexWeek` 复用已发布的 key：它们存的本来就是这两个窗口，改名会丢掉老用户的开关。
    var defaultsKey: String {
        switch self {
        case .claude5h: return "menuBarQuotaClaude"
        case .claudeWeek: return "menuBarQuotaClaudeWeek"
        case .claudeFable: return "menuBarQuotaClaudeFable"
        case .codex5h: return "menuBarQuotaCodex5h"
        case .codexWeek: return "menuBarQuotaCodex"
        case .antigravityGeminiWeek: return "menuBarQuotaAntigravityGeminiWeek"
        case .antigravityGemini5h: return "menuBarQuotaAntigravityGemini5h"
        case .antigravityClaudeGPTWeek: return "menuBarQuotaAntigravityClaudeGPTWeek"
        case .antigravityClaudeGPT5h: return "menuBarQuotaAntigravityClaudeGPT5h"
        case .antigravityArgonWeek: return "menuBarQuotaAntigravityArgonWeek"
        case .opencodeGo5h: return "menuBarQuotaOpenCodeGo5h"
        case .opencodeGoWeek: return "menuBarQuotaOpenCodeGoWeek"
        case .opencodeGoMonth: return "menuBarQuotaOpenCodeGoMonth"
        }
    }

    /// 只有历史上就默认开的两项保持默认开，其余新增窗口默认关，避免抢占状态栏。
    var defaultEnabled: Bool {
        self == .claude5h || self == .codexWeek
    }

    var isEnabled: Bool {
        let ud = UserDefaults.standard
        if ud.object(forKey: defaultsKey) == nil { return defaultEnabled }
        return ud.bool(forKey: defaultsKey)
    }

    var antigravityWindowID: String? {
        switch self {
        case .antigravityGeminiWeek: return "antigravity-gemini-weekly"
        case .antigravityGemini5h: return "antigravity-gemini-5h"
        case .antigravityClaudeGPTWeek: return "antigravity-3p-weekly"
        case .antigravityClaudeGPT5h: return "antigravity-3p-5h"
        case .antigravityArgonWeek: return "antigravity-gemini-argon-weekly"
        default: return nil
        }
    }

    var opencodeWindowID: String? {
        switch self {
        case .opencodeGo5h: return "opencode-go-5h"
        case .opencodeGoWeek: return "opencode-go-weekly"
        case .opencodeGoMonth: return "opencode-go-monthly"
        default: return nil
        }
    }

    private func antigravityWindow(in usage: Usage) -> ProviderQuotaWindow? {
        guard let id = antigravityWindowID, usage.antigravity.available else { return nil }
        return usage.antigravity.windows.first { $0.id == id && $0.usage_known }
    }

    private func opencodeWindow(in usage: Usage) -> ProviderQuotaWindow? {
        guard let id = opencodeWindowID, let quota = usage.opencode.quota, quota.available else { return nil }
        return quota.windows.first { $0.id == id && $0.usage_known }
    }

    var logo: MenuBarProviderLogo {
        switch self {
        case .claude5h, .claudeWeek, .claudeFable: return .claude
        case .codex5h, .codexWeek: return .openAI
        case .antigravityGeminiWeek, .antigravityGemini5h, .antigravityClaudeGPTWeek,
             .antigravityClaudeGPT5h, .antigravityArgonWeek:
            return .gemini
        case .opencodeGo5h, .opencodeGoWeek, .opencodeGoMonth:
            return .opencode
        }
    }

    var themeColor: Color {
        switch self {
        case .claude5h, .claudeWeek: return Theme.claude
        case .claudeFable: return .orange
        case .codex5h, .codexWeek: return Theme.codex
        case .antigravityGeminiWeek, .antigravityGemini5h, .antigravityClaudeGPTWeek, .antigravityClaudeGPT5h, .antigravityArgonWeek:
            return Theme.gemini
        case .opencodeGo5h, .opencodeGoWeek, .opencodeGoMonth:
            return Theme.opencode
        }
    }

    /// 该窗口在 usage.json 里的已用百分比与过期标记；value 为 nil 表示这个账号没有这个窗口。
    func reading(in usage: Usage) -> (value: Double?, stale: Bool?) {
        switch self {
        case .claude5h: return (usage.claude.q5, usage.claude.q5_stale)
        case .claudeWeek: return (usage.claude.q7, usage.claude.q7_stale)
        case .claudeFable: return (usage.claude.qf, usage.claude.qf_stale)
        case .codex5h: return (usage.codex.p5, usage.codex.p5_stale)
        case .codexWeek: return (usage.codex.pw, usage.codex.pw_stale)
        case .antigravityGeminiWeek, .antigravityGemini5h, .antigravityClaudeGPTWeek, .antigravityClaudeGPT5h, .antigravityArgonWeek:
            guard let window = antigravityWindow(in: usage), let used = window.used_pct,
                  (0...100).contains(used) else { return (nil, nil) }
            let expired = window.reset.map { $0 <= Int(Date().timeIntervalSince1970) } ?? false
            return (used, usage.antigravity.stale || expired)
        case .opencodeGo5h, .opencodeGoWeek, .opencodeGoMonth:
            guard let quota = usage.opencode.quota,
                  let window = opencodeWindow(in: usage), let used = window.used_pct,
                  (0...100).contains(used) else { return (nil, nil) }
            let expired = window.reset.map { $0 <= Int(Date().timeIntervalSince1970) } ?? false
            return (used, quota.stale || expired)
        }
    }

    /// 该窗口的重置时刻（unix 秒）。
    func reset(in usage: Usage) -> Int? {
        switch self {
        case .claude5h: return usage.claude.q5_reset
        case .claudeWeek: return usage.claude.q7_reset
        case .claudeFable: return usage.claude.qf_reset
        case .codex5h: return usage.codex.r5
        case .codexWeek: return usage.codex.rw
        case .antigravityGeminiWeek, .antigravityGemini5h, .antigravityClaudeGPTWeek, .antigravityClaudeGPT5h, .antigravityArgonWeek:
            return antigravityWindow(in: usage)?.reset
        case .opencodeGo5h, .opencodeGoWeek, .opencodeGoMonth:
            return opencodeWindow(in: usage)?.reset
        }
    }

    /// 状态栏上有没有这一项：账号有这个窗口就有。读数过期也照常占位（和卡片一样保留
    /// 最后一次读数），不再整项消失——应用退出一晚、工具久没用，读数自然会过期。
    /// 设置页的提示语和预览必须用同一个判断，否则会描述一个状态栏没画的组合。
    func isRenderable(in usage: Usage) -> Bool {
        reading(in: usage).value != nil
    }

    /// 选中的窗口，按槽位顺序（未配槽位时沿用旧开关的 `allCases` 顺序）排好。
    /// 模型里存的是已用百分比，这里换成剩余；过期读数照常显示（变淡），已重置的写「—」。
    static func metrics(in usage: Usage, waitingForT3Claude: Bool = false) -> [MenuBarMetric] {
        MenuBarQuotaSlots.selectedSources().compactMap { source in
            let reading = source.reading(in: usage)
            guard let used = reading.value else {
                if waitingForT3Claude && (source == .claude5h || source == .claudeWeek) {
                    return MenuBarMetric(kind: .quota(source), value: "—")
                }
                return nil
            }
            let stale = reading.stale == true
            if SubscriptionQuotaPresentation.hasResetSinceReading(
                stale: stale, reset: source.reset(in: usage)) {
                return MenuBarMetric(kind: .quota(source), value: "—", remaining: nil, stale: true)
            }
            let remaining = 100 - used
            return MenuBarMetric(kind: .quota(source),
                                 value: SubscriptionQuotaPresentation.number(remaining, key: source.antigravityWindowID ?? source.id, reset: source.reset(in: usage)),
                                 remaining: remaining, stale: stale)
        }
    }
}

extension SubscriptionQuotaPresentation {
    static func prepare(for usage: Usage, claude: String) {
        let ag = usage.antigravity.account_key ?? usage.antigravity.account ?? ""
        setScope([claude, usage.codex.plan ?? "codex", ag].joined(separator: "|"))
        let week = MenuBarQuotaSource.antigravityGeminiWeek
        let reading = week.reading(in: usage)
        guard !ag.isEmpty, reading.stale == false, let used = reading.value,
              let reset = week.reset(in: usage), let sampled = usage.antigravity.updated else { return }
        observeGeminiWeek(remaining: 100 - used, reset: reset, sampled: sampled)
    }
}

enum MenuBarCombination: Int, CaseIterable {
    case quota = 1, tokens = 2, cost = 4, speed = 8
    static let defaultsKey = "menuBarCombination"
    static let initial = quota.rawValue | tokens.rawValue

    var label: String {
        switch self {
        case .quota: return L("额度百分比")
        case .tokens: return L("今日 Token")
        case .cost: return L("今日费用")
        case .speed: return L("输出速度")
        }
    }

    static func metrics(quotas: [MenuBarMetric], today: TodayUsage, selection: Int, money: DisplayMoney = .init()) -> [MenuBarMetric] {
        allCases.compactMap { item in
            guard selection & item.rawValue != 0 else { return nil }
            if item == .quota {
                return MenuBarTitleRenderer.metricsForDisplay(quotas, density: .lowest).first
            }
            let kind = MenuBarMetricKind.combined(item)
            guard !today.invalid else { return MenuBarMetric(kind: kind, value: "—") }
            switch item {
            case .tokens: return MenuBarMetric(kind: kind, value: Fmt.human(today.tokens), tokens: today.tokens)
            case .cost: return MenuBarMetric(kind: kind, value: money.text(today.usd, today.cny))
            case .speed: return MenuBarMetric(kind: kind, value: today.speed.map(Fmt.tps) ?? "—")
            case .quota: return nil
            }
        }
    }
}

/// 菜单栏最多展示 3 个额度槽位。用户未触碰槽位设置时，按原有布尔开关迁移出初始顺序；
/// 保存槽位时同步回写布尔开关，保持旧逻辑与测试一致。
enum MenuBarQuotaSlots {
    static let count = 3
    static let keys = ["menuBarQuotaSlot1", "menuBarQuotaSlot2", "menuBarQuotaSlot3"]

    static func isConfigured(defaults: UserDefaults = .standard) -> Bool {
        keys.contains { defaults.object(forKey: $0) != nil }
    }

    static func resolved(defaults: UserDefaults = .standard) -> [MenuBarQuotaSource?] {
        if isConfigured(defaults: defaults) {
            return keys.map { key in
                guard let raw = defaults.string(forKey: key), !raw.isEmpty else { return nil }
                return MenuBarQuotaSource(rawValue: raw)
            }
        }
        let legacy = MenuBarQuotaSource.allCases.filter { source in
            if defaults.object(forKey: source.defaultsKey) == nil { return source.defaultEnabled }
            return defaults.bool(forKey: source.defaultsKey)
        }
        return (0..<count).map { $0 < legacy.count ? legacy[$0] : nil }
    }

    static func selectedSources(defaults: UserDefaults = .standard) -> [MenuBarQuotaSource] {
        guard isConfigured(defaults: defaults) else {
            return MenuBarQuotaSource.allCases.filter { source in
                if defaults.object(forKey: source.defaultsKey) == nil { return source.defaultEnabled }
                return defaults.bool(forKey: source.defaultsKey)
            }
        }
        var seen = Set<MenuBarQuotaSource>()
        return resolved(defaults: defaults).compactMap { source in
            guard let source, seen.insert(source).inserted else { return nil }
            return source
        }
    }

    static func setSlot(_ index: Int, to value: MenuBarQuotaSource?,
                        defaults: UserDefaults = .standard) {
        guard (0..<count).contains(index) else { return }
        var slots = resolved(defaults: defaults)
        if let value {
            // 避免同一个额度同时占两个槽位：选中已存在项时清掉原槽位。
            for i in slots.indices where i != index && slots[i] == value {
                slots[i] = nil
            }
        }
        slots[index] = value
        save(slots, defaults: defaults)
    }

    static func save(_ slots: [MenuBarQuotaSource?], defaults: UserDefaults = .standard) {
        var seen = Set<MenuBarQuotaSource>()
        let normalized: [MenuBarQuotaSource?] = (0..<count).map { index in
            guard index < slots.count, let source = slots[index],
                  seen.insert(source).inserted else { return nil }
            return source
        }
        for (key, source) in zip(keys, normalized) {
            defaults.set(source?.rawValue ?? "", forKey: key)
        }
        let active = Set(normalized.compactMap { $0 })
        for source in MenuBarQuotaSource.allCases {
            defaults.set(active.contains(source), forKey: source.defaultsKey)
        }
    }
}

enum MenuBarMetricKind: Equatable {
    case combined(MenuBarCombination)
    case quota(MenuBarQuotaSource)
    case total
    case tokens(MenuBarTokenSource, MenuBarTokenPeriod)

    var displayName: String {
        switch self {
        case .quota(let source): return source.label
        case .combined(let item): return item.label
        case .total: return L("今日")
        case .tokens(let source, let period): return "\(source.label) \(period.label)"
        }
    }
    var nsColor: NSColor {
        switch self {
        case .quota, .total, .combined: return .labelColor
        case .tokens(let source, _): return source.nsColor
        }
    }
}

struct MenuBarMetric {
    var kind: MenuBarMetricKind
    var value: String
    var remaining: Double? = nil
    /// 过期读数：数字照常写，颜色变淡。窗口已重置时 value 为「—」、remaining 为 nil。
    var stale = false
    var tokens: Int? = nil
    var approximate = false

    var isTokenUsage: Bool {
        if case .tokens = kind { return true }
        return false
    }

    var accessibilitySummary: String {
        let name = kind.displayName
        if case .combined(.tokens) = kind, let tokens { return "\(name) \(Fmt.grouped(tokens))" }
        if isTokenUsage {
            guard let tokens else { return L("%@ 暂无用量统计", name) }
            return approximate ? L("%@ 约 %@ Token", name, Fmt.grouped(tokens))
                               : L("%@ %@ Token", name, Fmt.grouped(tokens))
        }
        if stale && remaining == nil { return L("%@ 已重置，等下一次读数", name) }
        if remaining != nil {
            return stale ? L("%@ 上次读到剩余 %@%%", name, value) : L("%@ 剩余 %@%%", name, value)
        }
        return "\(name) \(value)"
    }
}

enum MenuBarArtwork {
    /// Monochrome template mark; AppKit tints it to match the menu bar.
    static func brand(color: NSColor? = nil, active: Bool = false) -> NSImage {
        mark(ink: color ?? .black, accent: color ?? .black, active: active, template: color == nil)
    }

    /// Coloured mark for the colourful menu bar style. Needles share the ink colour because
    /// at 18 pt they are only a few pixels and a second colour turns into noise.
    static func signature(active: Bool = false) -> NSImage {
        mark(ink: BrandMarkGeometry.accent, accent: BrandMarkGeometry.accent, active: active, template: false)
    }

    private static func mark(ink: NSColor, accent: NSColor, active: Bool, template: Bool) -> NSImage {
        let size: CGFloat = 18
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setAllowsAntialiasing(true)
            context.setShouldAntialias(true)
            BrandMarkGeometry.draw(in: CGRect(x: 1.5, y: 1.5, width: 15, height: 15),
                                   context: context, ink: ink.cgColor, accent: accent.cgColor)
            if active {
                // Keep-awake indicator in the top-right corner, the only spot the m leaves free.
                context.setFillColor(ink.cgColor)
                context.fillEllipse(in: CGRect(x: 15.2, y: 0.6, width: 2.4, height: 2.4))
            }
            return true
        }
        image.isTemplate = template
        return image
    }
}

enum MenuBarTitleRenderer {
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    private static let staleAlpha: CGFloat = 0.62

    static func render(style: MenuBarStyle, density: MenuBarDensity, keepAwake: Bool,
                       metrics: [MenuBarMetric]) -> NSImage {
        let visible = metricsForDisplay(metrics, density: density)
        let monochrome = style == .system
        let appIcon = monochrome ? MenuBarArtwork.brand(active: keepAwake)
                                 : MenuBarArtwork.signature(active: keepAwake)
        guard density != .icon, !visible.isEmpty else { return appIcon }

        let hasQuota = visible.contains {
            if case .quota = $0.kind { return true }
            return false
        }
        let separator = text(" · ", color: monochrome ? .black : .secondaryLabelColor, opacity: 0.75)
        let gap: CGFloat = 3
        let logoSize: CGFloat = 12
        let values = visible.map {
            text($0.value, color: monochrome ? .black : $0.kind.nsColor, opacity: $0.stale ? staleAlpha : 1)
        }
        let metricsWidth = zip(visible, values).reduce(CGFloat.zero) { width, item in
            let logoWidth: CGFloat
            if case .quota = item.0.kind { logoWidth = logoSize + gap } else { logoWidth = 0 }
            return width + logoWidth + ceil(item.1.size().width)
        }
        let width = metricsWidth + CGFloat(visible.count - 1) * ceil(separator.size().width)
            + (hasQuota ? (keepAwake ? 6 : 0) : appIcon.size.width + gap)
        let size = NSSize(width: width, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            var x = rect.minX

            if !hasQuota {
                appIcon.draw(in: NSRect(x: x, y: rect.minY, width: appIcon.size.width, height: appIcon.size.height))
                x += appIcon.size.width + gap
            }

            func drawText(_ content: NSAttributedString) {
                content.draw(at: NSPoint(x: x, y: rect.midY - content.size().height / 2))
                x += ceil(content.size().width)
            }

            for (index, metric) in visible.enumerated() {
                if index > 0 { drawText(separator) }
                if case .quota(let source) = metric.kind {
                    let logo = CGRect(x: x, y: rect.midY - logoSize / 2, width: logoSize, height: logoSize)
                    source.logo.draw(in: logo, context: context, monochrome: monochrome,
                                     opacity: metric.stale ? staleAlpha : 1)
                    x += logoSize + gap
                }
                drawText(values[index])
            }
            if hasQuota && keepAwake {
                context.setFillColor((monochrome ? NSColor.black : .systemGreen).cgColor)
                context.fillEllipse(in: CGRect(x: x + 3, y: rect.midY - 1, width: 2, height: 2))
            }
            return true
        }
        // A single template lets the system tint the whole strip against the menu bar wallpaper.
        image.isTemplate = monochrome
        image.cacheMode = .never
        return image
    }

    private static func text(_ value: String, color: NSColor, opacity: CGFloat) -> NSAttributedString {
        let ink = NSColor(name: nil) { appearance in
            var resolved = color
            appearance.performAsCurrentDrawingAppearance {
                resolved = color.withAlphaComponent(opacity)
            }
            return resolved
        }
        return NSAttributedString(string: value, attributes: [.font: valueFont, .foregroundColor: ink])
    }

    static func metricsForDisplay(
        _ metrics: [MenuBarMetric],
        density: MenuBarDensity
    ) -> [MenuBarMetric] {
        switch density {
        case .full:
            if metrics.contains(where: { if case .combined = $0.kind { return true }; return false }) {
                return metrics
            }
            return Array(metrics.prefix(MenuBarQuotaSlots.count))
        case .lowest, .icon:
            return focusedMetric(in: metrics).map { [$0] } ?? Array(metrics.prefix(1))
        }
    }

    private static func focusedMetric(in metrics: [MenuBarMetric]) -> MenuBarMetric? {
        if let highest = metrics.filter({ $0.isTokenUsage && $0.tokens != nil })
            .max(by: { ($0.tokens ?? 0) < ($1.tokens ?? 0) }) { return highest }
        let quotas = metrics.filter { $0.remaining != nil }
        // 单额度挑剩得最少的：先在新鲜读数里挑，别让一个过期的旧数字把它挤掉
        let fresh = quotas.filter { !$0.stale }
        if let lowest = (fresh.isEmpty ? quotas : fresh).min(by: {
            ($0.remaining ?? 0) < ($1.remaining ?? 0)
        }) {
            return lowest
        }
        return metrics.first
    }

}
