import Foundation

@main
struct ModelUsageBreakdownCheck {
    static func main() throws {
        let codex = try JSONDecoder().decode(TokenModelStat.self, from: Data("""
            {"name":"Codex","in":1480000,"out":510000,"cr":20620000,"reason":240000,
             "pin":10,"pout":26,"pcr":0.5,"cost":38.37}
            """.utf8))
        let model = ModelUsageBreakdown(codex, reasoningIncluded: true)
        precondition(model.tokens == 22_610_000)
        precondition(model.lines.map(\.id) == [.input, .output, .cacheRead, .reasoning])
        check(model.lines[0].cost, equals: 14.80)
        check(model.lines[1].cost, equals: 13.26)
        check(model.lines[2].cost, equals: 10.31)
        precondition(model.lines[3].includedInOutput && model.lines[3].cost == nil)

        let gemini = try JSONDecoder().decode(GeminiModelStat.self, from: Data("""
            {"name":"Gemini","in":1000000,"out":200000,"cached":300000,"thoughts":100000,
             "pin":2,"pout":10,"cost":5.15}
            """.utf8))
        let thoughts = ModelUsageBreakdown(gemini)
        precondition(thoughts.tokens == 1_600_000)
        precondition(thoughts.lines[2].price == nil && thoughts.lines[2].cost == nil)
        precondition(!thoughts.lines[3].includedInOutput)
        check(thoughts.lines[3].cost, equals: 1)

        var tiered = codex
        tiered.cost = 67
        let tieredLines = ModelUsageBreakdown(tiered, reasoningIncluded: true).lines
        precondition(tieredLines.allSatisfy { $0.price == nil && $0.cost == nil })
        precondition(tieredLines.last?.includedInOutput == true)

        var native = codex
        native.cost_cny = 18
        precondition(ModelUsageBreakdown(native, reasoningIncluded: false).lines.allSatisfy { $0.cost == nil })

        let cacheWrite = ModelUsageBreakdown(input: 0, output: 100_000, cacheRead: 0, cacheWrite: 500,
                                             inputPrice: nil, outputPrice: 10, cacheReadPrice: nil, usdCost: 2)
        precondition(cacheWrite.lines.map(\.id) == [.output, .cacheWrite])
        check(cacheWrite.lines[0].cost, equals: 1)
        precondition(cacheWrite.lines[1].cost == nil)

        print("model usage breakdown checks passed")
    }

    private static func check(_ value: Double?, equals expected: Double) {
        precondition(value.map { abs($0 - expected) < 1e-9 } == true)
    }
}
