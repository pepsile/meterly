import Foundation

enum RangeKey: String, CaseIterable, Identifiable {
    case yesterday, today, week, lastWeek = "last_week", month, year, all
    var id: String { rawValue }
    static let displayCases: [RangeKey] = [.today, .yesterday, .week, .lastWeek, .month, .year]
    var label: String {
        switch self {
        case .today: return L("今日")
        case .yesterday: return L("昨日")
        case .week: return L("本周")
        case .lastWeek: return L("上周")
        case .month: return L("本月")
        case .year: return L("本年")
        case .all: return L("全部")
        }
    }
}

struct ClaudeModelStat: Codable, Identifiable {
    var name: String
    var `in`: Int
    var out: Int
    var cr: Int
    var cw: Int
    var cost: Double
    var pin: Double      // 输入单价 $/M
    var pout: Double     // 输出单价 $/M
    var pcr: Double?     // 缓存读单价 $/M；老数据没有
    var web_searches: Int? = nil
    var web_fetches: Int? = nil
    var id: String { name }
    var total: Int { `in` + out + cr + cw }
}

/// 平均输出速度（token/秒）与 TTFT 中位数（秒）。采集器按请求计时后汇总；没有样本时整个字段缺省。
/// o/g/th 是算出它们的累加值（输出 token、生成秒数、TTFT 细分桶直方图），合并多台设备时据此重算。
/// 用不可变的引用类型：Usage 里有一百多处 perf，做成值类型会把本来就很大的 Usage 再撑大。
final class PerfStat: Codable, Equatable {
    let tps: Double
    let ttft: Double?
    let n: Int
    let o: Int?
    let g: Double?
    let tn: Int?
    let th: [String: Int]?
    let models: [String: PerfModelStat]?
    let en: Int?

    init(tps: Double, ttft: Double?, n: Int, o: Int? = nil, g: Double? = nil, tn: Int? = nil,
         th: [String: Int]? = nil, models: [String: PerfModelStat]? = nil, en: Int? = nil) {
        self.tps = tps; self.ttft = ttft; self.n = n
        self.o = o; self.g = g; self.tn = tn; self.th = th; self.models = models
        self.en = en
    }

    static func == (lhs: PerfStat, rhs: PerfStat) -> Bool {
        lhs.overall == rhs.overall && lhs.models == rhs.models
    }

    var overall: PerfModelStat { .init(tps: tps, ttft: ttft, n: n, o: o, g: g, tn: tn, th: th, en: en) }

    /// 按模型行的显示名找这一行的速度。两边名字出自同一套归并规则，但同一模型的大小写、
    /// 标点写法可能不完全一样（GLM-5.3 / glm 5.3），对不上时只比字母和数字。
    func model(named name: String) -> PerfModelStat? {
        if let exact = models?[name] { return exact }
        let key = Self.matchKey(name)
        return models?.first { Self.matchKey($0.key) == key }?.value
    }

