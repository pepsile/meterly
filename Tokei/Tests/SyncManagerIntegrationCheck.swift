import Foundation
import Darwin

// SyncManager's peer dashboard payload references Codable types defined by the UI.
// The standalone integration binary only needs their decoding shape names.
struct DailyCost: Codable {}
struct WrappedData: Codable {}

private enum CheckError: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let message): return message
        }
    }
}

@main
private enum SyncManagerIntegrationCheck {
    private struct CommandResult {
        var status: Int32
        var output: String
    }

    private static var roots: [URL] = []
    private static let quotaNow = Date(timeIntervalSince1970: 1_800_000_000)
    private static var quotaNowSeconds: Int { Int(quotaNow.timeIntervalSince1970) }

    static func main() throws {
        if CommandLine.arguments.count == 2,
           CommandLine.arguments[1] == "--isolated-config-identity-parent-check" {
            try testSaveConfigRejectsDeviceIdentityChangeInIsolatedHome()
            print("isolated config identity parent check passed")
            return
        }
        if CommandLine.arguments.count == 3,
           CommandLine.arguments[1] == "--isolated-config-identity-check" {
            try runIsolatedConfigIdentityCheck(
                expectedHome: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            )
            return
        }
        defer {
            for root in roots {
                try? FileManager.default.removeItem(at: root)
            }
        }
        try testPeerClaudeQuotaAdoptionAndPrecedence()
        try testPeerClaudeQuotaFreshnessIsRecomputedAtMergeTime()
        try testPeerClaudeQuotaIsReplacedAsOneGroup()
        try testPeerClaudeQuotaTieBreakAndMultiplePeers()
        try testClaudeWebToolCountsMergeWithOldSnapshot()
        try testServerStatusAndIntervalMapping()
        try testSaveConfigRejectsDeviceIdentityChangeInIsolatedHome()
        try testPeerLoaderReportsBadFilesIndependently()
        try testDeviceScopeMigrationAndFallback()
        try testPeerScopeAlignsRangesAndPreservesAccountQuotas()
        try testTokenUsageQuotaBackwardCompatibility()
        print("SyncManager integration checks passed: 11")
    }

    private static func testPeerClaudeQuotaAdoptionAndPrecedence() throws {
        let fresh = quotaNowSeconds - 60
        let local = try usage(input: 100) { _ in }
        let peerUsage = try usage(input: 50) {
            $0.q5 = 40; $0.q5_reset = quotaNowSeconds + 3600
            $0.q7 = 60; $0.q7_reset = quotaNowSeconds + 86400
            $0.qf = 20; $0.qf_reset = quotaNowSeconds + 86400
            $0.q_updated = fresh
        }

        // 本机没有额度：采用 peer 的；token 照常相加。
        let adopted = SyncManager.merge(local: local, peers: [peer("cloud", peerUsage)], now: quotaNow)
        try expect(adopted.claude.q5 == 40 && adopted.claude.q7 == 60 && adopted.claude.qf == 20,
                   "local without quota did not adopt the peer quota")
        try expect(adopted.claude.q_updated == fresh, "adopted quota lost its q_updated")
        try expect(adopted.claude.q5_stale == false && adopted.claude.q7_stale == false
                       && adopted.claude.qf_stale == false,
                   "fresh peer quota was flagged stale")
        try expect(adopted.claude.ranges.today.in == 150,
                   "adopting the quota broke token merging: \(adopted.claude.ranges.today.in)")

        // peer 没有任何额度：不采用，也不能把本机的清空。
        let localWithQuota = try usage { $0.q5 = 10; $0.q7 = 20; $0.q_updated = fresh }
        let noQuotaPeer = try usage { $0.q_updated = fresh + 100 } // 更新，但三个额度都没有值
        let kept = SyncManager.merge(local: localWithQuota, peers: [peer("cloud", noQuotaPeer)], now: quotaNow)
        try expect(kept.claude.q5 == 10 && kept.claude.q7 == 20 && kept.claude.q_updated == fresh,
                   "peer without quota overwrote the local quota")

        // peer 更新：采用。
        let olderLocal = try usage { $0.q5 = 10; $0.q7 = 20; $0.q_updated = fresh - 600 }
        let newerPeer = SyncManager.merge(local: olderLocal, peers: [peer("cloud", peerUsage)], now: quotaNow)
        try expect(newerPeer.claude.q5 == 40 && newerPeer.claude.q_updated == fresh,
                   "newer peer quota was not adopted")

        // peer 更旧：不采用。
        let newerLocal = try usage { $0.q5 = 10; $0.q7 = 20; $0.q_updated = fresh + 30 }
        let olderPeer = SyncManager.merge(local: newerLocal, peers: [peer("cloud", peerUsage)], now: quotaNow)
        try expect(olderPeer.claude.q5 == 10 && olderPeer.claude.q7 == 20
                       && olderPeer.claude.q_updated == fresh + 30,
                   "older peer quota replaced the newer local quota")
    }

