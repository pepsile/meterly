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
        case .full: return L("双额度")
        case .lowest: return L("单额度")
        case .icon: return L("仅图标")
        }
    }

    func label(for content: MenuBarContent) -> String {
        guard content == .tokens else { return label }
        switch self {
        case .full: return L("双用量")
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

    private func antigravityWindow(in usage: Usage) -> ProviderQuotaWindow? {
        guard let id = antigravityWindowID, usage.antigravity.available else { return nil }
        return usage.antigravity.windows.first { $0.id == id && $0.usage_known }
    }

    var logo: MenuBarProviderLogo {
        switch self {
        case .claude5h, .claudeWeek, .claudeFable: return .claude
        case .codex5h, .codexWeek: return .openAI
        case .antigravityGeminiWeek, .antigravityGemini5h, .antigravityClaudeGPTWeek,
             .antigravityClaudeGPT5h, .antigravityArgonWeek:
            return .gemini
        }
    }

    var themeColor: Color {
        switch self {
        case .claude5h, .claudeWeek: return Theme.claude
        case .claudeFable: return .orange
        case .codex5h, .codexWeek: return Theme.codex
        case .antigravityGeminiWeek, .antigravityGemini5h, .antigravityClaudeGPTWeek, .antigravityClaudeGPT5h, .antigravityArgonWeek:
            return Theme.gemini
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
        }
    }

    /// 状态栏上有没有这一项：账号有这个窗口就有。读数过期也照常占位（和卡片一样保留
    /// 最后一次读数），不再整项消失——应用退出一晚、工具久没用，读数自然会过期。
    /// 设置页的提示语和预览必须用同一个判断，否则会描述一个状态栏没画的组合。
    func isRenderable(in usage: Usage) -> Bool {
        reading(in: usage).value != nil
    }

    /// 勾选中的窗口，按 `allCases` 顺序排好。模型里存的是已用百分比，这里换成剩余。
    /// 过期的读数照常显示（变淡）；窗口已经重置的不拿上一个窗口的数冒充，写「—」。
    static func metrics(in usage: Usage) -> [MenuBarMetric] {
        allCases.compactMap { source in
            let reading = source.reading(in: usage)
            guard source.isEnabled, let used = reading.value else { return nil }
            let stale = reading.stale == true
            if SubscriptionQuotaPresentation.hasResetSinceReading(
                stale: stale, reset: source.reset(in: usage)) {
                return MenuBarMetric(kind: .quota(source), value: "—", remaining: nil, stale: true)
            }
            let remaining = 100 - used
            return MenuBarMetric(kind: .quota(source),
                                 value: String(format: "%.0f", remaining),
                                 remaining: remaining, stale: stale)
        }
    }
}

enum MenuBarMetricKind: Equatable {
    case quota(MenuBarQuotaSource)
    case total
    case tokens(MenuBarTokenSource, MenuBarTokenPeriod)

    var displayName: String {
        switch self {
        case .quota(let source): return source.label
        case .total: return L("今日")
        case .tokens(let source, let period): return "\(source.label) \(period.label)"
        }
    }
    var nsColor: NSColor {
        switch self {
        case .quota, .total: return .labelColor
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
    private static let signatureInk = NSColor(red: 0.15, green: 0.08, blue: 0.18, alpha: 1)
    private static let signatureRose = NSColor(red: 0.91, green: 0.29, blue: 0.43, alpha: 1)
    private static let signatureStem = NSColor(red: 0.96, green: 0.68, blue: 0.22, alpha: 1)
    private static let signatureJade = NSColor(red: 0.16, green: 0.72, blue: 0.58, alpha: 1)
    private static let signatureActive = NSColor(red: 0.98, green: 0.93, blue: 0.82, alpha: 1)
    static func brand(color: NSColor? = nil, active: Bool = false) -> NSImage {
        ribbonT(
            ink: color ?? .black,
            crossbarColors: [color ?? .black],
            stem: color ?? .black,
            activeColor: color ?? .black,
            active: active,
            layered: false,
            template: color == nil
        )
    }

    static func signature(active: Bool = false) -> NSImage {
        ribbonT(
            ink: signatureInk,
            crossbarColors: [signatureRose, signatureStem, signatureJade],
            stem: signatureStem,
            activeColor: signatureActive,
            active: active,
            layered: true,
            template: false
        )
    }

    private static func ribbonT(ink: NSColor, crossbarColors: [NSColor], stem: NSColor,
                                activeColor: NSColor,
                                active: Bool, layered: Bool, template: Bool) -> NSImage {
        let size: CGFloat = 18
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setAllowsAntialiasing(true)
            context.setShouldAntialias(true)
            context.setLineCap(.round)
            context.setLineJoin(.round)

            context.saveGState()
            context.translateBy(x: 9, y: 9)
            context.scaleBy(x: 1.18, y: 1.18)
            context.translateBy(x: -9, y: -9)

            func drawStroke(_ path: CGPath, color: NSColor) {
                if layered {
                    context.setStrokeColor(ink.cgColor)
                    context.setLineWidth(3.55)
                    context.addPath(path)
                    context.strokePath()
                }
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(layered ? 2.0 : 2.2)
                context.addPath(path)
                context.strokePath()
            }

            let crossbarPath = CGMutablePath()
            crossbarPath.move(to: CGPoint(x: 3.85, y: 12.55))
            crossbarPath.addCurve(to: CGPoint(x: 14.15, y: 12.55),
                                  control1: CGPoint(x: 6.0, y: 15.15),
                                  control2: CGPoint(x: 12.0, y: 15.15))
            if layered {
                context.setStrokeColor(ink.cgColor)
                context.setLineWidth(3.55)
                context.addPath(crossbarPath)
                context.strokePath()

                context.saveGState()
                context.setLineWidth(2.0)
                context.addPath(crossbarPath)
                context.replacePathWithStrokedPath()
                context.clip()
                let gradient = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: crossbarColors.map(\.cgColor) as CFArray,
                    locations: [0, 0.5, 1]
                )
                if let gradient {
                    context.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: 3.85, y: 12.55),
                        end: CGPoint(x: 14.15, y: 12.55),
                        options: []
                    )
                }
                context.restoreGState()
            } else if let crossbarColor = crossbarColors.first {
                drawStroke(crossbarPath, color: crossbarColor)
            }

            let stemPath = CGMutablePath()
            stemPath.move(to: CGPoint(x: 9.15, y: 13.65))
            stemPath.addCurve(to: CGPoint(x: 8.65, y: 5.3),
                              control1: CGPoint(x: 8.65, y: 10.8),
                              control2: CGPoint(x: 9.35, y: 7.35))
            drawStroke(stemPath, color: stem)
            context.restoreGState()

            if active {
                context.setFillColor(activeColor.cgColor)
                context.fillEllipse(in: CGRect(x: 14.0, y: 1.8, width: 2.2, height: 2.2))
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
            return Array(metrics.prefix(2))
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
