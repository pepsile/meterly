import Foundation

enum SubscriptionQuotaState: Equatable {
    case unavailable
    case available
    case partiallyStale
    case expired

    static func resolve(_ windows: [(value: Double?, stale: Bool?)]) -> Self {
        let availableWindows = windows.filter { $0.value != nil }
        guard !availableWindows.isEmpty else { return .unavailable }

        let staleCount = availableWindows.filter { $0.stale == true }.count
        if staleCount == 0 { return .available }
        if staleCount == availableWindows.count { return .expired }
        return .partiallyStale
    }
}

/// 读数过期时照常展示最后一次读到的额度（变暗），不把整张卡换成警告框：
/// 应用退出一晚、工具久没用，读数自然会过期，这不是故障。
enum SubscriptionQuotaPresentation {
    /// 读数过期，而且窗口的重置时刻已经过了：上次的百分比属于上一个窗口，不能再当剩余显示。
    /// 也不能按回满显示——claude.ai 网页、别的设备都在用同一份额度，谎报满额比承认
    /// 不知道危险得多（issue #63）。界面只说「已重置」，等下一次读数。
    static func hasResetSinceReading(stale: Bool, reset: Int?, now: Date = Date()) -> Bool {
        guard stale, let reset else { return false }
        return TimeInterval(reset) <= now.timeIntervalSince1970
    }

    static func remainingLabel(_ remaining: Double) -> String {
        let clamped = min(100, max(0, remaining))
        return clamped < 0.5 ? L("已用尽") : String(format: "%.0f%%", clamped)
    }
}

/// Keep the last rounded digit until the reading clears the rounding boundary.
struct QuotaDigits {
    private var previous: [String: (reset: Int, decimal: Bool, value: Double)] = [:]

    mutating func number(_ remaining: Double, key: String, reset: Int?, decimal: Bool) -> String {
        guard remaining.isFinite else { return "—" }
        let scale = decimal ? 10.0 : 1.0
        let raw = min(100, max(0, remaining)) * scale
        var value = raw.rounded()
        if let reset {
            if let last = previous[key], last.reset == reset, last.decimal == decimal,
               raw > 0, raw < 100 * scale, abs(raw - last.value) < 0.7 {
                value = last.value
            }
            previous[key] = (reset, decimal, value)
        }
        if raw > 0 && value == 0 { return decimal ? "<0.1" : "<1" }
        return String(format: decimal ? "%.1f" : "%.0f", value / scale)
    }
}

extension SubscriptionQuotaPresentation {
    static let decimalKey = "quotaDecimal"
    private static var digits = QuotaDigits()
    private static var scope = ""
    private static var geminiWeek: (reset: Int, sampled: Int, raw: Double, shown: Double)?

    static func setScope(_ newScope: String) {
        if scope != newScope {
            digits = QuotaDigits()
            geminiWeek = nil
            scope = newScope
        }
    }

    // 同一周内，Gemini 可能交替返回两份略有差异的余额。小幅回升只显示
    // 连续两次独立采样都支持的部分。重绘和重复读取同一份缓存不算新采样。
    static func observeGeminiWeek(remaining: Double, reset: Int, sampled: Int) {
        var shown = remaining
        if let last = geminiWeek, last.reset == reset {
            guard sampled > last.sampled else { return }
            if last.shown > 0, remaining < 100, remaining > last.shown, remaining - last.shown < 1 {
                shown = min(last.raw, remaining)
            }
        }
        geminiWeek = (reset, sampled, remaining, shown)
    }

    static func number(_ remaining: Double, key: String, reset: Int?, decimal: Bool = UserDefaults.standard.bool(forKey: decimalKey)) -> String {
        if key == "antigravity-gemini-weekly", let week = geminiWeek,
           week.reset == reset, week.raw == remaining {
            return digits.number(week.shown, key: key, reset: reset, decimal: decimal)
        }
        return digits.number(remaining, key: key, reset: reset, decimal: decimal)
    }
}
