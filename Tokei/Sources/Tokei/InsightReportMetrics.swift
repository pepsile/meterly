import Foundation

struct ReportDates {
    struct Period {
        let current, previous: ClosedRange<String>
        let yearAgo: ClosedRange<String>?
    }

    let today, week, lastWeek, month: Period

    init(_ now: Date) {
        var cal = InsightDates.calendar
        cal.firstWeekday = 2
        cal.minimumDaysInFirstWeek = 4
        let day = cal.startOfDay(for: now)
        func shift(_ date: Date, _ unit: Calendar.Component, _ count: Int) -> Date {
            cal.date(byAdding: unit, value: count, to: date)!
        }
        func span(_ a: Date, _ b: Date) -> ClosedRange<String> { InsightDates.key(a)...InsightDates.key(b) }
        let yesterday = shift(day, .day, -1)
        let priorYear = shift(day, .year, -1)
        today = Period(current: span(day, day), previous: span(yesterday, yesterday),
                       yearAgo: cal.component(.day, from: day) == cal.component(.day, from: priorYear)
                            ? span(priorYear, priorYear) : nil)
        let first = cal.dateInterval(of: .month, for: day)!.start
        month = Period(current: span(first, day),
                       previous: span(shift(first, .month, -1), shift(day, .month, -1)),
                       yearAgo: span(shift(first, .year, -1), priorYear))
        // Match elapsed weekdays in the same ISO week. Week 53 may have no counterpart.
        func weekly(_ end: Date) -> Period {
            let start = cal.dateInterval(of: .weekOfYear, for: end)!.start
            var parts = cal.dateComponents([.yearForWeekOfYear, .weekOfYear, .weekday], from: start)
            parts.yearForWeekOfYear = parts.yearForWeekOfYear! - 1
            var baseline: ClosedRange<String>?
            if let past = cal.date(from: parts), cal.component(.weekOfYear, from: past) == parts.weekOfYear {
                baseline = span(past, shift(past, .day, cal.dateComponents([.day], from: start, to: end).day!))
            }
            return Period(current: span(start, end), previous: span(shift(start, .day, -7), shift(end, .day, -7)),
                          yearAgo: baseline)
        }
        week = weekly(day)
        lastWeek = weekly(shift(cal.dateInterval(of: .weekOfYear, for: day)!.start, .day, -1))
    }
}

struct ReportSummary {
    let tokens: Int?
    let favorite: String?
    let speed, previousChange, yearChange: Double?
    let usd, cny: Double?

    init(_ rows: [InsightData.Row], _ period: ReportDates.Period) {
        let current = rows.filter { period.current.contains($0.date) }
        let summary = InsightSummary(current)
        let total = current.isEmpty ? nil : summary.tokens
        tokens = total
        func change(_ range: ClosedRange<String>?) -> Double? {
            guard let range, let total else { return nil }
            let base = rows.lazy.filter { range.contains($0.date) }.reduce(0) { $0 + $1.tokens }
            return base > 0 ? Double(total) / Double(base) - 1 : nil
        }
        previousChange = change(period.previous)
        yearChange = change(period.yearAgo)
        var counts: [String: Int] = [:]
        for row in current {
            if row.tokens > 0 && !row.model.isEmpty && row.model.lowercased() != "unknown" {
                counts[row.model, default: 0] += row.tokens
            }
        }
        usd = summary.dollars
        cny = summary.yuan
        speed = summary.perf?.tps
        favorite = counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }

    static func price(_ text: String) -> Double? {
        guard let value = Double(text), value.isFinite, value > 0 else { return nil }
        return value
    }

    func ratio(fee: String, yuan: Bool, rate: Double? = nil) -> Double? {
        let billing = DisplayMoney(currency: yuan ? .cny : .usd, rate: rate)
        guard let price = Self.price(fee), let estimate = billing.amount(usd, cny) else { return nil }
        let result = estimate / price
        return result.isFinite ? result : nil
    }
}

enum SessionOrder: CaseIterable, Identifiable {
    case tokens, cost, duration
    var id: Self { self }

    func rank(_ sessions: [InsightData.Session]) -> [InsightData.Session] {
        let groups = Dictionary(grouping: sessions) { [$0.device, $0.tool, $0.name] }
        let merged = groups.values.compactMap { days -> InsightData.Session? in
            guard var item = days.first else { return nil }
            for other in days.dropFirst() {
                item.tokens += other.tokens
                item.cost += other.cost
                if let a = item.seconds, let b = other.seconds { item.seconds = a + b }
                else { item.seconds = nil }
                if item.model != other.model { item.model = nil }
                item.project = item.project ?? other.project
            }
            return item
        }
        return merged.sorted { a, b in
            switch self {
            case .tokens where a.tokens != b.tokens: return a.tokens > b.tokens
            case .cost where a.cost != b.cost: return a.cost > b.cost
            case .duration where a.seconds != b.seconds: return (a.seconds ?? -1) > (b.seconds ?? -1)
            default: return (a.device, a.tool, a.name) < (b.device, b.tool, b.name)
            }
        }
    }
}
