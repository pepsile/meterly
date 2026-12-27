import SwiftUI
import AppKit

enum AppDelegate {
    static let claudeColor = NSColor.orange
    static let codexColor = NSColor.blue
}
enum Theme {
    static let claude = Color.orange
    static let codex = Color.blue
    static let gemini = Color.purple
    static let opencode = Color.cyan
}
enum DataLoader {
    static func runScriptRaw(args: [String], timeout: Double) -> (stdout: String, exitCode: Int32, timedOut: Bool) {
        fatalError()
    }
}

@main
enum DeviceMenuCheck {
    static func main() throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let config = SyncConfig(device_id: "local", sync_dir: dir.path)
        let zero: [String: Any] = ["in":0,"out":0,"cached":0,"cr":0,"cw":0,"reason":0,
            "thoughts":0,"cost":0,"sessions":0,"hit":0,"models":[]]
        var ranges = Dictionary(uniqueKeysWithValues: RangeKey.allCases.map { ($0.rawValue, zero) })
        let tool = ["ranges": ranges]
        ranges["today"]?["out"] = 100
        ranges["today"]?["cost"] = 2
        ranges["today"]?["perf"] = ["tps": 25, "n": 1]
        let now = Date()
        var raw: [String: Any] = ["claude":["ranges":ranges,"session_name":"","session_total":0],
            "codex":tool,"gemini":tool,"opencode":tool,"_ts":Int(now.timeIntervalSince1970),"_platform":"linux"]
        func load() throws -> PeerDevice {
            try JSONSerialization.data(withJSONObject: raw).write(to: dir.appendingPathComponent("remote.json"))
            let report = SyncManager.loadPeers(config: config)
            precondition(report.issues.isEmpty, "\(report.issues)")
            return report.peers[0]
        }
        let old = try load()
        precondition(old.usage.collectorVersion == nil)
        raw["_collector_version"] = "1.1.9"
        raw["_errors"] = ["codex":"offline"]
        let peer = try load()
        precondition(peer.usage.collectorVersion == "1.1.9" && peer.usage.collectionFailed)
        raw["_errors"] = [:]
        raw["_collector_version"] = "1.1.12"
        var local = try load().usage
        precondition(!local.collectionFailed)
        try checkCodexAliases(local: local, peer: peer, now: now)
        local.claude.ranges.today.out = 300
        let rows = DeviceOverview.ranked(localName: "mac", local: local, lastSync: now, peers: [peer], now: now)
        precondition(rows.map(\.name) == ["mac", "remote"])
        precondition(rows[1].share == 0.25 && rows[1].outdated && rows[1].today?.cost == "$2.00")
        precondition(DeviceStatus(lastSync: peer.lastSync, now: now.addingTimeInterval(86400)) == .offline)
        let today = TodayUsage(local)
        precondition(today.speed == 25)
        var mixed = local
        mixed.claude.ranges.today.perf = PerfStat(tps: 100, ttft: 1, n: 1, o: 1000, g: 10)
        mixed.codex.ranges.today.out = 1000
        mixed.codex.ranges.today.perf = PerfStat(tps: 20, ttft: 5, n: 1, o: 1000, g: 50)
        precondition(TodayUsage(mixed).speed == 33.3)
        let quota = MenuBarMetric(kind: .quota(.claude5h), value: "10", remaining: 10)
        let metrics = MenuBarCombination.metrics(quotas: [quota], today: today, selection: 15)
        precondition(metrics.count == 4 && metrics[1].tokens == 300)
        precondition(MenuBarTitleRenderer.metricsForDisplay(metrics, density: .full).count == 4)
        precondition(MenuBarCombination.metrics(quotas: [], today: today, selection: 0).isEmpty)
        precondition(MenuBarCombination.metrics(quotas: [quota], today: today, selection: 4).first?.value == "$2.00")
        precondition(MenuBarCombination.metrics(quotas: [], today: today, selection: 4,
                                                money: .init(currency: .cny, rate: 7.2)).first?.value == "¥14.40")
        precondition(MenuBarCombination.metrics(quotas: [], today: today, selection: 4,
                                                money: .init(currency: .cny)).first?.value == "—")
        precondition(MenuBarContent(rawValue: "combined") == .combined)
        precondition(MenuBarContent.current == .quota)
        for style in MenuBarStyle.allCases {
            let image = MenuBarTitleRenderer.render(style: style, density: .full, keepAwake: false, metrics: metrics)
            let single = MenuBarTitleRenderer.render(style: style, density: .lowest, keepAwake: false, metrics: metrics)
            precondition(image.size.width > single.size.width && image.tiffRepresentation != nil)
        }
        var invalid = local
        invalid.claude.ranges.today.out = -1
        precondition(TodayUsage(invalid).invalid && !TodayUsage(local).invalid)
        let staleRows = DeviceOverview.ranked(localName: "mac", local: nil, lastSync: nil,
                                              peers: [peer], now: now.addingTimeInterval(3 * 86400))
        precondition(staleRows.first?.today?.tokens == 0 && staleRows.allSatisfy { $0.share == 0 })
        raw["_collector_version"] = ""
        let unknown = try load()
        precondition(unknown.usage.collectorVersion == nil)
        raw["_errors"] = ["claude": "private error"]
        Usage.cleanSnapshot(&raw)
        precondition(raw["_errors"] == nil && raw["_collection_failed"] as? Bool == true)
        Usage.cleanSnapshot(&raw)
        precondition(raw["_collection_failed"] as? Bool == true)
    }

    private static func checkCodexAliases(local: Usage, peer: PeerDevice, now: Date) throws {
        // Peers with different price catalogs can send the same model with or without openai/.
        func range(_ id: String, input: Int, cached: Int, output: Int, cost: Double) throws -> CodexRange {
            let data: [String: Any] = ["name": "GPT-6.3 Astra", "model_id": id, "in": input, "out": output,
                                       "cr": cached, "reason": 4, "cost": cost]
            let stat = try JSONDecoder().decode(TokenModelStat.self, from: JSONSerialization.data(withJSONObject: data))
            return CodexRange(in: input, cached: cached, out: output, reason: 4, cost: cost, models: [stat])
        }
        let bare = try range("gpt-6.3-astra", input: 100, cached: 900, output: 10, cost: 2.25)
        var full = try range("openai/gpt-6.3-astra", input: 50, cached: 700, output: 20, cost: 3.5)
        full.models[0].tokens = full.tokens
        var base = local
        var remote = peer
        for (first, second) in [(bare, full), (full, bare)] {
            base.codex.ranges.today = first
            remote.usage.codex.ranges.today = second
            let merged = SyncManager.merge(local: base, peers: [remote], now: now).codex.ranges.today
            precondition(merged.models.count == 1, "Codex alias appeared twice")
            let model = merged.models[0]
            precondition(model.id == "openai/gpt-6.3-astra" && model.name == "GPT-6.3 Astra")
            precondition(model.in == 150 && model.cr == 1600 && model.out == 30 && model.reason == 8)
            precondition(model.cost == 5.75 && merged.cost == model.cost && merged.tokens == 1780)
            precondition(model.tokens == merged.tokens)
        }
        base.codex.ranges.today = bare
        remote.usage.codex.ranges.today = CodexRange()
        remote.usage.codex.reserveRanges = remote.usage.codex.ranges
        remote.usage.codex.reserveRanges?.today = full
        let separate = SyncManager.merge(local: base, peers: [remote], now: now)
        precondition(separate.codex.ranges.today.tokens == bare.tokens)
        precondition(separate.codex.reserveRanges?.today.tokens == full.tokens)
        for id in ["openai/gpt-6.2-astra", "openai/gpt-6.3-astra-pro", "other/gpt-6.3-astra",
                   "openai/gpt-6.3-astra-20261211"] {
            remote.usage.codex.ranges.today = try range(id, input: 10, cached: 0, output: 5, cost: 1)
            let merged = SyncManager.merge(local: base, peers: [remote], now: now)
            precondition(merged.codex.ranges.today.models.count == 2, "Distinct IDs with identical display names")
        }
    }
}
