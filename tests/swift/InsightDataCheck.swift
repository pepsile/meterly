import Foundation

@main struct InsightDataCheck {
    static func main() throws {
        let first = InsightData.Row(date: "2026-12-13", device: "=device", tool: "codex", model: "a,\"b",
                                    tokens: 120, cost: 1, input: 10, read: 90, output: 12, thinking: 8,
                                    uncachedCost: 0.05, perf: .init(tps: 100, ttft: 1, n: 9, o: 1000, g: 10, th: ["62":9]))
        var second = first
        second.date = "2026-12-19"
        second.perf = .init(tps: 20, ttft: 5, n: 1, o: 1000, g: 50, th: ["95":1])
        second.read = 0
        second.input = 100
        let total = InsightSummary([first, second])
        precondition(total.hit == 45 && total.tokens == 240 && total.thinkingShare == 40)
        precondition(total.perf?.tps == 33.3 && total.perf?.ttft == 1.01)
        precondition((total.p95 ?? 0) > (total.p90 ?? 0))
        second.perf = nil
        second.thinking = nil
        precondition(InsightSummary([second]).p95 == nil && InsightSummary([second]).thinkingShare == nil)
        let day = InsightDates.parse("2026-12-19")!
        precondition(InsightDates.last(7, through: day) == "2026-12-13"..."2026-12-19")
        precondition(InsightDates.days(in: "2024-02-28"..."2024-03-01") == ["2024-02-28", "2024-02-29", "2024-03-01"])
        second.model = "missing"
        second.cny = 2
        second.cost = 0
        var fast = first
        fast.model = "fast"
        fast.perf = .init(tps: 150, ttft: 2, n: 10)
        let dollars = DisplayMoney(currency: .usd, rate: 7.2)
        let yuan = DisplayMoney(currency: .cny, rate: 7.2)
        let models = InsightModel.groups([first, second, fast])
        precondition(InsightMetric.speed.rank(models, money: dollars).map(\.name) == ["fast", first.model, "missing"])
        precondition(InsightMetric.latency.rank(models, money: dollars).first?.name == first.model)
        precondition(InsightMetric.cost.rank(models, money: yuan).last?.name == "missing")
        precondition(InsightMetric.cost.rank(models, money: dollars).last?.name == "missing")
        precondition(InsightSummary([second]).dollars == nil && InsightSummary([first]).yuan == nil)
        precondition(InsightSummary([first, second]).yuan == 2 && InsightSummary([first, second]).dollars == 1)
        precondition(InsightMetric.cost.value(InsightSummary([first, second]), money: yuan) == 9.2)
        precondition(InsightMetric.cost.value(InsightSummary([first, second]), money: DisplayMoney()) == nil)
        let csv = InsightData.csv([first])
        precondition(csv.contains("\"'=device\"") && csv.contains("\"a,\"\"b\""))
        precondition(csv.contains("2026-12-13") && csv.contains("0.05"))
        if CommandLine.arguments.contains("--decode") {
            let data = try JSONDecoder().decode(InsightData.self, from: FileHandle.standardInput.readDataToEndOfFile())
            print("decoded", data.rows.count, data.sessions.count, data.spikes.count)
        }
    }
}
