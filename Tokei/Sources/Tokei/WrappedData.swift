import Foundation

struct WrappedProject: Codable, Identifiable {
    var name: String
    var tokens: Int
    var cost: Double
    var cost_cny: Double? = nil
    var id: String { name }
}

struct WrappedPeakDay: Codable, Identifiable {
    var date: String
    var tokens: Int
    var projects: [String]?
    var id: String { date }
}

struct WrappedCounters: Codable {
    var day_tokens: [String: Int] = [:]
    var hour_masks: [String: Int] = [:]
    var project_days: [String: [String: Int]] = [:]
    var tool_ids: [String] = []
    var model_ids: [String] = []
}

struct WrappedData: Codable {
    var total_tokens: Int? = nil
    var cost_cny: Double? = nil
    var total_cost: Double? = nil
    var active_days: Int? = nil
    var streak_max: Int? = nil
    var first_day: String? = nil
    var peak_days: [WrappedPeakDay]? = nil
    var busiest: WrappedPeakDay? = nil
    var day_projects: [String: [String]]? = nil
    var hours: [Int]? = nil
    var weekday: [Int]? = nil
    var projects: [WrappedProject]? = nil
    var review: WrappedCounters? = nil
}

enum WrappedPeriod: String {
    case all
}

struct WrappedReview {
    struct Source {
        var wrapped: WrappedData?
        var legacyDays: [String: Int] = [:]
        var legacyCost = 0.0
        var legacyCNY = 0.0
    }

    static let fullDayMask = (1 << 24) - 1

    let totalTokens: Int
    let totalCost: Double
    let nativeCost: Double
    let activeDays: Int
    let firstDay: String?
    let longestStreak: Int
    let currentStreak: Int
    let peaks: [WrappedPeakDay]
    let hours: [Int]
    let weekdays: [Int]
    let topProject: String?
    let values: [WrappedBadge: Double]
    let partial: Bool