    static func matchKey(_ name: String) -> String {
        String(String.UnicodeScalarView(
            name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// 跨设备合并：速度 = 输出 token 合计 ÷ 生成秒数合计，TTFT 按合并后的直方图重新取中位数。
    static func merged(_ lhs: PerfStat?, _ rhs: PerfStat?) -> PerfStat? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        let total = lhs.overall.merged(with: rhs.overall)
        var models = lhs.models ?? [:]
        for (name, stat) in rhs.models ?? [:] {
            models[name] = models[name].map { $0.merged(with: stat) } ?? stat
        }
        return PerfStat(tps: total.tps, ttft: total.ttft, n: total.n, o: total.o, g: total.g,
                        tn: total.tn, th: total.th, models: models.isEmpty ? nil : models, en: total.en)
    }
}

struct PerfModelStat: Codable, Equatable {
    var tps: Double
    var ttft: Double?
    var n: Int
    var o: Int? = nil
    var g: Double? = nil
    var tn: Int? = nil
    var th: [String: Int]? = nil
    var en: Int? = nil

    func merged(with other: PerfModelStat) -> PerfModelStat {
        let n = n + other.n
        var result = PerfModelStat(tps: 0, ttft: nil, n: n)
        if en != nil || other.en != nil { result.en = (en ?? 0) + (other.en ?? 0) }
        if let o, let g, let otherO = other.o, let otherG = other.g, g + otherG > 0 {
            result.o = o + otherO
            result.g = g + otherG
            result.tps = (Double(o + otherO) / (g + otherG) * 10).rounded() / 10
        } else if n > 0 {
            // 没带累加值的旧数据只能按请求数加权
            result.tps = ((tps * Double(self.n) + other.tps * Double(other.n)) / Double(n) * 10).rounded() / 10
        }
        if let th, let otherTh = other.th {
            let hist = th.merging(otherTh, uniquingKeysWith: +)
            result.th = hist
            result.tn = hist.values.reduce(0, +)
            result.ttft = PerfModelStat.median(hist)
        } else {
            // 没有直方图时只能按样本数加权两边的中位数
            let left = tn ?? (ttft == nil ? 0 : self.n), right = other.tn ?? (other.ttft == nil ? 0 : other.n)
            if left + right > 0 {
                result.tn = left + right
                let value = ((ttft ?? 0) * Double(left) + (other.ttft ?? 0) * Double(right)) / Double(left + right)
                result.ttft = (value * 100).rounded() / 100
            }
        }
        return result
    }

    /// 和采集器同一套分桶：第 0 桶 [0, 0.05)，第 k 桶 [0.05×1.05^(k-1), 0.05×1.05^k)，桶内线性插值。
    static func median(_ hist: [String: Int]) -> Double? {
        percentile(hist, 0.5)
    }

    static func percentile(_ hist: [String: Int], _ fraction: Double) -> Double? {
        guard (0...1).contains(fraction) else { return nil }
        let buckets = hist.compactMap { key, count in Int(key).map { ($0, count) } }
            .filter { $0.1 > 0 }.sorted { $0.0 < $1.0 }
        let total = buckets.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        func atRank(_ rank: Int) -> Double {
            var seen = 0
            for (bucket, count) in buckets {
                if seen + count >= rank {
                    let low = bucket <= 0 ? 0 : 0.05 * pow(1.05, Double(bucket - 1))
                    let high = 0.05 * pow(1.05, Double(max(bucket, 0)))
                    return low + (high - low) * ((Double(rank - seen) - 0.5) / Double(count))
                }
                seen += count
            }
            return 0
        }
        if fraction != 0.5 {
            let rank = max(1, Int(ceil(Double(total) * fraction)))
            return (atRank(rank) * 100).rounded() / 100
        }
        return ((atRank((total + 1) / 2) + atRank((total + 2) / 2)) / 2 * 100).rounded() / 100
    }
}

struct ClaudeRange: Codable {
    var hit: Double
    var `in`: Int
    var out: Int
    var cr: Int
    var cw: Int
    var cost: Double
    var models: [ClaudeModelStat] = []
    var sessions: Int = 0
    var perf: PerfStat? = nil

    var tokens: Int { `in` + out + cr + cw }
}

struct ClaudeRanges: Codable {
    var today: ClaudeRange
    var yesterday: ClaudeRange
    var week: ClaudeRange
    var last_week: ClaudeRange
    var month: ClaudeRange
    var year: ClaudeRange
    var all: ClaudeRange?
    func get(_ k: RangeKey) -> ClaudeRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: ClaudeRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}

struct ClaudeStat: Codable {
    var ranges: ClaudeRanges
    var session_name: String
    var session_total: Int
    var q5: Double?
    var q5_reset: Int?
    var q7: Double?
    var q7_reset: Int?
    var qf: Double?
    var qf_reset: Int?
    var q_updated: Int?
    var q5_stale: Bool?
    var q7_stale: Bool?
    var qf_stale: Bool?
}

struct CodexRange: Codable {
    var hit: Double
    var `in`: Int
    var cached: Int
    var out: Int
    var reason: Int
    var cost: Double
    var sessions: Int = 0
    var models: [TokenModelStat] = []
    var perf: PerfStat? = nil

    var tokens: Int { `in` + cached + out }

    init(hit: Double = 0, `in` input: Int = 0, cached: Int = 0, out: Int = 0,
         reason: Int = 0, cost: Double = 0, sessions: Int = 0, models: [TokenModelStat] = []) {
        self.hit = hit
        self.in = input
        self.cached = cached
        self.out = out
        self.reason = reason
        self.cost = cost
        self.sessions = sessions
        self.models = models
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hit = try c.decodeIfPresent(Double.self, forKey: .hit) ?? 0
        `in` = try c.decodeIfPresent(Int.self, forKey: .in) ?? 0
        cached = try c.decodeIfPresent(Int.self, forKey: .cached) ?? 0
        out = try c.decodeIfPresent(Int.self, forKey: .out) ?? 0
        reason = try c.decodeIfPresent(Int.self, forKey: .reason) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost) ?? 0
        sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        models = try c.decodeIfPresent([TokenModelStat].self, forKey: .models) ?? []
        perf = try? c.decodeIfPresent(PerfStat.self, forKey: .perf)
    }
}

struct CodexRanges: Codable {
    var today: CodexRange
    var yesterday: CodexRange
    var week: CodexRange
    var last_week: CodexRange
    var month: CodexRange
    var year: CodexRange
    var all: CodexRange?
    func get(_ k: RangeKey) -> CodexRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: CodexRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}

struct CodexStat: Codable {
    var ranges: CodexRanges
    var reserveRanges: CodexRanges?
    var reserveQuota: CodexReserveQuota?
    var p5: Double?
    var pw: Double?
    var r5: Int?
    var rw: Int?
    var q_updated: Int?
    var p5_stale: Bool?
    var pw_stale: Bool?
    var plan: String?
    var reset_cards: CodexResetCards?

