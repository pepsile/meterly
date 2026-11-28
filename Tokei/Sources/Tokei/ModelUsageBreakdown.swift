import Foundation

struct ModelUsageBreakdown {
    struct Line: Identifiable {
        enum Kind {
            case input, output, cacheRead, cacheWrite, reasoning
        }

        let id: Kind
        let tokens: Int
        var price: Double?
        var includedInOutput = false

        var cost: Double? { price.map { Double(tokens) * $0 / 1_000_000 } }
    }

    let tokens: Int
    let lines: [Line]

    init(input: Int, output: Int, cacheRead: Int, cacheWrite: Int = 0, reasoning: Int = 0,
         reasoningIncluded: Bool = false, totalTokens: Int? = nil,
         inputPrice: Double?, outputPrice: Double?, cacheReadPrice: Double?,
         usdCost: Double, hasNativeCost: Bool = false, hasOtherCharges: Bool = false) {
        func knownPrice(_ price: Double?) -> Double? {
            // Current snapshots also use zero as the sentinel for unavailable pricing.
            price.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }

        tokens = totalTokens ?? (input + output + cacheRead + cacheWrite + (reasoningIncluded ? 0 : reasoning))
        var items = [
            Line(id: .input, tokens: input, price: knownPrice(inputPrice)),
            Line(id: .output, tokens: output, price: knownPrice(outputPrice)),
            Line(id: .cacheRead, tokens: cacheRead, price: knownPrice(cacheReadPrice)),
            Line(id: .cacheWrite, tokens: cacheWrite, price: nil),
            Line(id: .reasoning, tokens: reasoning, price: reasoningIncluded ? nil : knownPrice(outputPrice),
                 includedInOutput: reasoningIncluded),
        ].filter { $0.tokens > 0 }
        let billable = items.filter { !$0.includedInOutput }
        let subtotal = billable.compactMap(\.cost).reduce(0, +)
        let complete = !hasOtherCharges && billable.allSatisfy { $0.price != nil }

        // Snapshots can retain tiered or provider-reported costs alongside base rates.
        // When those rates cannot explain the total, keep the token counts and withhold prices.
        let roundingTolerance = 0.005
        if hasNativeCost || subtotal > usdCost + roundingTolerance ||
            (complete && usdCost > subtotal + roundingTolerance) {
            for index in items.indices { items[index].price = nil }
        }
        lines = items
    }

    init(_ model: ClaudeModelStat) {
        self.init(input: model.in, output: model.out, cacheRead: model.cr, cacheWrite: model.cw,
                  inputPrice: model.pin, outputPrice: model.pout, cacheReadPrice: model.pcr,
                  usdCost: model.cost, hasOtherCharges: (model.web_searches ?? 0) > 0)
    }

    init(_ model: GeminiModelStat) {
        self.init(input: model.in, output: model.out, cacheRead: model.cached, reasoning: model.thoughts,
                  inputPrice: model.pin, outputPrice: model.pout, cacheReadPrice: model.pcr, usdCost: model.cost)
    }

    init(_ model: TokenModelStat, reasoningIncluded: Bool) {
        self.init(input: model.in, output: model.out, cacheRead: model.cr, cacheWrite: model.cw,
                  reasoning: model.reason, reasoningIncluded: reasoningIncluded, totalTokens: model.tokens,
                  inputPrice: model.pin, outputPrice: model.pout, cacheReadPrice: model.pcr,
                  usdCost: model.cost, hasNativeCost: (model.cost_cny ?? 0) > 0 || model.credits > 0)
    }
}
