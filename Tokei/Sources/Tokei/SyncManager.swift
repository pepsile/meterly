import Foundation
import Darwin
import Security

struct SyncConfig: Codable, Equatable {
    var device_id: String
    var sync_dir: String
    var auto_sync: Bool?
    var sync_interval: Int?
    var sync_url: String? = nil
}

struct SyncResult {
    enum Status: Int32 {
        case success = 0
        case configuration = 20
        case authentication = 21
        case network = 22
        case server = 23
        case busy = 24
        case snapshot = 25
        case launchFailed
    }

    let status: Status
    let output: String

    var succeeded: Bool { status == .success }
}

struct PeerDevice: Identifiable {
    var id: String { deviceId }
    var deviceId: String
    var lastSync: Date
    var usage: Usage
    var dashboard: PeerDashboardSnapshot?
    var rangeBounds: [String: RangeBoundary]
    var platform: String? = nil
}

struct PeerDashboardSnapshot: Codable {
    var daily: [DailyCost] = []
    var wrapped: [String: WrappedData] = [:]
}

struct RangeBoundary: Codable, Equatable {
    var start: String?
    var end: String?
}

enum PeerLoadStage: String {
    case configuration = "配置" // l10n-ignore
    case read = "读取" // l10n-ignore
    case json = "JSON"
    case timestamp = "时间戳" // l10n-ignore
    case usage = "用量结构" // l10n-ignore
    case dashboard = "面板数据" // l10n-ignore
    case rangeBounds = "时间范围" // l10n-ignore
}

struct PeerLoadIssue: Identifiable {
    var id: String { "\(file)|\(stage.rawValue)|\(detail)" }
    var file: String
    var stage: PeerLoadStage
    var detail: String

    var summary: String { L("%@：%@失败，%@", file, L(stage.rawValue), detail) }
}

struct PeerLoadReport {
    var peers: [PeerDevice]
    var issues: [PeerLoadIssue]
}