    enum CodingKeys: String, CodingKey {
        case ranges
        case reserveRanges = "reserve_ranges"
        case reserveQuota = "reserve_quota"
        case p5, pw, r5, rw, q_updated, p5_stale, pw_stale, plan, reset_cards
    }
}

struct CodexResetCards: Codable {
    var count: Int
    var expires: [Int]
    var updated: Int?
}

struct CodexReserveQuota: Codable {
    var usedPercent: Double?
    var resetsAt: Int?
    var windowMinutes: Int?
    var plan: String?
    var updated: Int?
    var stale: Bool?

    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case resetsAt = "resets_at"
        case windowMinutes = "window_minutes"
        case plan, updated, stale
    }
}

struct GeminiModelStat: Codable, Identifiable {
    var name: String
    var `in`: Int
    var out: Int
    var cached: Int
    var thoughts: Int
    var cost: Double
    var pin: Double      // 输入单价 $/M
    var pout: Double     // 输出单价 $/M
    var pcr: Double?     // 缓存读单价 $/M；老数据没有
    var id: String { name }
}

struct GeminiRange: Codable {
    var hit: Double
    var `in`: Int
    var out: Int
    var cached: Int
    var thoughts: Int
    var cost: Double
    var models: [GeminiModelStat] = []
    var sessions: Int = 0
    var perf: PerfStat? = nil

    var totalTokens: Int { self.in + out + cached + thoughts }
    var hasUsage: Bool { sessions > 0 || totalTokens > 0 }
}

struct GeminiRanges: Codable {
    var today: GeminiRange
    var yesterday: GeminiRange
    var week: GeminiRange
    var last_week: GeminiRange
    var month: GeminiRange
    var year: GeminiRange
    var all: GeminiRange?

    func get(_ k: RangeKey) -> GeminiRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: GeminiRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}