    private static func testPeerClaudeQuotaFreshnessIsRecomputedAtMergeTime() throws {
        let local = try usage { _ in }

        // 快照写入时标的是"没过期"，但已经是 31 分钟前的数据：合并时按现在重算成过期。
        let aged = try usage {
            $0.q5 = 40; $0.q5_reset = quotaNowSeconds + 3600; $0.q5_stale = false
            $0.q7 = 60; $0.q7_reset = quotaNowSeconds + 86400; $0.q7_stale = false
            $0.qf = nil; $0.qf_stale = false
            $0.q_updated = quotaNowSeconds - 31 * 60
        }
        let old = SyncManager.merge(local: local, peers: [peer("cloud", aged)], now: quotaNow)
        try expect(old.claude.q5 == 40, "stale peer quota was not adopted when local had none")
        try expect(old.claude.q5_stale == true && old.claude.q7_stale == true,
                   "peer quota older than 30 minutes was not flagged stale")
        try expect(old.claude.qf_stale == false, "a window without a value was flagged stale")

        // 29 分钟前：还算新。
        let almost = try usage {
            $0.q5 = 40; $0.q5_reset = quotaNowSeconds + 3600
            $0.q_updated = quotaNowSeconds - 29 * 60
        }
        let notYet = SyncManager.merge(local: local, peers: [peer("cloud", almost)], now: quotaNow)
        try expect(notYet.claude.q5_stale == false, "29-minute-old peer quota was flagged stale")

        // 快照里标了"过期"，现在看其实在 TTL 内：以现在为准，不沿用旧标记。
        let mislabeled = try usage {
            $0.q5 = 40; $0.q5_reset = quotaNowSeconds + 3600; $0.q5_stale = true
            $0.q_updated = quotaNowSeconds - 60
        }
        let relabeled = SyncManager.merge(local: local, peers: [peer("cloud", mislabeled)], now: quotaNow)
        try expect(relabeled.claude.q5_stale == false, "the peer's own stale flag was carried over")

        // 数据是新的，但 5 小时窗口的 reset 时刻已过：只有这个窗口过期。
        let resetPassed = try usage {
            $0.q5 = 90; $0.q5_reset = quotaNowSeconds - 1
            $0.q7 = 60; $0.q7_reset = quotaNowSeconds + 86400
            $0.q_updated = quotaNowSeconds - 60
        }
        let reset = SyncManager.merge(local: local, peers: [peer("cloud", resetPassed)], now: quotaNow)
        try expect(reset.claude.q5_stale == true, "q5 with a passed reset time was not flagged stale")
        try expect(reset.claude.q7_stale == false, "q7 was flagged stale by q5's reset time")

        // 没有 q_updated 的 peer 额度当作过期（和 Python 端一致）。
        let undated = try usage { $0.q5 = 40; $0.q5_reset = quotaNowSeconds + 3600 }
        let undatedMerged = SyncManager.merge(local: local, peers: [peer("cloud", undated)], now: quotaNow)
        try expect(undatedMerged.claude.q5_stale == true, "peer quota without q_updated was not flagged stale")
    }

    private static func testPeerClaudeQuotaIsReplacedAsOneGroup() throws {
        let fresh = quotaNowSeconds - 60
        // 本机：q5/q7/qf 都有，更旧。peer：只有 q7，更新。
        let local = try usage {
            $0.q5 = 11; $0.q5_reset = quotaNowSeconds + 111; $0.q5_stale = false
            $0.q7 = 22; $0.q7_reset = quotaNowSeconds + 222; $0.q7_stale = false
            $0.qf = 33; $0.qf_reset = quotaNowSeconds + 333; $0.qf_stale = false
            $0.q_updated = fresh - 300
        }
        let peerUsage = try usage {
            $0.q7 = 77; $0.q7_reset = quotaNowSeconds + 7777
            $0.q_updated = fresh
        }
        let merged = SyncManager.merge(local: local, peers: [peer("cloud", peerUsage)], now: quotaNow)
        let c = merged.claude
        try expect(c.q7 == 77 && c.q7_reset == quotaNowSeconds + 7777 && c.q_updated == fresh,
                   "peer quota group was not adopted")
        try expect(c.q5 == nil && c.q5_reset == nil && c.qf == nil && c.qf_reset == nil,
                   "local-only q5/qf fields were mixed into the adopted peer group: "
                       + "q5=\(String(describing: c.q5)) qf=\(String(describing: c.qf))")
        try expect(c.q5_stale == false && c.qf_stale == false,
                   "adopted group kept stale flags for windows it no longer has")
    }