final class SyncManager {
    static let supportedSyncIntervals = [1, 5, 15]
    static let defaultSyncInterval = 5
    static let configPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".tokei/config.json")
    private static let configLockPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".tokei/config.lock")
    static let syncDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".tokei/sync").path

    var config: SyncConfig?

    init() { config = Self.loadConfig() }

    static func normalizedSyncInterval(_ value: Int?) -> Int {
        guard let value, supportedSyncIntervals.contains(value) else {
            return defaultSyncInterval
        }
        return value
    }

    static func resolvedSyncDir(_ cfg: SyncConfig) -> String {
        let raw = cfg.sync_dir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return Self.syncDir }
        return (raw as NSString).expandingTildeInPath
    }

    // MARK: - Config

    static func normalizedDeviceID(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func loadConfig() -> SyncConfig? {
        guard let data = try? Data(contentsOf: configPath) else { return nil }
        guard var cfg = try? JSONDecoder().decode(SyncConfig.self, from: data) else { return nil }
        cfg.device_id = normalizedDeviceID(cfg.device_id)
        return cfg
    }

    private static func withConfigLock<T>(_ body: () throws -> T) -> T? {
        let directory = configPath.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        } catch {
            return nil
        }
        let descriptor = Darwin.open(
            configLockPath.path,
            O_CREAT | O_RDWR,
            mode_t(0o600)
        )
        guard descriptor >= 0 else { return nil }
        defer { Darwin.close(descriptor) }
        _ = Darwin.fchmod(descriptor, mode_t(0o600))
        guard Darwin.lockf(descriptor, F_LOCK, 0) == 0 else { return nil }
        defer { _ = Darwin.lockf(descriptor, F_ULOCK, 0) }
        return try? body()
    }

    private static func writeConfigDictionary(_ dictionary: [String: Any]) throws {
        let data = try JSONSerialization.data(
            withJSONObject: dictionary,
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: configPath, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: configPath.path
        )
    }

    @discardableResult
    func saveConfig(_ cfg: SyncConfig) -> Bool {
        var normalized = cfg
        normalized.device_id = Self.normalizedDeviceID(cfg.device_id)
        guard Self.validDeviceID(normalized.device_id) != nil else {
            return false
        }
        let memoryDeviceID = config.flatMap {
            Self.validDeviceID(Self.normalizedDeviceID($0.device_id))
        }
        let saved: SyncConfig? = Self.withConfigLock {
            // 锁内重读磁盘，保证多个 Tokei 进程无法覆盖已经绑定的合法设备标识。
            var dictionary: [String: Any] = [:]
            if let data = try? Data(contentsOf: Self.configPath),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                dictionary = object
            }
            let diskDeviceID = (dictionary["device_id"] as? String).flatMap {
                Self.validDeviceID(Self.normalizedDeviceID($0))
            }
            if let stableDeviceID = diskDeviceID ?? memoryDeviceID,
               normalized.device_id != stableDeviceID {
                throw CocoaError(.fileWriteNoPermission)
            }
            dictionary["device_id"] = normalized.device_id
            dictionary["sync_dir"] = normalized.sync_dir
            dictionary["sync_url"] = normalized.sync_url
            if let value = normalized.auto_sync {
                dictionary["auto_sync"] = value
            } else {
                dictionary.removeValue(forKey: "auto_sync")
            }
            if let value = normalized.sync_interval {
                dictionary["sync_interval"] = value
            } else {
                dictionary.removeValue(forKey: "sync_interval")
            }
            try Self.writeConfigDictionary(dictionary)
            return normalized
        }
        guard let saved else { return false }
        config = saved
        return true
    }

    @discardableResult
    static func setAntigravityQuotaEnabled(_ enabled: Bool) -> Bool {
        setConfigValue(enabled, forKey: "antigravity_quota_enabled")
    }
    private static func setConfigValue(_ value: Any?, forKey key: String) -> Bool {
        withConfigLock {
            var dictionary: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: configPath.path) {
                let data = try Data(contentsOf: configPath)
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                dictionary = object
            }
            if let value {
                dictionary[key] = value
            } else {
                dictionary.removeValue(forKey: key)
            }
            try writeConfigDictionary(dictionary)
            return true
        } ?? false
    }

    // MARK: - Read peers

    func loadPeers() -> PeerLoadReport {
        Self.loadPeers(config: config)
    }

    static func loadPeers(config: SyncConfig?) -> PeerLoadReport {
        guard let cfg = config else {
            return PeerLoadReport(
                peers: [],
                issues: [PeerLoadIssue(
                    file: Self.configPath.path,
                    stage: .configuration,
                    detail: L("同步配置缺失或无法解析")
                )]
            )
        }
        let dir = Self.resolvedSyncDir(cfg)
        guard FileManager.default.fileExists(atPath: dir) else {
            return PeerLoadReport(
                peers: [],
                issues: [PeerLoadIssue(file: dir, stage: .read, detail: L("同步目录不存在"))]
            )
        }
        var peers: [PeerDevice] = []
        var issues: [PeerLoadIssue] = []
        let fm = FileManager.default
        let files: [String]
        do {
            files = try fm.contentsOfDirectory(atPath: dir).sorted()
        } catch {
            return PeerLoadReport(
                peers: [],
                issues: [PeerLoadIssue(file: dir, stage: .read, detail: error.localizedDescription)]
            )
        }
        for file in files where file.hasSuffix(".json") {
            let deviceId = String(file.dropLast(5)) // remove .json
            if deviceId.caseInsensitiveCompare(Self.normalizedDeviceID(cfg.device_id)) == .orderedSame {
                continue
            }
            let path = (dir as NSString).appendingPathComponent(file)
            let data: Data
            do {
                data = try Data(contentsOf: URL(fileURLWithPath: path))
            } catch {
                issues.append(PeerLoadIssue(file: file, stage: .read, detail: error.localizedDescription))
                continue
            }
            let raw: [String: Any]
            do {
                guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    issues.append(PeerLoadIssue(file: file, stage: .json, detail: L("顶层不是对象")))
                    continue
                }
                raw = value
            } catch {
                issues.append(PeerLoadIssue(file: file, stage: .json, detail: error.localizedDescription))
                continue
            }
            guard let ts = raw["_ts"] as? Int else {
                issues.append(PeerLoadIssue(file: file, stage: .timestamp, detail: L("缺少 _ts")))
                continue
            }
            var cleaned = raw
            Usage.cleanSnapshot(&cleaned)
            let usage: Usage
            do {
                let cleanData = try JSONSerialization.data(withJSONObject: cleaned)
                usage = try Usage.decode(from: cleanData)
            } catch {
                issues.append(PeerLoadIssue(file: file, stage: .usage, detail: error.localizedDescription))
                continue
            }
            var dashboard: PeerDashboardSnapshot?
            if let rawDashboard = raw["_dashboard"] {
                do {
                    guard JSONSerialization.isValidJSONObject(rawDashboard) else {
                        throw NSError(domain: "TokeiPeer", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: L("不是有效 JSON 对象")])
                    }
                    let dashboardData = try JSONSerialization.data(withJSONObject: rawDashboard)
                    dashboard = try JSONDecoder().decode(PeerDashboardSnapshot.self, from: dashboardData)
                } catch {
                    issues.append(PeerLoadIssue(file: file, stage: .dashboard,
                                                detail: error.localizedDescription))
                }
            }
            var rangeBounds: [String: RangeBoundary] = [:]
            if let rawBounds = raw["_range_bounds"] {
                do {
                    guard JSONSerialization.isValidJSONObject(rawBounds) else {
                        throw NSError(domain: "TokeiPeer", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: L("不是有效 JSON 对象")])
                    }
                    let boundsData = try JSONSerialization.data(withJSONObject: rawBounds)
                    rangeBounds = try JSONDecoder().decode([String: RangeBoundary].self, from: boundsData)
                } catch {
                    issues.append(PeerLoadIssue(file: file, stage: .rangeBounds,
                                                detail: error.localizedDescription))
                }
            }
            if rangeBounds.isEmpty {
                rangeBounds = Self.currentRangeBounds(now: Date(timeIntervalSince1970: TimeInterval(ts)))
                    .reduce(into: [String: RangeBoundary]()) { out, item in
                        out[item.key.rawValue] = item.value
                    }
            }
            peers.append(PeerDevice(
                deviceId: deviceId,
                lastSync: Date(timeIntervalSince1970: TimeInterval(ts)),
                usage: usage,
                dashboard: dashboard,
                rangeBounds: rangeBounds,
                platform: raw["_platform"] as? String
            ))
        }
        return PeerLoadReport(peers: peers, issues: issues)
    }

    // MARK: - Merge

    static func merge(local: Usage, peers: [PeerDevice], now: Date = Date()) -> Usage {
        var u = local
        for peer in peers {
            let pairs = rangePairs(for: peer, now: now)
            mergeRanges(&u.claude.ranges, peer.usage.claude.ranges, pairs)
            // Claude 额度只在登录了 Claude 的那台机器上读得到，token 合并之后再决定采用谁的。
            let peerClaude = refreshingClaudeQuotaStaleness(peer.usage.claude, now: now)
            if shouldReplaceClaudeQuota(current: u.claude, candidate: peerClaude) {
                adoptClaudeQuota(&u.claude, from: peerClaude)
            }
            mergeRanges(&u.codex.ranges, peer.usage.codex.ranges, pairs)
            if let peerReserve = peer.usage.codex.reserveRanges {
                var merged = u.codex.reserveRanges ?? emptyReserveRanges(peerReserve)
                mergeRanges(&merged, peerReserve, pairs)
                u.codex.reserveRanges = merged
            }
            mergeRanges(&u.gemini.ranges, peer.usage.gemini.ranges, pairs)
            mergeRanges(&u.zcode.ranges, peer.usage.zcode.ranges, pairs)
            mergeRanges(&u.pi.ranges, peer.usage.pi.ranges, pairs)
            mergeRanges(&u.deepseekHarness.ranges, peer.usage.deepseekHarness.ranges, pairs)
            mergeRanges(&u.opencode.ranges, peer.usage.opencode.ranges, pairs)
        }
        return u
    }

    static func alignedUsage(for peer: PeerDevice, now: Date = Date()) -> Usage {
        var base = peer.usage
        // Clearing every bucket keeps old snapshots from leaking into today's totals.
        for key in RangeKey.allCases {
            base.claude.ranges.set(key, ClaudeRange(hit: 0, in: 0, out: 0, cr: 0, cw: 0, cost: 0))
            base.codex.ranges.set(key, CodexRange())
            base.gemini.ranges.set(key, GeminiRange(hit: 0, in: 0, out: 0, cached: 0, thoughts: 0, cost: 0))
            base.zcode.ranges.set(key, TokenUsageRange())
            base.pi.ranges.set(key, TokenUsageRange())
            base.deepseekHarness.ranges.set(key, TokenUsageRange())
            base.opencode.ranges.set(key, TokenUsageRange())
        }
        base.codex.reserveRanges = nil
        return merge(local: base, peers: [peer], now: now)
    }

    private static func emptyReserveRanges(_ source: CodexRanges) -> CodexRanges {
        var ranges = source
        for key in RangeKey.allCases { ranges.set(key, CodexRange()) }
        return ranges
    }

    /// Claude 额度 10 个字段是一组，只能整组取自同一个来源。
    private static func claudeQuotaHasData(_ claude: ClaudeStat) -> Bool {
        claude.q5 != nil || claude.q7 != nil || claude.qf != nil
    }

    private static func claudeQuotaIsStale(_ claude: ClaudeStat) -> Bool {
        claude.q5_stale == true || claude.q7_stale == true || claude.qf_stale == true
    }

    private static func shouldReplaceClaudeQuota(
        current: ClaudeStat,
        candidate: ClaudeStat
    ) -> Bool {
        guard claudeQuotaHasData(candidate) else { return false }
        guard claudeQuotaHasData(current) else { return true }

        let currentUpdated = current.q_updated ?? 0
        let candidateUpdated = candidate.q_updated ?? 0
        if candidateUpdated == currentUpdated {
            return claudeQuotaIsStale(current) && !claudeQuotaIsStale(candidate)
        }
        return candidateUpdated > currentUpdated
    }

    private static func adoptClaudeQuota(_ dst: inout ClaudeStat, from src: ClaudeStat) {
        dst.q5 = src.q5; dst.q5_reset = src.q5_reset; dst.q5_stale = src.q5_stale
        dst.q7 = src.q7; dst.q7_reset = src.q7_reset; dst.q7_stale = src.q7_stale
        dst.qf = src.qf; dst.qf_reset = src.qf_reset; dst.qf_stale = src.qf_stale
        dst.q_updated = src.q_updated
    }

    /// 与 usage.30s.py 的 `_CLAUDE_QUOTA_STALE_TTL` 保持一致。
    static let claudeQuotaStaleTTL: TimeInterval = 1800

    /// 同 usage.30s.py 的 `_claude_quota_with_freshness`：peer 快照里的过期标记是写入时算的，
    /// 快照可能是几小时前写的，所以按「现在」重算。
    /// 有值的窗口，数据超过 30 分钟、时间戳缺失或超前（时钟漂移）、或重置时刻已过，都算过期。
    static func refreshingClaudeQuotaStaleness(_ claude: ClaudeStat, now: Date) -> ClaudeStat {
        var out = claude
        let nowSeconds = Int(now.timeIntervalSince1970)
        let updated = claude.q_updated ?? 0
        let age = nowSeconds - updated
        let sourceStale = updated <= 0 || Double(age) > claudeQuotaStaleTTL || age < -300
        func stale(_ value: Double?, _ reset: Int?) -> Bool {
            value != nil && (sourceStale || (reset.map { $0 <= nowSeconds } ?? false))
        }
        out.q5_stale = stale(claude.q5, claude.q5_reset)
        out.q7_stale = stale(claude.q7, claude.q7_reset)
        out.qf_stale = stale(claude.qf, claude.qf_reset)
        return out
    }

    private static func rangePairs(for peer: PeerDevice, now: Date = Date()) -> [(src: RangeKey, dst: RangeKey)] {
        let local = currentRangeBounds(now: now)
        // Merge lifetime first so a peer's year can't contribute twice through the legacy fallback.
        var pairs: [(src: RangeKey, dst: RangeKey)] = [(.all, .all)]
        for src in RangeKey.allCases where src != .all {
            guard let peerBoundary = peer.rangeBounds[src.rawValue] else { continue }
            if let dst = RangeKey.allCases.first(where: { local[$0] == peerBoundary }) {
                pairs.append((src, dst))
            }
        }
        return pairs
    }

    static func currentRangeBounds(now: Date = Date()) -> [RangeKey: RangeBoundary] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let yesterday = cal.date(byAdding: .day, value: -1, to: today) ?? today
        let localWeek = weekStart(for: today, calendar: cal)
        let localLastWeek = cal.date(byAdding: .day, value: -7, to: localWeek) ?? localWeek
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
        let nextMonth = cal.date(byAdding: DateComponents(month: 1), to: monthStart) ?? monthStart
        let yearStart = cal.date(from: cal.dateComponents([.year], from: today)) ?? today
        let nextYear = cal.date(byAdding: DateComponents(year: 1), to: yearStart) ?? yearStart

        return [
            .today: RangeBoundary(start: dayString(today), end: dayString(cal.date(byAdding: .day, value: 1, to: today) ?? today)),
            .yesterday: RangeBoundary(start: dayString(yesterday), end: dayString(today)),
            .week: RangeBoundary(start: dayString(localWeek), end: dayString(cal.date(byAdding: .day, value: 7, to: localWeek) ?? localWeek)),
            .lastWeek: RangeBoundary(start: dayString(localLastWeek), end: dayString(localWeek)),
            .month: RangeBoundary(start: dayString(monthStart), end: dayString(nextMonth)),
            .year: RangeBoundary(start: dayString(yearStart), end: dayString(nextYear)),
            .all: RangeBoundary(start: nil, end: nil),
        ]
    }

    private static func weekStart(for date: Date, calendar cal: Calendar) -> Date {
        let weekday = cal.component(.weekday, from: date)
        let daysFromMonday = (weekday + 5) % 7
        return cal.date(byAdding: .day, value: -daysFromMonday, to: date) ?? date
    }

    private static func dayString(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar.current
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    private static func mergeRanges(_ dst: inout ClaudeRanges, _ src: ClaudeRanges, _ pairs: [(src: RangeKey, dst: RangeKey)]) {
        for pair in pairs {
            var d = dst.get(pair.dst), s = src.get(pair.src)
            d.in += s.in; d.out += s.out; d.cr += s.cr; d.cw += s.cw
            d.cost += s.cost; d.sessions += s.sessions
            d.hit = hitRate(cached: d.cr, input: d.in, cacheWrite: d.cw)
            mergeClaudeModels(&d.models, s.models)
            d.perf = PerfStat.merged(d.perf, s.perf)
            dst.set(pair.dst, d)
        }
    }

    private static func mergeRanges(_ dst: inout CodexRanges, _ src: CodexRanges, _ pairs: [(src: RangeKey, dst: RangeKey)]) {
        for pair in pairs {
            var d = dst.get(pair.dst), s = src.get(pair.src)
            d.in += s.in; d.out += s.out; d.cached += s.cached
            d.reason += s.reason; d.cost += s.cost; d.sessions += s.sessions
            d.hit = hitRate(cached: d.cached, input: d.in)
            mergeTokenModels(&d.models, s.models, codex: true)
            d.perf = PerfStat.merged(d.perf, s.perf)
            dst.set(pair.dst, d)
        }
    }

    private static func mergeRanges(_ dst: inout GeminiRanges, _ src: GeminiRanges, _ pairs: [(src: RangeKey, dst: RangeKey)]) {
        for pair in pairs {
            var d = dst.get(pair.dst), s = src.get(pair.src)
            d.in += s.in; d.out += s.out; d.cached += s.cached
            d.thoughts += s.thoughts; d.cost += s.cost; d.sessions += s.sessions
            d.hit = hitRate(cached: d.cached, input: d.in)
            mergeGeminiModels(&d.models, s.models)
            d.perf = PerfStat.merged(d.perf, s.perf)
            dst.set(pair.dst, d)
        }
    }

    private static func mergeRanges(_ dst: inout TokenUsageRanges, _ src: TokenUsageRanges, _ pairs: [(src: RangeKey, dst: RangeKey)]) {
        for pair in pairs {
            var d = dst.get(pair.dst), s = src.get(pair.src)
            d.in += s.in; d.out += s.out; d.cr += s.cr; d.cw += s.cw
            d.reason += s.reason; d.cost += s.cost; d.credits += s.credits; d.sessions += s.sessions
            d.cost_cny = (d.cost_cny ?? 0) + (s.cost_cny ?? 0)
            d.hit = hitRate(cached: d.cr, input: d.in, cacheWrite: d.cw)
            mergeTokenModels(&d.models, s.models)
            d.perf = PerfStat.merged(d.perf, s.perf)
            dst.set(pair.dst, d)
        }
    }

    private static func hitRate(cached: Int, input: Int, cacheWrite: Int = 0) -> Double {
        let denom = cached + input + cacheWrite
        return denom > 0 ? Double(cached) / Double(denom) * 100 : 0
    }

    private static func mergeClaudeModels(_ dst: inout [ClaudeModelStat], _ src: [ClaudeModelStat]) {
        for m in src {
            if let idx = dst.firstIndex(where: { $0.name == m.name }) {
                dst[idx].in += m.in
                dst[idx].out += m.out
                dst[idx].cr += m.cr
                dst[idx].cw += m.cw
                dst[idx].cost += m.cost
                if let searches = m.web_searches {
                    dst[idx].web_searches = (dst[idx].web_searches ?? 0) + searches
                }
                if let fetches = m.web_fetches {
                    dst[idx].web_fetches = (dst[idx].web_fetches ?? 0) + fetches
                }
            } else {
                dst.append(m)
            }
        }
        dst.sort { $0.cost > $1.cost }
    }

    private static func mergeGeminiModels(_ dst: inout [GeminiModelStat], _ src: [GeminiModelStat]) {
        for m in src {
            if let idx = dst.firstIndex(where: { $0.name == m.name }) {
                dst[idx].in += m.in
                dst[idx].out += m.out
                dst[idx].cached += m.cached
                dst[idx].thoughts += m.thoughts
                dst[idx].cost += m.cost
            } else {
                dst.append(m)
            }
        }
        dst.sort { $0.cost > $1.cost }
    }

    private static func mergeTokenModels(_ dst: inout [TokenModelStat], _ src: [TokenModelStat],
                                         codex: Bool = false) {
        // Codex peers without a matching price catalog send bare GPT IDs. Keep the full
        // version and variant, and never equate two provider-qualified IDs by display name.
        func mergeID(_ id: String?) -> String? {
            guard codex, let id else { return id }
            let lower = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower.hasPrefix("openai/gpt-") { return lower }
            if lower.hasPrefix("gpt-"), !lower.contains("/") { return "openai/" + lower }
            return id
        }
        for m in src {
            let index: Int?
            let modelId = mergeID(m.modelId)
            if let modelId {
                index = dst.firstIndex { mergeID($0.modelId) == modelId }
            } else {
                index = dst.firstIndex { $0.modelId == nil && $0.name == m.name }
            }
            if let idx = index {
                dst[idx].modelId = modelId
                if codex, dst[idx].tokens != nil || m.tokens != nil {
                    let existing = dst[idx]
                    dst[idx].tokens = (existing.tokens ?? (existing.in + existing.out + existing.cr + existing.cw))
                        + (m.tokens ?? (m.in + m.out + m.cr + m.cw))
                }
                dst[idx].in += m.in
                dst[idx].out += m.out
                dst[idx].cr += m.cr
                dst[idx].cw += m.cw
                dst[idx].reason += m.reason
                dst[idx].cost += m.cost
                dst[idx].credits += m.credits
                dst[idx].cost_cny = (dst[idx].cost_cny ?? 0) + (m.cost_cny ?? 0)
                // 本机这条没带单价（旧版采集器）而对端带了，就用对端的，免得合并后单价消失
                if dst[idx].pin == 0 && dst[idx].pout == 0 && (m.pin > 0 || m.pout > 0) {
                    dst[idx].pin = m.pin
                    dst[idx].pout = m.pout
                    dst[idx].pcr = m.pcr
                    dst[idx].pref = m.pref
                }
                if dst[idx].name == "未知" && m.name != "未知" { // l10n-ignore
                    dst[idx].name = m.name
                }
            } else {
                dst.append(m)
            }
        }
        dst.sort { $0.cost > $1.cost }
    }

    static func validDeviceID(_ value: String) -> String? {
        let trimmed = normalizedDeviceID(value)
        let stem = trimmed.split(separator: ".", omittingEmptySubsequences: false).first?
            .trimmingCharacters(in: .whitespaces).uppercased() ?? ""
        let reserved = Set(["CON", "PRN", "AUX", "NUL"] +
            ["COM", "LPT"].flatMap { prefix in "123456789¹²³".map { prefix + String($0) } })
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..", trimmed.unicodeScalars.count <= 128,
              trimmed.utf8.count <= 250, !reserved.contains(stem),
              trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: "<>:\"|?*")) == nil else {
            return nil
        }
        guard !trimmed.unicodeScalars.contains(where: {
            $0.value < 32 || $0.value == 47 || $0.value == 92 || $0.value == 127
        }) else {
            return nil
        }
        return trimmed
    }

    static func serverHost(_ value: String) -> String? {
        guard let url = URLComponents(string: value), let host = url.host?.lowercased(), !host.isEmpty,
              !value.contains(where: \.isWhitespace),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.allSatisfy({ $0 == "/" }),
              url.port.map({ (1...65535).contains($0) }) ?? true,
              url.scheme == "https" || (url.scheme == "http" &&
                ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)) else { return nil }
        return host
    }

    private static func tokenQuery(host: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: host,
            kSecAttrAccount as String: "meterly-sync",
        ]
    }

    /// Returns nil instead of prompting, so items this app cannot read silently
    /// (e.g. ones created with the security CLI) fall back to the collector's own lookup.
    static func readTokenSilently(host: String) -> String? {
        var query = tokenQuery(host: host)
        query[kSecReturnData as String] = true
        // kSecUseAuthenticationUIFail is ignored by the file-based login keychain;
        // only this switch stops an ACL/partition prompt from blocking the sync.
        var wasAllowed = DarwinBoolean(true)
        SecKeychainGetUserInteractionAllowed(&wasAllowed)
        SecKeychainSetUserInteractionAllowed(false)
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        SecKeychainSetUserInteractionAllowed(wasAllowed.boolValue)
        guard status == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { return nil }
        return token
    }

    static func hasSavedToken(host: String) -> Bool {
        SecItemCopyMatching(tokenQuery(host: host) as CFDictionary, nil) == errSecSuccess
    }

    static func saveToken(_ token: String, host: String) -> Bool {
        let query = tokenQuery(host: host)
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }

        // The collector reads this item through the system security executable.
        var app: SecTrustedApplication?
        var security: SecTrustedApplication?
        guard SecTrustedApplicationCreateFromPath(nil, &app) == errSecSuccess, let app,
              SecTrustedApplicationCreateFromPath("/usr/bin/security", &security) == errSecSuccess,
              let security else { return false }
        var access: SecAccess?
        guard SecAccessCreate("Meterly Sync" as CFString, [app, security] as CFArray, &access) == errSecSuccess,
              let access else { return false }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccess as String] = access
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func result(exitCode: Int32, timedOut: Bool, output: String) -> SyncResult {
        if timedOut {
            return SyncResult(status: .network, output: L("同步超时"))
        }
        guard let status = SyncResult.Status(rawValue: exitCode), status != .launchFailed else {
            return SyncResult(status: .launchFailed, output: L("无法运行同步采集器"))
        }
        return SyncResult(status: status, output: output)
    }
}
