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
}