    init(sources: [Source], devices: Int, now: Date = .now) {
        var tokensByDay = [String: Int]()
        var hoursByDay = [String: Int]()
        var projectsByDay = [String: [String: Int]]()
        var hours = Array(repeating: 0, count: 24)
        var tools = Set<String>(), models = Set<String>()
        var undatedTokens = 0
        var legacySummary: WrappedData?

        self.partial = sources.contains { $0.wrapped?.review == nil }
        self.totalCost = sources.reduce(0) { $0 + ($1.wrapped?.total_cost ?? $1.legacyCost) }
        self.nativeCost = sources.reduce(0) { $0 + ($1.wrapped?.cost_cny ?? $1.legacyCNY) }

        for source in sources {
            for (hour, tokens) in (source.wrapped?.hours ?? []).prefix(24).enumerated() {
                hours[hour] += tokens
            }
            if let data = source.wrapped?.review {
                tokensByDay.merge(data.day_tokens, uniquingKeysWith: +)
                hoursByDay.merge(data.hour_masks, uniquingKeysWith: |)
                tools.formUnion(data.tool_ids)
                models.formUnion(data.model_ids)
                for (date, projects) in data.project_days {
                    projectsByDay[date, default: [:]].merge(projects, uniquingKeysWith: +)
                }
            } else {
                // Old snapshots can still contribute exact daily totals and peak
                // projects. A summary-only snapshot has no dates for its remaining usage.
                var daily = source.legacyDays
                let peaks = source.wrapped?.peak_days ?? [source.wrapped?.busiest].compactMap { $0 }
                if daily.isEmpty {
                    daily = Dictionary(peaks.map { ($0.date, $0.tokens) }, uniquingKeysWith: max)
                    undatedTokens += max(0, (source.wrapped?.total_tokens ?? 0) - daily.values.reduce(0, +))
                    if sources.count == 1 { legacySummary = source.wrapped }
                }
                tokensByDay.merge(daily, uniquingKeysWith: +)
                var names = source.wrapped?.day_projects ?? [:]
                for peak in peaks where names[peak.date] == nil { names[peak.date] = peak.projects }
                for (date, projects) in names {
                    projectsByDay[date, default: [:]].merge(projects.map { ($0, 0) }, uniquingKeysWith: +)
                }
            }
        }

        let active = tokensByDay.keys.filter { tokensByDay[$0, default: 0] > 0 }.sorted()
        let streak = Self.streaks(active, today: now)
        self.totalTokens = tokensByDay.values.reduce(undatedTokens, +)
        self.activeDays = max(active.count, legacySummary?.active_days ?? 0)
        self.firstDay = [active.first, legacySummary?.first_day]
            .compactMap { $0 }.filter { !$0.isEmpty }.min()
        self.longestStreak = max(legacySummary?.streak_max ?? 0, streak.longest)
        self.currentStreak = streak.current
        self.hours = hours
        self.peaks = active.sorted {
            let lhs = tokensByDay[$0, default: 0], rhs = tokensByDay[$1, default: 0]
            return lhs == rhs ? $0 < $1 : lhs > rhs
        }.prefix(5).map { date in
            let names = (projectsByDay[date] ?? [:]).sorted {
                $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
            }.prefix(3).map(\.key)
            return WrappedPeakDay(date: date, tokens: tokensByDay[date, default: 0], projects: names)
        }

        var weekdays = Array(repeating: 0, count: 7)
        var record = 0, breaks = 0
        for date in active {
            let tokens = tokensByDay[date, default: 0]
            if let weekday = Self.weekday(date) { weekdays[weekday] += tokens }
            if tokens > record {
                if record > 0 { breaks += 1 }
                record = tokens
            }
        }
        if let saved = legacySummary?.weekday, saved.count == 7 { weekdays = saved }
        self.weekdays = weekdays
        let loopDays = hoursByDay.keys.filter { hoursByDay[$0] == Self.fullDayMask }.sorted()
        var projectTotals = [String: Int]()
        for projects in projectsByDay.values { projectTotals.merge(projects, uniquingKeysWith: +) }
        let top = projectTotals.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }.first
        self.topProject = top.flatMap { $0.value > 0 ? $0.key : nil }
        let hourlyTotal = hours.reduce(0, +)
        self.values = [
            .tokens: Double(totalTokens), .cost: totalCost,
            .streak: Double(longestStreak), .tenure: Double(activeDays), .burst: Double(record),
            .record: Double(breaks), .multitask: Double(projectsByDay.values.map(\.count).max() ?? 0),
            .projects: Double(projectTotals.count), .tools: Double(tools.count), .models: Double(models.count),
            .loop: Double(Self.streaks(loopDays, today: now).longest), .devices: Double(devices),
            .nightowl: Self.share(hours[0..<6].reduce(0, +), of: hourlyTotal) * 100,
            .earlybird: Self.share(hours[5..<9].reduce(0, +), of: hourlyTotal) * 100,
            .weekend: Self.share(weekdays[5] + weekdays[6], of: weekdays.reduce(0, +)) * 100,
            .perpetual: Double(hours.filter { $0 > 0 }.count),
            .focused: Self.share(top?.value ?? 0, of: projectTotals.values.reduce(0, +)) * 100,
            .newyear: hoursByDay.contains { $0.key.hasSuffix("-01-01") && $0.value & 1 != 0 } ? 1 : 0,
        ]
    }

    static func share(_ value: Int, of total: Int) -> Double {
        total > 0 ? Double(value) / Double(total) : 0
    }

    static func weekday(_ key: String) -> Int? {
        calendarDay(key).map { (calendar.component(.weekday, from: $0) + 5) % 7 }
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private static func calendarDay(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func streaks(_ keys: [String], today: Date) -> (longest: Int, current: Int) {
        let days = keys.compactMap(calendarDay)
        let local = Calendar.current.dateComponents([.year, .month, .day], from: today)
        guard let today = calendar.date(from: local) else { return (0, 0) }
        var previous: Date?, longest = 0, current = 0, run = 0
        for day in days {
            // UTC calendar arithmetic keeps adjacent civil dates consecutive over DST.
            run = previous?.addingTimeInterval(86_400) == day ? run + 1 : 1
            longest = max(longest, run)
            if (0...86_400).contains(today.timeIntervalSince(day)) { current = run }
            previous = day
        }
        return (longest, current)
    }
}

enum WrappedBadge: String, CaseIterable, Identifiable {
    case tokens, cost, streak, tenure, burst, record, multitask, projects, tools, models, loop, devices
    case nightowl, earlybird, weekend, perpetual, focused, newyear

    var id: Self { self }

    var thresholds: [Double] {
        switch self {
        case .tokens: [100_000_000, 1_000_000_000, 10_000_000_000, 100_000_000_000, 1_000_000_000_000]
        case .cost: [100, 1_000, 10_000, 100_000]
        case .streak: [7, 30, 100, 365]
        case .tenure: [30, 100, 365]
        case .burst: [100_000_000, 1_000_000_000, 5_000_000_000]
        case .record: [5, 10, 20]
        case .multitask: [3, 5, 8]
        case .projects: [10, 30, 100]
        case .tools: [3, 5, 8]
        case .models: [5, 15, 30]
        case .loop: [3, 30]
        case .devices: [2, 4]
        case .nightowl: [5]
        case .earlybird: [12]
        case .weekend: [30]
        case .perpetual: [24]
        case .focused: [50]
        case .newyear: [1]
        }
    }

    struct Progress {
        let value: Double
        let current: Int?
        let next: Int?
        let fraction: Double
        let remaining: Double

        var unlocked: Bool { current != nil }
    }

    func evaluate(_ value: Double) -> Progress {
        let thresholds = self.thresholds
        let current = thresholds.lastIndex { value >= $0 }
        let next = (current ?? -1) + 1
        guard thresholds.indices.contains(next) else {
            return Progress(value: value, current: current, next: nil, fraction: 1, remaining: 0)
        }
        let goal = thresholds[next]
        let fraction = min(thresholds.count == 1 ? 1 : 0.99, max(0, value / goal))
        return Progress(value: value, current: current, next: next, fraction: fraction, remaining: goal - value)
    }
}