struct GeminiStat: Codable {
    var ranges: GeminiRanges
}

struct TokenModelStat: Codable, Identifiable {
    var modelId: String?
    var name: String
    var tokens: Int?
    var `in`: Int
    var out: Int
    var cr: Int = 0
    var cw: Int = 0
    var reason: Int = 0
    var cost_cny: Double? = nil
    var cost: Double
    var credits: Double = 0
    var pin: Double = 0
    var pout: Double = 0
    var pcr: Double = 0
    /// 这个模型没有公开价、按别的模型估算成本时，参照的那个模型名。
    var pref: String? = nil
    var id: String { modelId ?? name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modelId = try c.decodeIfPresent(String.self, forKey: .modelId)
        name = try c.decode(String.self, forKey: .name)
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens)
        `in` = try c.decodeIfPresent(Int.self, forKey: .in) ?? 0
        out = try c.decodeIfPresent(Int.self, forKey: .out) ?? 0
        cr = try c.decodeIfPresent(Int.self, forKey: .cr) ?? 0
        cw = try c.decodeIfPresent(Int.self, forKey: .cw) ?? 0
        reason = try c.decodeIfPresent(Int.self, forKey: .reason) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost) ?? 0
        credits = try c.decodeIfPresent(Double.self, forKey: .credits) ?? 0
        cost_cny = try c.decodeIfPresent(Double.self, forKey: .cost_cny)
        pin = try c.decodeIfPresent(Double.self, forKey: .pin) ?? 0
        pout = try c.decodeIfPresent(Double.self, forKey: .pout) ?? 0
        pcr = try c.decodeIfPresent(Double.self, forKey: .pcr) ?? 0
        pref = try c.decodeIfPresent(String.self, forKey: .pref)
    }

    private enum CodingKeys: String, CodingKey {
        case modelId = "model_id"
        case name, tokens, `in`, out, cr, cw, reason, cost, cost_cny, pin, pout, pcr, pref
        case credits
    }
}
struct TokenUsageRange: Codable {
    var tokens: Int
    var hit: Double
    var `in`: Int
    var out: Int
    var cr: Int
    var cw: Int
    var reason: Int
    var cost_cny: Double? = nil
    var cost: Double
    var credits: Double
    var requests: Int
    var sessions: Int = 0
    var models: [TokenModelStat] = []
    var coverage: String?
    var perf: PerfStat? = nil

    var totalTokens: Int {
        tokens > 0 ? tokens : `in` + out + cr + cw + reason
    }

    var hasComponents: Bool {
        `in` + out + cr + cw + reason > 0
    }

    init(tokens: Int = 0, hit: Double = 0, `in` input: Int = 0, out: Int = 0,
         cr: Int = 0, cw: Int = 0, reason: Int = 0, cost: Double = 0,
         credits: Double = 0, requests: Int = 0, sessions: Int = 0, models: [TokenModelStat] = [],
         coverage: String? = nil) {
        self.tokens = tokens
        self.hit = hit
        self.in = input
        self.out = out
        self.cr = cr
        self.cw = cw
        self.reason = reason
        self.cost = cost
        self.credits = credits
        self.requests = requests
        self.sessions = sessions
        self.models = models
        self.coverage = coverage
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens) ?? 0
        hit = try c.decodeIfPresent(Double.self, forKey: .hit) ?? 0
        `in` = try c.decodeIfPresent(Int.self, forKey: .in) ?? 0
        out = try c.decodeIfPresent(Int.self, forKey: .out) ?? 0
        cr = try c.decodeIfPresent(Int.self, forKey: .cr) ?? 0
        cw = try c.decodeIfPresent(Int.self, forKey: .cw) ?? 0
        reason = try c.decodeIfPresent(Int.self, forKey: .reason) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost) ?? 0
        credits = try c.decodeIfPresent(Double.self, forKey: .credits) ?? 0
        cost_cny = try c.decodeIfPresent(Double.self, forKey: .cost_cny)
        requests = try c.decodeIfPresent(Int.self, forKey: .requests) ?? 0
        sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        models = try c.decodeIfPresent([TokenModelStat].self, forKey: .models) ?? []
        coverage = try c.decodeIfPresent(String.self, forKey: .coverage)
        perf = try? c.decodeIfPresent(PerfStat.self, forKey: .perf)
    }
}
struct TokenUsageRanges: Codable {
    var today, yesterday, week, last_week, month, year: TokenUsageRange
    var all: TokenUsageRange? = nil
    static var empty: TokenUsageRanges {
        let r = TokenUsageRange()
        return TokenUsageRanges(today: r, yesterday: r, week: r, last_week: r, month: r, year: r)
    }
    func get(_ k: RangeKey) -> TokenUsageRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: TokenUsageRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}
