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

    static func refresh(_ usage: Usage, claude: String, defaults: UserDefaults) {
        let codex = usage.codex.plan ?? "codex"
        let ag = usage.antigravity.account_key ?? usage.antigravity.account ?? ""
        SubscriptionQuotaPresentation.setScope([claude, codex, ag].joined(separator: "|"))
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
                    let reading = source.reading(in: usage)
                    let account: String
                    let updated: Int?
                    switch source {
                    case .claude5h, .claudeWeek, .claudeFable:
                        account = claude
                        updated = usage.claude.q_updated
                    case .codex5h, .codexWeek:
                        account = codex
                        updated = usage.codex.q_updated
                    default:
                        guard !ag.isEmpty else { continue }
                        account = ag
                        updated = usage.antigravity.updated
                    }
                    check(source.id, source.label, account, reading.value, source.reset(in: usage), updated, reading.stale)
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
