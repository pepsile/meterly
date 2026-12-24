import Foundation
import UserNotifications
import CryptoKit

enum QuotaNotifications {
    static let lowKey = "quotaLowAlerts"
    static let fullKey = "quotaFullAlerts"
    static let thresholdsKey = "quotaThresholds"
    private static let stateKey = "quotaNotificationState"

    static func request(_ result: @escaping (Bool) -> Void) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { result(false); return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, error in
            DispatchQueue.main.async { result(granted && error == nil) }
        }
    }

    struct Target: Equatable {
        var account: String
        var updated: Int?
    }

    static func alertTarget(for source: MenuBarQuotaSource, in usage: Usage, claude: String) -> Target? {
        switch source {
        case .claude5h, .claudeWeek, .claudeFable:
            return Target(account: claude, updated: usage.claude.q_updated)
        case .codex5h, .codexWeek:
            return Target(account: usage.codex.plan ?? "codex", updated: usage.codex.q_updated)
        case .antigravityGeminiWeek, .antigravityGemini5h, .antigravityClaudeGPTWeek,
             .antigravityClaudeGPT5h, .antigravityArgonWeek:
            let ag = usage.antigravity.account_key ?? usage.antigravity.account ?? ""
            guard !ag.isEmpty else { return nil }
            return Target(account: ag, updated: usage.antigravity.updated)
        case .opencodeGo5h, .opencodeGoWeek, .opencodeGoMonth:
            guard let quota = usage.opencode.quota, quota.available else { return nil }
            let account = quota.account_key ?? quota.account ?? quota.plan ?? "opencode-go"
            return Target(account: account, updated: quota.updated)
        }
    }

    static func refresh(_ usage: Usage, claude: String, defaults: UserDefaults) {
        let codex = usage.codex.plan ?? "codex"
        guard defaults.bool(forKey: lowKey) || defaults.bool(forKey: fullKey),
              Bundle.main.bundleURL.pathExtension == "app" else { return }

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            DispatchQueue.main.async {
                let lowEnabled = defaults.bool(forKey: lowKey)
                let fullEnabled = defaults.bool(forKey: fullKey)
                guard lowEnabled || fullEnabled else { return }
                guard settings.authorizationStatus == .authorized else {
                    defaults.set(false, forKey: lowKey)
                    defaults.set(false, forKey: fullKey)
                    return
                }
                let data = defaults.data(forKey: stateKey)
                var alerts = data.flatMap { try? JSONDecoder().decode(QuotaAlerts.self, from: $0) } ?? QuotaAlerts()
                let now = Int(Date().timeIntervalSince1970)
                let thresholds = QuotaAlerts.parse(defaults.string(forKey: thresholdsKey) ?? QuotaAlerts.initial) ?? []
                func check(_ id: String, _ name: String, _ account: String, _ used: Double?,
                           _ reset: Int?, _ sampled: Int?, _ stale: Bool?) {
                    guard let used, let sampled, let reset else { return }
                    let key = SHA256.hash(data: Data((id + "|" + account).utf8)).map { String(format: "%02x", $0) }.joined()
                    guard let event = alerts.read(key: key, remaining: 100 - used, reset: reset,
                        sampled: sampled, now: now, stale: stale == true, thresholds: thresholds, authorized: true) else { return }
                    let content = UNMutableNotificationContent()
                    content.title = name
                    switch event {
                    case .full:
                        guard fullEnabled else { return }
                        content.body = L("额度已回满")
                    case .low(let percent):
                        guard lowEnabled else { return }
                        content.body = L("剩余额度已降至 %@%% 或以下", percent)
                    }
                    center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
                }
                for source in MenuBarQuotaSource.allCases {
                    guard let target = alertTarget(for: source, in: usage, claude: claude) else { continue }
                    let reading = source.reading(in: usage)
                    check(source.id, source.label, target.account, reading.value, source.reset(in: usage), target.updated, reading.stale)
                }
                if let reserve = usage.codex.reserveQuota {
                    check("reserve", "Codex Reserve", codex, reserve.usedPercent, reserve.resetsAt, reserve.updated, reserve.stale)
                }
                if let encoded = try? JSONEncoder().encode(alerts), encoded != data {
                    defaults.set(encoded, forKey: stateKey)
                }
            }
        }
    }
}
