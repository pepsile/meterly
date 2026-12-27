import Foundation

enum DisplayCurrency: String {
    case usd = "USD", cny = "CNY"

    static let key = "displayCurrency"
    static func load(_ defaults: UserDefaults) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .usd
    }

    var symbol: String { self == .usd ? "$" : "¥" }
}

/// A single snapshot for labels, ordering and charts. Source amounts are never modified.
struct DisplayMoney: Equatable {
    var currency: DisplayCurrency = .usd
    var rate: Double? = nil  // CNY per USD

    func amount(_ usd: Double?, _ cny: Double? = nil) -> Double? {
        guard usd != nil || cny != nil else { return nil }
        let dollars = usd ?? 0, yuan = cny ?? 0
        guard dollars.isFinite, yuan.isFinite else { return nil }
        if currency == .usd && yuan == 0 { return dollars }
        if currency == .cny && dollars == 0 { return yuan }
        guard let rate, rate.isFinite, rate > 0 else { return nil }
        let result = currency == .usd ? dollars + yuan / rate : dollars * rate + yuan
        return result.isFinite ? result : nil
    }

    func text(_ usd: Double?, _ cny: Double? = nil) -> String {
        format(amount(usd, cny))
    }

    /// Use only for values already in the display currency.
    func format(_ value: Double?, digits: Int = 2) -> String {
        guard let value, value.isFinite else { return "—" }
        if value > 0 && value < 0.005 { return "<" + currency.symbol + "0.01" }
        return currency.symbol + value.formatted(.number.locale(Locale(identifier: "en_US"))
            .precision(.fractionLength(value > 0 && value < 1 ? 2 : digits)))
    }
}
