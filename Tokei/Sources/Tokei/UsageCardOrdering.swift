import Foundation

enum UsageCardOrdering {
    /// Equal totals retain the input order, including quota-only cards.
    static func sorted<T>(_ cards: [T], tokens: (T) -> Int) -> [T] {
        let ranked: [(index: Int, card: T, total: Int)] = cards.enumerated().map { index, card in
            (index, card, max(0, tokens(card)))
        }
        let ordered = ranked.sorted { lhs, rhs in
            lhs.total == rhs.total ? lhs.index < rhs.index : lhs.total > rhs.total
        }
        return ordered.map { $0.card }
    }
    /// Use the selected display snapshot and the same token accounting as each card.
    /// Quota percentages, credits and context-window sizes are not token usage.
    static func tokens(for id: String, usage u: Usage, range: RangeKey) -> Int {
        switch id {
        case "claude": return u.claude.ranges.get(range).tokens
        case "codex":
            return u.codex.ranges.get(range).tokens + (u.codex.reserveRanges?.get(range).tokens ?? 0)
        case "gemini": return u.gemini.ranges.get(range).totalTokens
        default: break
        }
        let r: TokenUsageRange
        switch id {
        case "zcode": r = u.zcode.ranges.get(range)
        case "pi": r = u.pi.ranges.get(range)
        case "deepseek_harness": r = u.deepseekHarness.ranges.get(range)
        case "opencode": r = u.opencode.ranges.get(range)
        default: return 0
        }
        return r.in + r.out + r.cr + r.cw + r.reason
    }
}