    private static func testPeerClaudeQuotaTieBreakAndMultiplePeers() throws {
        let t = quotaNowSeconds - 60

        // q_updated 相同：本机已过期（reset 已过）、peer 没过期，才采用 peer。
        let staleLocal = try usage {
            $0.q5 = 10; $0.q5_reset = quotaNowSeconds - 10; $0.q5_stale = true; $0.q_updated = t
        }
        let freshPeer = try usage {
            $0.q5 = 55; $0.q5_reset = quotaNowSeconds + 3600; $0.q_updated = t
        }
        let swapped = SyncManager.merge(local: staleLocal, peers: [peer("cloud", freshPeer)], now: quotaNow)
        try expect(swapped.claude.q5 == 55, "tie with a stale local quota did not adopt the fresh peer")

        // q_updated 相同：本机没过期，不换。
        let freshLocal = try usage {
            $0.q5 = 10; $0.q5_reset = quotaNowSeconds + 3600; $0.q5_stale = false; $0.q_updated = t
        }
        let kept = SyncManager.merge(local: freshLocal, peers: [peer("cloud", freshPeer)], now: quotaNow)
        try expect(kept.claude.q5 == 10, "tie with a fresh local quota was replaced by the peer")

        // q_updated 相同：peer 自己已过期（reset 已过），也不换。
        let stalePeer = try usage {
            $0.q5 = 99; $0.q5_reset = quotaNowSeconds - 10; $0.q_updated = t
        }
        let keptAgain = SyncManager.merge(local: staleLocal, peers: [peer("cloud", stalePeer)], now: quotaNow)
        try expect(keptAgain.claude.q5 == 10, "tie with a stale peer replaced the local quota")

        // 多个 peer：谁最新用谁，和顺序无关。
        let oldest = try usage { $0.q5 = 1; $0.q_updated = t - 200 }
        let newest = try usage { $0.q5 = 2; $0.q_updated = t }
        let middle = try usage { $0.q5 = 3; $0.q_updated = t - 100 }
        let none = try usage { _ in }
        let forward = SyncManager.merge(local: none, peers: [peer("a", oldest), peer("b", newest), peer("c", middle)],
                                        now: quotaNow)
        let backward = SyncManager.merge(local: none, peers: [peer("c", middle), peer("b", newest), peer("a", oldest)],
                                         now: quotaNow)
        try expect(forward.claude.q5 == 2 && backward.claude.q5 == 2,
                   "multiple peers did not resolve to the newest quota: "
                       + "\(String(describing: forward.claude.q5)) / \(String(describing: backward.claude.q5))")
    }

    private static func testClaudeWebToolCountsMergeWithOldSnapshot() throws {
        let oldJSON = #"{"name":"Haiku 5.5","in":10,"out":2,"cr":0,"cw":0,"cost":0.01,"pin":0.1,"pout":0.5}"#
        let old = try JSONDecoder().decode(ClaudeModelStat.self, from: Data(oldJSON.utf8))
        try expect(old.web_searches == nil && old.web_fetches == nil, "old model snapshot should decode without counts")
        let local = try usage { $0.ranges.today.models = [old] }

        var searchModel = old
        searchModel.web_searches = 2
        let searchPeer = try usage { $0.ranges.today.models = [searchModel] }

        var bothModel = old
        bothModel.web_searches = 4
        bothModel.web_fetches = 1
        let bothPeer = try usage { $0.ranges.today.models = [bothModel] }

        let merged = SyncManager.merge(local: local, peers: [peer("search", searchPeer), peer("both", bothPeer)],
                                       now: quotaNow).claude.ranges.today.models
        try expect(merged.count == 1 && merged.first?.web_searches == 6 && merged.first?.web_fetches == 1,
                   "merge should retain both tool counts in a single model row")
    }

