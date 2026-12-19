import Foundation

struct QuotaPace {
    let remaining: Int?
    let daily: Int?
    let elapsed: Double
    /// Only an exhaustion earlier than reset needs a timestamp.
    let exhaustion: Int?

    init?(start: Int, end: Int, now: Int, used: Double, tokens: Int, capacity: Int?) {
        guard start >= 0, start < now, now < end, (0...100).contains(used), tokens >= 0 else { return nil }
        elapsed = 100 * Double(now - start) / Double(end - start)
        remaining = capacity.flatMap { $0 >= tokens ? $0 - tokens : nil }
        daily = remaining.flatMap { Int(exactly: (Double($0) / max(1, Double(end - now) / 86400)).rounded(.down)) }
        exhaustion = used > elapsed ? start + Int(Double(now - start) * 100 / used) : nil
    }
}

struct QuotaAlerts: Codable {
    enum Event: Equatable { case low(Int), full }
    private struct Sample: Codable {
        var remaining: Double
        var reset: Int
        var sampled: Int
        var sent: Set<Int> = []
    }
    private var samples: [String: Sample] = [:]

    static let initial = "20,10,5"
    static func parse(_ text: String) -> [Int]? {
        var values = Set<Int>()
        for item in text.replacingOccurrences(of: "，", with: ",").components(separatedBy: ",") {
            guard let n = Int(item.trimmingCharacters(in: .whitespaces)), (1...99).contains(n) else { return nil }
            values.insert(n)
        }
        return values.sorted(by: >)
    }

    mutating func read(key: String, remaining: Double, reset: Int, sampled: Int, now: Int,
                       stale: Bool, thresholds: [Int], authorized: Bool) -> Event? {
        guard authorized, !stale, sampled > 0, sampled <= now, now - sampled <= 1800,
              reset > now, (0...100).contains(remaining) else { return nil }
        let old = samples[key]
        var next = Sample(remaining: remaining, reset: reset, sampled: sampled)
        guard let old else { samples[key] = next; return nil }
        guard sampled > old.sampled, reset >= old.reset else { return nil }
        defer { samples[key] = next }
        if reset > old.reset {
            return old.remaining < 100 && remaining == 100 && sampled >= old.reset ? .full : nil
        }
        next.sent = old.sent
        let crossed = thresholds.filter { old.remaining > Double($0) && remaining <= Double($0) && !old.sent.contains($0) }
        next.sent.formUnion(crossed)
        return crossed.min().map(Event.low)
    }
}