struct TokenUsageStat: Codable {
    var ranges: TokenUsageRanges
    var quota: ProviderQuotaStat? = nil
}

struct ProviderQuotaWindow: Codable, Identifiable {
    var id = ""
    var title = ""
    var used_pct: Double?
    var reset: Int?
    var window_minutes: Int?
    var detail: String?
    var usage_known = true

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? id
        used_pct = try? c.decodeIfPresent(Double.self, forKey: .used_pct)
        reset = try? c.decodeIfPresent(Int.self, forKey: .reset)
        window_minutes = try? c.decodeIfPresent(Int.self, forKey: .window_minutes)
        detail = try? c.decodeIfPresent(String.self, forKey: .detail)
        usage_known = (try? c.decodeIfPresent(Bool.self, forKey: .usage_known)) ?? true
    }
}

struct ProviderQuotaDetail: Codable {
    var label = ""
    var value = ""
    var secondary: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        secondary = try? c.decodeIfPresent(String.self, forKey: .secondary)
    }
}

struct ProviderQuotaStat: Codable {
    var available = false
    var plan: String?
    var account: String?
    var account_key: String?
    var windows: [ProviderQuotaWindow] = []
    var details: [ProviderQuotaDetail] = []
    var source: String?
    /// Set when the reading was borrowed from another synced device.
    var device: String?
    var updated: Int?
    var stale = false

    /// Only current, known quota readings may become history points.
    func remainingByWindow(at date: Date = Date()) -> [String: Double] {
        guard available, !stale else { return [:] }
        let now = Int(date.timeIntervalSince1970)
        return windows.reduce(into: [:]) { result, window in
            guard !window.id.isEmpty, window.usage_known,
                  let used = window.used_pct, used.isFinite, (0...100).contains(used),
                  window.reset.map({ $0 > now }) ?? true else { return }
            result[window.id] = 100 - used
        }
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = (try? c.decodeIfPresent(Bool.self, forKey: .available)) ?? false
        plan = try? c.decodeIfPresent(String.self, forKey: .plan)
        account = try? c.decodeIfPresent(String.self, forKey: .account)
        account_key = try? c.decodeIfPresent(String.self, forKey: .account_key)
        windows = (try? c.decodeIfPresent([ProviderQuotaWindow].self, forKey: .windows)) ?? []
        details = (try? c.decodeIfPresent([ProviderQuotaDetail].self, forKey: .details)) ?? []
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        device = try? c.decodeIfPresent(String.self, forKey: .device)
        updated = try? c.decodeIfPresent(Int.self, forKey: .updated)
        stale = (try? c.decodeIfPresent(Bool.self, forKey: .stale)) ?? false
    }
}

/// 写时复制的堆上存储。Usage 有三十多个工具字段，全部内联时超过 30 KB：每复制一次、每多一个
/// 临时值都要在栈上放一整份，编译器展开后的函数栈帧动辄上百 KB，后台线程 512 KB 的栈会被撑爆。
/// 字段放到堆上后 Usage 只剩一排指针，改哪个字段才复制哪个，值语义不变。
@propertyWrapper
struct Boxed<Value> {
    private final class Storage {
        var value: Value
        init(_ value: Value) { self.value = value }
    }
    private var storage: Storage

