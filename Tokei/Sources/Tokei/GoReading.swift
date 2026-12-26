import Foundation

enum GoWindow: String, CaseIterable, Identifiable {
    case rolling = "opencode-go-5h"
    case week = "opencode-go-weekly"
    case month = "opencode-go-monthly"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .rolling: return "5 小时" // l10n-ignore
        case .week: return "周额度" // l10n-ignore
        case .month: return "月额度" // l10n-ignore
        }
    }
}

struct GoReading: Codable, Equatable {
    var account: String
    var updated: Int
    var remaining: [String: Double]

    static func isCurrent(_ updated: Int, at now: Int) -> Bool {
        (now - 1200 ... now + 300).contains(updated)
    }
}

extension ProviderQuotaStat {
    func goHistoryReading(at now: Date = Date()) -> GoReading? {
        guard let account_key, !account_key.isEmpty, let updated,
              GoReading.isCurrent(updated, at: Int(now.timeIntervalSince1970)) else { return nil }
        let readings = remainingByWindow(at: now).filter { GoWindow(rawValue: $0.key) != nil }
        guard !readings.isEmpty else { return nil }
        return GoReading(account: account_key, updated: updated, remaining: readings)
    }
}