    private static func testDeviceScopeMigrationAndFallback() throws {
        let suite = "meterly-device-scope-test-\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw CheckError.failed("could not create isolated preferences")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(false, forKey: "showAllDevices")
        try expect(DeviceScope.load(from: defaults) == .local, "legacy local choice should migrate")
        try expect(defaults.string(forKey: DeviceScope.defaultsKey) == "local", "migration should persist")

        let peer = DeviceScope.peer("home:mac")
        defaults.set(peer.preference, forKey: DeviceScope.defaultsKey)
        try expect(DeviceScope.load(from: defaults) == peer, "new peer choice should take precedence")
        try expect(peer.effective(syncEnabled: true, peerIDs: ["home:mac"]) == peer, "synced peer should be selectable")
        try expect(peer.effective(syncEnabled: true, peerIDs: ["other"]) == .all, "missing peer should fall back to all")
        try expect(peer.effective(syncEnabled: false, peerIDs: ["home:mac"]) == .all, "sync disabled should fall back to all")
        try expect(DeviceScope.local.effective(syncEnabled: true, peerIDs: []) == .all, "no peers should fall back to all")
        try expect(DeviceScope.all.showsAccountQuotas && !DeviceScope.local.showsAccountQuotas && !peer.showsAccountQuotas,
                   "only the all-device scope should show account quotas")
        try expect(DeviceStatus(lastSync: quotaNow.addingTimeInterval(-3599), now: quotaNow) == .online &&
                   DeviceStatus(lastSync: quotaNow.addingTimeInterval(-3600), now: quotaNow) == .lagging &&
                   DeviceStatus(lastSync: quotaNow.addingTimeInterval(-86400), now: quotaNow) == .offline,
                   "sync status thresholds should match the menu and settings")
    }

    private static func testPeerScopeAlignsRangesAndPreservesAccountQuotas() throws {
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: quotaNow)!
        let bounds = SyncManager.currentRangeBounds(now: yesterday)
        var snapshot = try usage(input: 100) {
            $0.q5 = 45
            $0.ranges.year.in = 200
            $0.ranges.all = nil
        }
        snapshot.codex.ranges.today.in = 300
        var reserve = snapshot.codex.ranges
        reserve.today.in = 400
        reserve.all?.in = 500
        snapshot.codex.reserveRanges = reserve
        snapshot.gemini.ranges.today.in = 30
        snapshot.pi.ranges.today.in = 40
        snapshot.zcode.ranges.today.in = 50
        snapshot.deepseekHarness.ranges.today.in = 60
        snapshot.opencode.ranges.today.in = 70

        let peer = PeerDevice(deviceId: "home", lastSync: yesterday, usage: snapshot,
                              rangeBounds: Dictionary(uniqueKeysWithValues: bounds.map { ($0.key.rawValue, $0.value) }))
        let scoped = SyncManager.alignedUsage(for: peer, now: quotaNow)
        try expect(scoped.claude.ranges.today.in == 0 && scoped.claude.ranges.yesterday.in == 100,
                   "yesterday's snapshot must populate yesterday")
        try expect(scoped.claude.ranges.get(.all).in == 200, "legacy lifetime fallback should be counted once")
        try expect(scoped.codex.ranges.yesterday.in == 300 && scoped.codex.reserveRanges?.yesterday.in == 400 &&
                   scoped.codex.reserveRanges?.today.in == 0 && scoped.codex.reserveRanges?.all?.in == 500,
                   "Codex usage and Reserve should both follow the calendar")
        try expect(scoped.gemini.ranges.yesterday.in == 30 && scoped.pi.ranges.yesterday.in == 40 &&
                   scoped.zcode.ranges.yesterday.in == 50 && scoped.deepseekHarness.ranges.yesterday.in == 60 &&
                   scoped.opencode.ranges.yesterday.in == 70, "all tools should follow the calendar")