    init(wrappedValue: Value) { storage = Storage(wrappedValue) }

    var wrappedValue: Value {
        get { storage.value }
        set {
            if isKnownUniquelyReferenced(&storage) { storage.value = newValue }
            else { storage = Storage(newValue) }
        }
        _modify {
            if !isKnownUniquelyReferenced(&storage) { storage = Storage(storage.value) }
            yield &storage.value
        }
    }
}

extension Boxed: Decodable where Value: Decodable {
    init(from decoder: Decoder) throws { storage = Storage(try Value(from: decoder)) }
}

extension Boxed: Encodable where Value: Encodable {
    func encode(to encoder: Encoder) throws { try storage.value.encode(to: encoder) }
}

/// 解码时编译器会把三十多个工具的解码全部展开在一个函数里，栈帧仍有上百 KB；
/// 所有解码统一走这里，放到 16 MB 栈的专用线程上做，不占调用方线程的栈。
extension Usage {
    static func decode(from data: Data) throws -> Usage {
        final class Box: @unchecked Sendable { var result: Result<Usage, Error>? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.result = Result { try JSONDecoder().decode(Usage.self, from: data) }
            done.signal()
        }
        thread.stackSize = 16 << 20
        thread.start()
        done.wait()
        return try box.result!.get()
    }
}

struct Usage: Codable {
    var collectorVersion: String?
    var collectionFailed = false

    // Keep health metadata in the local cache without retaining raw error messages.
    static func cleanSnapshot(_ raw: inout [String: Any]) {
        if let errors = raw["_errors"] as? [String: Any] {
            raw["_collection_failed"] = !errors.isEmpty
        }
        for key in raw.keys where key.hasPrefix("_") && key != "_collector_version" && key != "_collection_failed" {
            raw.removeValue(forKey: key)
        }
    }

    @Boxed var claude: ClaudeStat
    @Boxed var codex: CodexStat
    @Boxed var gemini: GeminiStat
    @Boxed var zcode: TokenUsageStat
    @Boxed var pi: TokenUsageStat
    @Boxed var deepseekHarness: TokenUsageStat
    @Boxed var opencode: TokenUsageStat
    @Boxed var antigravity: ProviderQuotaStat

    func replacingRanges(with source: Usage?) -> Usage {
        guard let source else { return self }
        var scoped = self
        scoped.claude.ranges = source.claude.ranges
        scoped.codex.ranges = source.codex.ranges
        scoped.codex.reserveRanges = source.codex.reserveRanges
        scoped.gemini.ranges = source.gemini.ranges
        scoped.zcode.ranges = source.zcode.ranges
        scoped.pi.ranges = source.pi.ranges
        scoped.deepseekHarness.ranges = source.deepseekHarness.ranges
        scoped.opencode.ranges = source.opencode.ranges
        return scoped
    }

    enum CodingKeys: String, CodingKey {
        case claude, codex, gemini, zcode, pi, opencode, antigravity
        case collectorVersion = "_collector_version"
        case collectionFailed = "_collection_failed"
        case deepseekHarness = "deepseek_harness"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let version = try? c.decode(String.self, forKey: .collectorVersion),
           version.range(of: #"^[0-9]+(\.[0-9]+)*$"#, options: .regularExpression) != nil {
            collectorVersion = version
        }
        collectionFailed = (try? c.decode(Bool.self, forKey: .collectionFailed)) ?? false
        claude = try c.decode(ClaudeStat.self, forKey: .claude)
        codex = try c.decode(CodexStat.self, forKey: .codex)
        gemini = try c.decode(GeminiStat.self, forKey: .gemini)
        zcode = try c.decodeIfPresent(TokenUsageStat.self, forKey: .zcode) ?? TokenUsageStat(ranges: .empty)
        pi = try c.decodeIfPresent(TokenUsageStat.self, forKey: .pi) ?? TokenUsageStat(ranges: .empty)
        deepseekHarness = try c.decodeIfPresent(TokenUsageStat.self, forKey: .deepseekHarness) ?? TokenUsageStat(ranges: .empty)
        opencode = try c.decode(TokenUsageStat.self, forKey: .opencode)
        antigravity = try c.decodeIfPresent(ProviderQuotaStat.self, forKey: .antigravity) ?? ProviderQuotaStat()
    }
}

