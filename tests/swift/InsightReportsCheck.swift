import Foundation

@main
enum InsightReportsCheck {
    static func main() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 31))!
        let dates = ReportDates(now)
        precondition(dates.week.current == "2026-03-30"..."2026-03-31")
        precondition(dates.week.previous == "2026-03-23"..."2026-03-24")
        precondition(dates.week.yearAgo == "2025-03-31"..."2025-04-01")
        precondition(dates.lastWeek.current == "2026-03-23"..."2026-03-29")
        precondition(dates.month.previous == "2026-02-01"..."2026-02-28")
        precondition(dates.today.previous == "2026-03-30"..."2026-03-30")
        let monday = ReportDates(calendar.date(byAdding: .day, value: 6, to: now)!)
        precondition(monday.lastWeek.current == "2026-03-30"..."2026-04-05")
        let leap = ReportDates(calendar.date(from: DateComponents(year: 2024, month: 2, day: 29))!)
        precondition(leap.today.yearAgo == nil)
        let week53 = ReportDates(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31))!)
        precondition(week53.week.yearAgo == nil)
        let rows: [InsightData.Row] = [
            .init(date: "2026-03-30", device: "a", tool: "pi", model: "x", tokens: 6, cost: 4,
                  perf: .init(tps: 10, n: 1, o: 10, g: 1)),
            .init(date: "2026-03-31", device: "b", tool: "pi", model: "x", tokens: 5, cost: 0, cny: 3,
                  perf: .init(tps: 20, n: 1, o: 60, g: 3)),
            .init(date: "2026-03-31", device: "b", tool: "pi", model: "y", tokens: 10, cost: 6),
            .init(date: "2026-03-23", device: "a", tool: "pi", model: "y", tokens: 14, cost: 1),
            .init(date: "2026-04-01", device: "b", tool: "pi", model: "y", tokens: 99, cost: 99)
        ]
        let report = ReportSummary(rows, dates.week)
        precondition(report.tokens == 21 && report.favorite == "x" && report.speed == 17.5)
        precondition(report.previousChange == 0.5 && report.yearChange == nil)
        let month = ReportSummary(rows, dates.month)
        precondition(month.usd == 11 && month.cny == 3)
        precondition(month.ratio(fee: "2", yuan: true) == nil)
        precondition(month.ratio(fee: "2", yuan: false) == nil)
        precondition(month.ratio(fee: "2", yuan: true, rate: 6) == 34.5)
        precondition(month.ratio(fee: "2", yuan: false, rate: 6) == 5.75)
        for fee in ["", "0", "-1", "nan", "inf", "2x"] {
            precondition(month.ratio(fee: fee, yuan: false) == nil)
        }
        var zero = rows[3]
        zero.tokens = 0
        let partial = ReportSummary([zero, rows[1]], dates.week)
        precondition(partial.previousChange == nil && partial.usd == nil)
        precondition(ReportSummary([], dates.week).tokens == nil)
        var lastYear = rows[0]
        lastYear.date = "2025-03-31"
        lastYear.tokens = 42
        precondition(ReportSummary(rows + [lastYear], dates.week).yearChange == -0.5)
        precondition(ReportSummary([rows[0]], dates.week).ratio(fee: "2", yuan: true) == nil)
        let sessions: [InsightData.Session] = [
            .init(date: "2026-03-30", device: "本机", tool: "pi", name: "a", tokens: 4, cost: 1, seconds: 7),
            .init(date: "2026-03-31", device: "本机", tool: "pi", name: "a", tokens: 4, cost: 2),
            .init(date: "2026-03-31", device: "本机", tool: "codex", name: "a", tokens: 6, cost: 5, seconds: 2),
            .init(date: "2026-03-31", device: "本机", tool: "pi", name: "b", tokens: 2, cost: 1, seconds: 1),
            .init(date: "2026-03-30", device: "本机", tool: "pi", name: "b", tokens: 1, cost: 1, seconds: 2)
        ]
        let ranked = SessionOrder.tokens.rank(sessions)
        precondition(ranked.count == 3 && ranked[0].tokens == 8 && ranked[0].cost == 3)
        precondition(ranked[0].seconds == nil)
        precondition(SessionOrder.cost.rank(sessions)[0].tool == "codex")
        let timed = SessionOrder.duration.rank(sessions)
        precondition(timed.first?.seconds == 3 && timed.last?.seconds == nil)
    }
}