        var local = try usage(input: 700) {
            $0.q5 = 9
            $0.q_updated = quotaNowSeconds
        }
        local.codex.pw = 20
        local.antigravity.available = true
        let merged = SyncManager.merge(local: local, peers: [peer], now: quotaNow)
        try expect(merged.codex.reserveRanges?.today.in == 0 && merged.codex.reserveRanges?.yesterday.in == 400,
                   "peer Reserve must align even when the Mac has no Reserve")
        let displayed = merged.replacingRanges(with: scoped)
        try expect(displayed.claude.q5 == 9 && displayed.codex.pw == 20 && displayed.antigravity.available,
                   "scope must preserve merged account quotas")
        try expect(displayed.claude.ranges.today.in == 0 && merged.claude.ranges.today.in == 700,
                   "changing scope should not mutate the consolidated usage")
    }

    private static func peer(_ id: String, _ usage: Usage) -> PeerDevice {
        let bounds = SyncManager.currentRangeBounds(now: quotaNow)
            .reduce(into: [String: RangeBoundary]()) { out, item in out[item.key.rawValue] = item.value }
        return PeerDevice(deviceId: id, lastSync: quotaNow, usage: usage, dashboard: nil, rangeBounds: bounds)
    }

    private static func usage(input: Int = 0, claude edit: (inout ClaudeStat) -> Void) throws -> Usage {
        var value = try JSONDecoder().decode(Usage.self, from: Data(usageFixtureJSON(claudeInput: input).utf8))
        edit(&value.claude)
        return value
    }

    /// 只含 Usage 必填的 7 个工具，所有区间为零；Claude 的 today.in 可调，用来确认 token 仍在合并。
    private static func usageFixtureJSON(claudeInput: Int) -> String {
        func ranges(_ zero: String, today: String? = nil) -> String {
            let keys = ["today", "yesterday", "week", "last_week", "month", "year", "all"]
            let body = keys.map { "\"\($0)\": \($0 == "today" ? (today ?? zero) : zero)" }
            return "{" + body.joined(separator: ", ") + "}"
        }
        let claudeZero = #"{"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []}"#
        let claudeToday = #"{"hit": 0, "in": \#(claudeInput), "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []}"#
        let codexZero = #"{"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}"#
        let geminiZero = #"{"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []}"#
        let grokZero = #"{"tokens": 0, "sessions": 0}"#
        let hermesZero = #"{"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}"#
        let openclawZero = #"{"tasks": 0, "completed": 0, "failed": 0, "models": []}"#
        let tokenZero = hermesZero
        return """
        {
          "claude": {"ranges": \(ranges(claudeZero, today: claudeToday)), "session_name": "", "session_total": 0},
          "codex": {"ranges": \(ranges(codexZero))},
          "gemini": {"ranges": \(ranges(geminiZero))},
          "grok": {"ranges": \(ranges(grokZero))},
          "hermes": {"ranges": \(ranges(hermesZero))},
          "openclaw": {"ranges": \(ranges(openclawZero))},
          "opencode": {"ranges": \(ranges(tokenZero))}
        }
        """
    }

    private static func testServerStatusAndIntervalMapping() throws {
        try expect(SyncManager.supportedSyncIntervals == [1, 5, 15], "supported sync intervals")
        for value in [nil, 30, 60, 120] {
            try expect(SyncManager.normalizedSyncInterval(value) == 5, "expected 5-minute default")
        }
        let mappings: [(Int32, SyncResult.Status)] = [
            (0, .success), (20, .configuration), (21, .authentication), (22, .network),
            (23, .server), (24, .busy), (25, .snapshot), (1, .launchFailed),
        ]
        for (code, expected) in mappings {
            let result = SyncManager.result(exitCode: code, timedOut: false, output: "result")
            try expect(result.status == expected, "unexpected mapping for exit code \(code)")
        }
        try expect(SyncManager.result(exitCode: 15, timedOut: true, output: "").status == .network,
                   "timeout should surface as a network failure")
    }

    private static func testSaveConfigRejectsDeviceIdentityChangeInIsolatedHome() throws {
        let root = try makeRoot()
        let home = root.appendingPathComponent("isolated-home", isDirectory: true)
        let configDirectory = home.appendingPathComponent(".tokei", isDirectory: true)
        try FileManager.default.createDirectory(
            at: configDirectory,
            withIntermediateDirectories: true
        )
        let configURL = configDirectory.appendingPathComponent("config.json")
        let original = """
        {
          "auto_sync" : true,
          "device_id" : "stable-device",
          "preserved_key" : "preserved-value",
          "sync_dir" : "/tmp/stable-sync",
          "sync_interval" : 60
        }
        """
        let originalData = Data(original.utf8)
        try originalData.write(to: configURL)

        let executable = URL(
            fileURLWithPath: CommandLine.arguments[0],
            relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        ).standardizedFileURL
        let child = try runUnchecked(
            executable.path,
            ["--isolated-config-identity-check", home.path],
            at: root,
            environmentOverrides: [
                "CFFIXED_USER_HOME": home.path,
                "HOME": home.path,
            ]
        )
        try expect(child.status == 0,
                   "isolated config identity child failed with status \(child.status): \(child.output)")
        let after = try Data(contentsOf: configURL)
        try expect(after == originalData,
                   "rejected device identity change modified config bytes on disk")
    }

    private static func runIsolatedConfigIdentityCheck(expectedHome: URL) throws {
        let expectedConfig = expectedHome
            .appendingPathComponent(".tokei", isDirectory: true)
            .appendingPathComponent("config.json")
            .standardizedFileURL
        try expect(SyncManager.configPath.standardizedFileURL == expectedConfig,
                   "Foundation did not isolate SyncManager.configPath: \(SyncManager.configPath.path)")
        let manager = SyncManager()
        guard let original = manager.config else {
            throw CheckError.failed("isolated manager did not load the valid config")
        }
        try expect(original.device_id == "stable-device",
                   "isolated manager loaded the wrong device identity")
        let saved = manager.saveConfig(SyncConfig(
            device_id: "changed-device",
            sync_dir: "/tmp/changed-sync",
            auto_sync: false,
            sync_interval: 120
        ))
        try expect(!saved, "saveConfig accepted a device identity change")
        try expect(manager.config?.device_id == "stable-device",
                   "rejected identity change modified manager.config")
        let diskConfig = SyncManager.loadConfig()
        try expect(diskConfig?.device_id == "stable-device",
                   "rejected identity change modified the disk config")
        print("isolated config identity check passed")
    }

    private static func testPeerLoaderReportsBadFilesIndependently() throws {
        let root = try makeRoot()
        try Data("not-json".utf8).write(to: root.appendingPathComponent("bad.json"))
        try Data("{\"claude\":{}}".utf8).write(to: root.appendingPathComponent("missing-ts.json"))
        let report = SyncManager.loadPeers(config: SyncConfig(device_id: "local", sync_dir: root.path))

        try expect(report.peers.isEmpty, "invalid peer files should not decode")
        try expect(report.issues.map(\.stage) == [.json, .timestamp],
                   "peer issue stages were not deterministic: \(report.issues.map(\.stage))")
        try expect(report.issues.map(\.file) == ["bad.json", "missing-ts.json"],
                   "peer issue files were not deterministic: \(report.issues.map(\.file))")
    }

    private static func testTokenUsageQuotaBackwardCompatibility() throws {
        // Legacy payload without opencode.quota still decodes cleanly with nil quota.
        let legacy = try Usage.decode(from: Data(usageFixtureJSON(claudeInput: 0).utf8))
        try expect(legacy.opencode.quota == nil, "legacy Usage without opencode.quota should decode nil")

        // Payload with opencode.quota decodes and survives replacingRanges(with:).
        let withQuotaJSON = usageFixtureJSON(claudeInput: 0).replacingOccurrences(
            of: #""opencode": {"ranges":"#,
            with: #""opencode": {"quota": {"available": true, "plan": "Go", "windows": [{"id": "5h", "title": "5h", "used_pct": 42}]}, "ranges":"#
        )
        let withQuota = try Usage.decode(from: Data(withQuotaJSON.utf8))
        try expect(withQuota.opencode.quota?.available == true, "opencode.quota should decode when present")
        try expect(withQuota.opencode.quota?.plan == "Go", "opencode.quota plan should decode")
        try expect(withQuota.opencode.quota?.windows.first?.used_pct == 42, "opencode.quota window should decode")

        let scoped = withQuota.replacingRanges(with: legacy)
        try expect(scoped.opencode.quota?.plan == "Go", "replacingRanges should preserve account-level opencode.quota")
    }

    private static func runUnchecked(
        _ executable: String,
        _ arguments: [String],
        at directory: URL,
        environmentOverrides: [String: String] = [:]
    ) throws -> CommandResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in environmentOverrides {
            environment[key] = value
        }
        process.environment = environment
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let result = CommandResult(
            status: process.terminationStatus,
            output: String(data: data, encoding: .utf8) ?? ""
        )
        return result
    }

    private static func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-sync-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        return root
    }

    private static func expect(_ condition: @autoclosure () -> Bool,
                               _ message: String) throws {
        if !condition() { throw CheckError.failed(message) }
    }
}