enum Fmt {
    static func credits(_ n: Double) -> String {
        if abs(n.rounded() - n) < 0.000_001 {
            return String(format: "%.0f", n)
        }
        return String(format: "%.2f", n)
            .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
    }

    static func human(_ n: Int) -> String {
        let v = Double(n)
        // 中文按「亿」进位；其他语言用国际通行的 B（十亿）。
        if L10n.isChinese {
            if v >= 100_000_000 { return String(format: "%.1f亿", v / 100_000_000) } // l10n-ignore
        } else if v >= 1_000_000_000 {
            return String(format: "%.1fB", v / 1_000_000_000)
        }
        if v >= 1_000_000 { return String(format: "%.1fM", v / 1_000_000) }
        if v >= 1_000 { return String(format: "%.0fK", v / 1_000) }
        return String(format: "%.0f", v)
    }

    /// 千分位精确写法，如 234,567,890。分隔符固定为逗号，不随语言环境变化。
    static func grouped(_ n: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: n)) ?? String(n)
    }

    static func reset(_ epoch: Int?) -> String {
        guard let e = epoch else { return "?" }
        let d = Date(timeIntervalSince1970: TimeInterval(e))
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)
    }

    static func day(_ epoch: Int?) -> String {
        guard let e = epoch else { return "?" }
        let f = DateFormatter()
        f.dateFormat = "MM-dd"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(e)))
    }

    /// 按系统时区显示时刻（Codex 重置卡到期时间等），和额度行的重置时间一致。
    static func localTime(_ epoch: Int) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    /// 重置卡到期列表上的时区说明，如「本地 · GMT+8」。
    static func localTimeZoneCaption() -> String {
        let zone = TimeZone.current
        let locale = Locale(identifier: AppLanguage.current.rawValue)
        let name = zone.localizedName(for: .shortStandard, locale: locale)
            ?? zone.localizedName(for: .generic, locale: locale)
            ?? zone.identifier
        return L("本地 · %@", name)
    }

    /// 离到期还有多久。重置卡往往十几天后才到期，两天以上按天显示（16d6h），
    /// 两天以内同 countdown；已经过了就是「已到期」。
    static func remaining(_ epoch: Int, now: Date = Date()) -> String {
        let seconds = Int(TimeInterval(epoch) - now.timeIntervalSince1970)
        if seconds <= 0 { return L("已到期") }
        if seconds >= 2 * 86400 { return "\(seconds / 86400)d\((seconds % 86400) / 3600)h" }
        let h = seconds / 3600, m = (seconds % 3600) / 60
        return h > 0 ? "\(h)h\(m)m" : "\(max(m, 1))m"
    }

    static func countdown(_ epoch: Int?) -> String {
        guard let e = epoch else { return "?" }
        let s = TimeInterval(e) - Date().timeIntervalSince1970
        if s <= 0 { return L("即将重置") }
        let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
        return h > 0 ? "\(h)h\(m)m" : "\(m)m"
    }

    /// 输出速度：两位数以上取整（98 tok/s），以下留一位小数（6.2 tok/s）。
    static func tps(_ value: Double) -> String {
        value >= 10 ? String(format: "%.0f tok/s", value) : String(format: "%.1f tok/s", value)
    }

    /// 首字延迟这类秒级时长：1.4s、12s。
    static func seconds(_ value: Double) -> String {
        value >= 10 ? String(format: "%.0fs", value) : String(format: "%.1fs", value)
    }

    static func duration(_ ms: Int) -> String {
        let s = ms / 1000
        if s >= 3600 { return String(format: "%dh%dm", s / 3600, (s % 3600) / 60) }
        if s >= 60 { return String(format: "%dm%ds", s / 60, s % 60) }
        return "\(s)s"
    }

    static func price(_ x: Double) -> String { String(format: "%g", x) }

    /// 周一到周日的短标签。中文沿用「一…日」，其他语言用系统自带的缩写（Mon / lun. / 月 / 월）。
    static var weekdayLabels: [String] {
        if L10n.isChinese { return ["一", "二", "三", "四", "五", "六", "日"] } // l10n-ignore
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: AppLanguage.current.rawValue)
        let sundayFirst = formatter.shortStandaloneWeekdaySymbols ?? []
        guard sundayFirst.count == 7 else { return ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"] }
        return Array(sundayFirst[1...]) + [sundayFirst[0]]
    }

    static func relativeDate(_ iso: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: iso) else { return iso }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: d),
                                                    to: Calendar.current.startOfDay(for: Date())).day ?? 0
        if days == 0 { return L("今天") }
        if days == 1 { return L("昨天") }
        if days <= 7 { return L("%@天前", days) }
        if days <= 30 { return L("%@周前", days / 7) }
        return L("%@月前", days / 30)
    }
}

