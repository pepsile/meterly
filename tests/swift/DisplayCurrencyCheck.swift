import Foundation

@main
struct DisplayCurrencyCheck {
    static func main() throws {
        if let input = CommandLine.arguments.dropFirst().first {
            let data = try Data(contentsOf: URL(fileURLWithPath: input))
            let rate = ExchangeRate.parse(data)!
            print(rate.date, rate.value, DisplayMoney(currency: .usd, rate: rate.value).text(100, rate.value))
            return
        }
        let key = "currency-check-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: key)!
        defer { prefs.removePersistentDomain(forName: key) }
        precondition(DisplayCurrency.load(prefs) == .usd)
        prefs.set("bad", forKey: DisplayCurrency.key)
        precondition(DisplayCurrency.load(prefs) == .usd)
        prefs.set("CNY", forKey: DisplayCurrency.key)
        precondition(DisplayCurrency.load(prefs) == .cny)
        let usd = DisplayMoney(currency: .usd, rate: 7.2)
        let cny = DisplayMoney(currency: .cny, rate: 7.2)
        precondition(usd.text(101698.01, 5.02) == "$101,698.71")
        precondition(cny.text(101698.01, 5.02) == "¥732,230.69")
        precondition(usd.text(0, 0.01) == "<$0.01" && cny.text(0, 0) == "¥0.00")
        precondition(cny.text(0, 5.02) == "¥5.02" && usd.text(5.02) == "$5.02")
        precondition(usd.amount(nil, nil) == nil && usd.amount(0, nil) == 0)
        precondition(usd.amount(.infinity, nil) == nil && usd.amount(.nan, 0) == nil)
        for rate in [nil, 0, -1, .infinity, Double.nan] {
            let cold = DisplayMoney(currency: .usd, rate: rate)
            precondition(cold.text(8, 4) == "—" && cold.text(8) == "$8.00")
            let coldCNY = DisplayMoney(currency: .cny, rate: rate)
            precondition(coldCNY.text(8, 4) == "—" && coldCNY.text(0, 4) == "¥4.00")
        }
        let xml = """
        <Envelope xmlns="urn:ecb"><Cube><Cube time="2026-01-02">
        <Cube currency="CNY" rate="7.92"/><Cube currency="USD" rate="1.1"/>
        </Cube></Cube></Envelope>
        """
        for broken in ["", "<html/>", xml.replacingOccurrences(of: "USD", with: "EUR"),
                       xml.replacingOccurrences(of: "1.1", with: "0"),
                       xml.replacingOccurrences(of: "7.92", with: "NaN"),
                       xml.replacingOccurrences(of: "2026-01-02", with: "2026-02-31")] {
            precondition(ExchangeRate.parse(Data(broken.utf8)) == nil)
        }
        let rate = ExchangeRate.parse(Data(xml.utf8))!
        precondition(abs(rate.value - 7.2) < 0.000001)
        rate.save(prefs)
        let saved = ExchangeRate.load(prefs)!
        precondition(saved == rate && !saved.needsRefresh(at: rate.fetched))
        precondition(saved.needsRefresh(at: rate.fetched.addingTimeInterval(86401)))
        precondition(!saved.accepts(ExchangeRate(value: 7, date: "2025-12-31", fetched: Date())))
        prefs.set(Data("invalid".utf8), forKey: ExchangeRate.key)
        precondition(ExchangeRate.load(prefs) == nil)
    }
}
