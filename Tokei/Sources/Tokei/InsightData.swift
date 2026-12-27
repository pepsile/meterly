import Foundation

/// Day keys are local Gregorian dates, matching the collector's ledger.
struct InsightData: Decodable {
    var rows: [Row]
    var sessions: [Session]
    var spikes: [Spike]
    var warnings: [String]

    struct Row: Decodable {
        var date, device, tool, model: String
        var tokens: Int
        var cost: Double
        var cny: Double? = nil
        var input, read, write, output, thinking: Int?
        var uncachedCost: Double?
        var perf: PerfModelStat?
        var costMismatch: Bool?
    }

    struct Session: Decodable {
        var date, device, tool, name: String
        var project, model: String?
        var tokens: Int
        var cost: Double
        var seconds: Double?
    }

    struct Spike: Decodable {
        var date, device, tool: String
        var model, project: String?
        var tokens, at: Int
    }
}

enum InsightDates {
    static var calendar: Calendar { Calendar(identifier: .gregorian) }
    private static let formatter: DateFormatter = {
        let value = DateFormatter()
        value.locale = Locale(identifier: "en_US_POSIX")
        value.calendar = calendar
        value.timeZone = .autoupdatingCurrent
        value.dateFormat = "yyyy-MM-dd"
        return value
    }()

    static func key(_ date: Date) -> String { formatter.string(from: date) }
    static func parse(_ day: String) -> Date? { formatter.date(from: day) }

    static func days(in interval: ClosedRange<String>) -> [String] {
        guard let first = parse(interval.lowerBound), let last = parse(interval.upperBound) else { return [] }
        let count = calendar.dateComponents([.day], from: first, to: last).day ?? 0
        return (0...count).compactMap { calendar.date(byAdding: .day, value: $0, to: first).map(key) }
    }

    static func last(_ count: Int, through day: Date) -> ClosedRange<String> {
        let start = calendar.date(byAdding: .day, value: 1 - max(count, 1), to: day) ?? day
        return key(start)...key(day)
    }
}

struct InsightSummary {
    var tokens = 0
    var usd = 0.0
    var cny = 0.0
    private var hasUSD = false, hasCNY = false
    var dollars: Double? { hasUSD ? usd : nil }
    var yuan: Double? { hasCNY ? cny : nil }
    var perf: PerfModelStat?
    private var input = 0, reads = 0, writes = 0, thinking = 0, replies = 0
    private var hasCache = false, hasInput = false, priced = true
    private var inputCost = 0.0
    private var histogram: [String: Int] = [:]

    var hit: Double? {
        let denominator = input + reads + writes
        return hasCache && denominator > 0 ? Double(reads) * 100 / Double(denominator) : nil
    }
    var uncached: Int? { hasInput ? input : nil }
    var uncachedCost: Double? { hasInput && priced ? inputCost : nil }
    var thinkingShare: Double? {
        thinking + replies > 0 ? Double(thinking) * 100 / Double(thinking + replies) : nil
    }
    var p90: Double? { PerfModelStat.percentile(histogram, 0.90) }
    var p95: Double? { PerfModelStat.percentile(histogram, 0.95) }

    init(_ rows: [InsightData.Row]) {
        for row in rows {
            tokens += row.tokens
            hasUSD = hasUSD || row.cny == nil || row.cost != 0
            hasCNY = hasCNY || row.cny != nil
            usd += row.cost
            cny += row.cny ?? 0
            if let i = row.input {
                input += i
                hasInput = true
                hasCache = hasCache || row.read != nil
                reads += row.read ?? 0
                writes += row.write ?? 0
                if let value = row.uncachedCost { inputCost += value }
                else if i > 0 { priced = false }
            }
            if let t = row.thinking, let o = row.output {
                thinking += t
                replies += o
            }
            if let stat = row.perf, stat.n > 0 {
                perf = perf?.merged(with: stat) ?? stat
                if let th = stat.th { histogram.merge(th, uniquingKeysWith: +) }
            }
        }
    }
}

extension InsightData {
    static func csv(_ rows: [Row]) -> String {
        func escape(_ value: String) -> String {
            let first = value.trimmingCharacters(in: .whitespacesAndNewlines).first
            let prefix = first.map { "=+-@".contains($0) } == true ? "'" : ""
            return "\"" + prefix + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        func number<T>(_ value: T?) -> String { value.map { String(describing: $0) } ?? "" }
        var csv = "\u{feff}date,device,tool,model,tokens,usd,cny,input,cache_read,cache_write,output,thinking,uncached_usd,ttft_s,tok_per_s\r\n"
        for row in rows {
            let names = [row.date, row.device, row.tool, row.model].map(escape)
            let counts = [number(row.tokens), number(row.cost), number(row.cny), number(row.input),
                          number(row.read), number(row.write), number(row.output), number(row.thinking)]
            let metrics = [number(row.uncachedCost), number(row.perf?.ttft), number(row.perf?.tps)]
            csv += (names + counts + metrics).joined(separator: ",") + "\r\n"
        }
        return csv
    }
}

enum InsightMetric: CaseIterable, Identifiable {
    case speed, latency, cache, cost
    var id: Self { self }
    var title: String {
        switch self {
        case .speed: L("输出速度")
        case .latency: L("首字延迟")
        case .cache: L("缓存命中率")
        case .cost: L("花费")
        }
    }

    func value(_ stats: InsightSummary, money: DisplayMoney) -> Double? {
        switch self {
        case .speed: stats.perf?.tps
        case .latency: stats.perf?.ttft
        case .cache: stats.hit
        case .cost: money.amount(stats.dollars, stats.yuan)
        }
    }

    func rank(_ groups: [InsightModel], money: DisplayMoney) -> [InsightModel] {
        groups.sorted {
            let a = value($0.stats, money: money), b = value($1.stats, money: money)
            if a == b { return $0.id < $1.id }
            guard let a else { return false }
            guard let b else { return true }
            return self == .latency ? a < b : a > b
        }
    }
}

struct InsightModel: Identifiable {
    let id, name, tool: String
    let rows: [InsightData.Row]
    let stats: InsightSummary

    static func groups(_ rows: [InsightData.Row]) -> [Self] {
        Dictionary(grouping: rows, by: { $0.tool + "/" + $0.model }).compactMap { key, entries in
            guard let first = entries.first else { return nil }
            return Self(id: key, name: first.model, tool: first.tool, rows: entries, stats: InsightSummary(entries))
        }
    }
}
