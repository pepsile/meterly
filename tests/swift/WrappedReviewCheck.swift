import Foundation

@main
struct WrappedReviewCheck {
    static func main() throws {
        checkTiers()
        let payloadURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let collected = try JSONDecoder().decode(WrappedData.self, from: Data(contentsOf: payloadURL))
        let fromCollector = WrappedReview(sources: [.init(wrapped: collected)], devices: 1)
        precondition(fromCollector.totalTokens == 460 && fromCollector.peaks.first?.tokens == 90)
        precondition(fromCollector.values[.record] == 3 && fromCollector.values[.newyear] == 1)
        precondition(fromCollector.values[.tools] == 3 && fromCollector.values[.models] == 2)
        checkMerged()
        try checkLegacy()
        print("wrapped review checks passed")
    }

    static func checkTiers() {
        precondition(WrappedBadge.allCases.count == 18)
        for badge in WrappedBadge.allCases {
            let thresholds = badge.thresholds
            precondition(badge.evaluate(0).current == nil && badge.evaluate(0).next == 0)
            precondition(badge.evaluate(0).fraction == 0)
            for (index, goal) in thresholds.enumerated() {
                let before = badge.evaluate(goal.nextDown)
                precondition(before.next == index && before.remaining > 0)
                let reached = badge.evaluate(goal)
                precondition(reached.current == index && reached.unlocked)
                if index + 1 == thresholds.count {
                    precondition(reached.next == nil && reached.fraction == 1 && reached.remaining == 0)
                } else {
                    precondition(reached.next == index + 1)
                    precondition(reached.remaining == thresholds[index + 1] - goal)
                    precondition(reached.fraction == goal / thresholds[index + 1])
                }
            }
        }
        precondition(WrappedBadge.tokens.evaluate(50_000_000).fraction == 0.5)
        precondition(WrappedBadge.tokens.evaluate(99_999_999).fraction == 0.99)
    }

    static func checkMerged() {
        let first = "2026-01-01", second = "2026-01-02", third = "2026-01-03", fourth = "2026-01-04"
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 12))!
        let am = (1 << 12) - 1
        let pm = WrappedReview.fullDayMask ^ am
        let local = WrappedData(cost_cny: 3, total_cost: 40,
                                hours: Array(repeating: 5, count: 12) + Array(repeating: 0, count: 12),
                                review: WrappedCounters(
                                    day_tokens: [first: 150, second: 300, third: 300],
                                    hour_masks: [first: am, second: am, third: am],
                                    project_days: [second: ["alpha": 170, "beta": 80]],
                                    tool_ids: ["claude", "pi"], model_ids: ["a", "b", "c"]))
        let other = WrappedData(cost_cny: 2, total_cost: 60,
                                hours: Array(repeating: 0, count: 12) + Array(repeating: 5, count: 12),
                                review: WrappedCounters(
                                    day_tokens: [first: 150, second: 100, third: 100, fourth: 500],
                                    hour_masks: [first: pm, second: pm, third: pm, fourth: pm],
                                    project_days: [second: ["beta": 110, "gamma": 30]],
                                    tool_ids: ["pi", "codex"], model_ids: ["b", "d", "e"]))
        let review = WrappedReview(sources: [.init(wrapped: local), .init(wrapped: other)], devices: 2, now: now)
        precondition(review.totalTokens == 1600 && review.totalCost == 100 && review.nativeCost == 5)
        precondition(review.activeDays == 4 && review.longestStreak == 4 && review.currentStreak == 4)
        precondition(review.values[.record] == 2 && review.values[.loop] == 3)
        precondition(review.values[.newyear] == 1 && review.values[.perpetual] == 24)
        precondition(review.values[.projects] == 3 && review.values[.multitask] == 3)
        precondition(review.values[.tools] == 3 && review.values[.models] == 5 && review.values[.devices] == 2)
        precondition(review.peaks.map(\.date) == [fourth, second, third, first])
        precondition(review.peaks[1].projects == ["beta", "alpha", "gamma"])
        precondition(review.topProject == "beta" && review.weekdays.reduce(0, +) == 1600)
        let remote = WrappedReview(sources: [.init(wrapped: other)], devices: 1, now: now)
        precondition(remote.totalTokens == 850 && remote.longestStreak == 4)
        precondition(remote.values[.devices] == 1 && remote.values[.newyear] == 0 && remote.values[.loop] == 0)
        let inactive = WrappedReview(sources: [.init(wrapped: other)], devices: 1,
                                     now: now.addingTimeInterval(86_400))
        precondition(inactive.currentStreak == 0)
    }

    static func checkLegacy() throws {
        let old = Data("""
            {"total_tokens": 75, "total_cost": 4, "active_days": 2, "first_day": "2025-12-31",
             "streak_max": 2, "peak_days": [{"date":"2026-01-01", "tokens":50, "projects":["old"]}],
             "achievements":[{"title":"outdated"}]}
            """.utf8)
        let snapshot = try JSONDecoder().decode(WrappedData.self, from: old)
        let summaryOnly = WrappedReview(sources: [.init(wrapped: snapshot)], devices: 1)
        precondition(summaryOnly.partial && summaryOnly.totalTokens == 75 && summaryOnly.activeDays == 2)
        precondition(summaryOnly.firstDay == "2025-12-31")
        let withDaily = WrappedReview(sources: [
            .init(wrapped: snapshot, legacyDays: ["2026-01-01": 50, "2025-12-31": 25]),
            .init(wrapped: WrappedData(review: WrappedCounters(day_tokens: ["2026-01-01": 20]))),
        ], devices: 2)
        precondition(withDaily.partial && withDaily.totalTokens == 95 && withDaily.activeDays == 2)
        precondition(withDaily.peaks.first?.projects == ["old"])
    }
}