/// Cost fields retain native currencies; no exchange-rate conversion or mixed sum.
func nativeMoney(_ usd: Double, _ cny: Double? = nil) -> String {
    // 不到 1 分的写「<$0.01」：$0.00 看着像没算钱，其实是算了、只是很少
    func amount(_ symbol: String, _ value: Double) -> String {
        value > 0 && value < 0.005 ? "<\(symbol)0.01" : String(format: "\(symbol)%.2f", value)
    }
    var parts: [String] = []
    if usd > 0 || (cny ?? 0) <= 0 { parts.append(amount("$", usd)) }
    if let cny, cny > 0 { parts.append(amount("¥", cny)) }
    return parts.joined(separator: " + ")
}

/// Today's device totals, including Codex reserve and both native currencies.
struct TodayUsage {
    private(set) var tokens = 0
    private(set) var usd = 0.0
    private(set) var cny = 0.0
    private var performance: PerfModelStat?
    private(set) var invalid = false

    var cost: String { nativeMoney(usd, cny) }
    var speed: Double? { performance?.tps }

    init(_ usage: Usage) {
        let c = usage.claude.ranges.today
        add([c.in, c.cr, c.cw], output: c.out, cost: c.cost, perf: c.perf)
        for x in [usage.codex.ranges.today, usage.codex.reserveRanges?.today].compactMap({ $0 }) {
            add([x.in, x.cached], output: x.out, cost: x.cost, perf: x.perf)
        }
        let g = usage.gemini.ranges.today
        add([g.in, g.cached, g.thoughts], output: g.out, cost: g.cost, perf: g.perf)
        for r in [usage.zcode, usage.pi, usage.deepseekHarness, usage.opencode].map({ $0.ranges.today }) {
            add([r.in, r.cr, r.cw, r.reason], output: r.out, cost: r.cost, yuan: r.cost_cny ?? 0, perf: r.perf)
        }
    }

    private mutating func add(_ inputs: [Int], output: Int, cost: Double, yuan: Double = 0, perf: PerfStat?) {
        guard cost >= 0, yuan >= 0 else { invalid = true; return }
        let previous = tokens
        for value in inputs + [output] {
            guard value >= 0, value <= Int.max - tokens else { invalid = true; return }
            tokens += value
        }
        usd += cost
        cny += yuan
        if tokens > previous, let perf, perf.n > 0, perf.tps > 0 {
            performance = performance?.merged(with: perf.overall) ?? perf.overall
        }
    }
}
