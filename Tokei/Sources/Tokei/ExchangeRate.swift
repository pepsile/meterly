import Foundation

/// ECB reference rates share a EUR base. Both legs must come from the same daily observation.
struct ExchangeRate: Codable, Equatable {
    static let key = "ecbDailyRate"
    static let url = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!
    let value: Double
    let date: String
    let fetched: Date

    private var valid: Bool {
        guard value.isFinite, value > 0, date.count == 10 else { return false }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        guard let day = formatter.date(from: date) else { return false }
        return formatter.string(from: day) == date && day <= fetched.addingTimeInterval(86400)
    }

    static func parse(_ data: Data, now: Date = Date()) -> Self? {
        guard data.count <= 65536, let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE"),
              let doc = try? XMLDocument(xmlString: xml, options: .nodeLoadExternalEntitiesNever),
              let days = try? doc.nodes(forXPath: "//*[@time]"), days.count == 1,
              let day = days.first as? XMLElement,
              let date = day.attribute(forName: "time")?.stringValue else { return nil }
        func leg(_ name: String) -> Double? {
            let nodes = day.children?.compactMap { $0 as? XMLElement }
                .filter { $0.attribute(forName: "currency")?.stringValue == name } ?? []
            guard nodes.count == 1, let raw = nodes[0].attribute(forName: "rate")?.stringValue,
                  let n = Double(raw), n.isFinite, n > 0 else { return nil }
            return n
        }
        guard let usd = leg("USD"), let cny = leg("CNY") else { return nil }
        let quote = Self(value: cny / usd, date: date, fetched: now)
        return quote.valid ? quote : nil
    }

    func needsRefresh(at now: Date) -> Bool {
        !Calendar.current.isDate(fetched, inSameDayAs: now) || fetched > now
    }

    func accepts(_ replacement: Self) -> Bool { replacement.date >= date }

    func save(_ defaults: UserDefaults) {
        if valid, let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    static func load(_ defaults: UserDefaults) -> Self? {
        guard let data = defaults.data(forKey: key),
              let quote = try? JSONDecoder().decode(Self.self, from: data), quote.valid else { return nil }
        return quote
    }

    static func fetch() async -> Self? {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return parse(data)
        } catch { return nil }
    }
}
