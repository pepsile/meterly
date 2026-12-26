import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

@main
struct QuotaHistoryStoreCheck {
    static func main() throws {
        // 断言的是中文输出，不能随跑测试那台机器的系统语言变化。
        L10n.forcedLanguage = .zh
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-quota-history-\(UUID().uuidString)")
        let fileURL = directory.appendingPathComponent("quota_history.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let store = QuotaHistoryStore(fileURL: fileURL)
        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 82,
                claudeWeekRemaining: 61,
                claudeFableWeekRemaining: 17,
                codexWeekRemaining: 49,
                claudeModelTotals: ["claude-opus": 100],
                codexModelTotals: ["gpt-5": 200]
            ),
            at: base
        )
        try expect(store.points.count == 1, "first capture should create one point")
        try expect(store.points[0].claudeActivity.isEmpty, "first capture should establish a baseline")

        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 80.5,
                claudeWeekRemaining: 60.5,
                claudeFableWeekRemaining: 16.5,
                codexWeekRemaining: 48.5,
                claudeModelTotals: ["claude-opus": 130],
                codexModelTotals: ["gpt-5": 225]
            ),
            at: base.addingTimeInterval(30)
        )
        try expect(store.points.count == 1, "captures in one minute should merge")
        try expect(store.points[0].claudeFiveHourRemaining == 80.5, "same-minute quota should use latest value")
        try expect(store.points[0].claudeFableWeekRemaining == 16.5, "Fable quota should use latest value")
        try expect(store.points[0].claudeActivity == [
            QuotaModelActivity(model: "claude-opus", tokenDelta: 30),
        ], "same-minute model delta should be recorded")

        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 79,
                claudeWeekRemaining: 60,
                claudeFableWeekRemaining: 16,
                codexWeekRemaining: 48,
                claudeModelTotals: ["claude-opus": 150, "claude-sonnet": 10],
                codexModelTotals: ["gpt-5": 240]
            ),
            at: base.addingTimeInterval(65)
        )
        try expect(store.points.count == 2, "next minute should append a point")
        try expect(store.points[1].claudeActivity.map(\.model) == [
            "claude-opus", "claude-sonnet",
        ], "new and growing models should both be attributed")

        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 78,
                claudeWeekRemaining: 59,
                codexWeekRemaining: 47
            ),
            at: base.addingTimeInterval(125)
        )
        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 77,
                claudeWeekRemaining: 58,
                codexWeekRemaining: 46,
                claudeModelTotals: ["claude-opus": 170, "claude-sonnet": 10],
                codexModelTotals: ["gpt-5": 260]
            ),
            at: base.addingTimeInterval(185)
        )
        try expect(store.points.last?.claudeActivity == [
            QuotaModelActivity(model: "claude-opus", tokenDelta: 20),
        ], "a transient empty scan should not reset the activity baseline")

        store.flushPendingWrites()
        let reloaded = QuotaHistoryStore(fileURL: fileURL)
        try expect(reloaded.points == store.points, "history should survive a reload")

        reloaded.record(
            QuotaCapture(
                claudeFiveHourRemaining: 100,
                claudeWeekRemaining: 100,
                claudeFableWeekRemaining: 100,
                codexWeekRemaining: 100
            ),
            at: base.addingTimeInterval(8 * 24 * 60 * 60)
        )
        try expect(reloaded.points.count == 1, "points outside retention should be pruned")
        reloaded.flushPendingWrites()

        try checkWindowReset(base: base, directory: directory)
        try checkProjection()
        try checkRecovery()
        try checkDailyConsumption()
        try checkAntigravity(base: base, directory: directory)
        try checkT3Sources(base: base, directory: directory)
        try checkQuotaTabs()
        try checkGoHistory(directory, base)
        print("quota history store checks passed")
    }

    private static func checkT3Sources(base: Date, directory: URL) throws {
        let fm = FileManager.default
        let userdata = directory.appendingPathComponent("userdata")
        let caches = directory.appendingPathComponent("caches")
        try fm.createDirectory(at: userdata, withIntermediateDirectories: true)
        try fm.createDirectory(at: caches, withIntermediateDirectories: true)
        let settings = """
        {"providerInstances":{
           "claudeAgent":{"driver":"claudeAgent","displayName":"A"},
           "claude-b":{"driver":"claudeAgent","displayName":"B"},
           "ignored":{"driver":"claudeAgent","config":{"enabled":false}},
           "codex":{"driver":"codex"}
        }}
        """
        try Data(settings.utf8).write(to: userdata.appendingPathComponent("settings.json"))
        let iso = ISO8601DateFormatter()
        let checkedAt = iso.string(from: base)
        let reset = iso.string(from: base.addingTimeInterval(600))
        let snapshot = """
        {"instanceId":"claudeAgent","driver":"claudeAgent","enabled":true,
         "usageLimits":{"checkedAt":"\(checkedAt)","windows":[
             {"id":"five_hour","usedPercent":52,"resetsAt":"\(reset)"},
             {"id":"seven_day","usedPercent":29},
             {"id":"seven_day_fable","usedPercent":14,"modelIds":["claude-fable"]},
             {"id":"seven_day_sonnet","usedPercent":95}]}}
        """
        try Data(snapshot.utf8).write(to: caches.appendingPathComponent("claudeAgent.json"))
        // A cached file from A must not supply readings for B.
        try Data(snapshot.utf8).write(to: caches.appendingPathComponent("claude-b.json"))

        let instances = T3ClaudeQuota.read(directory: directory, now: base)
        try expect(instances.map(\.name) == ["A", "B"], "only enabled Claude instances should be listed")
        try expect(instances.first?.session?.usedPercent == 52 && instances.first?.weekly?.usedPercent == 29,
                   "the T3 snapshot supplies both account windows")
        try expect(instances.first?.fable?.usedPercent == 14, "Fable is read from its own window")
        try expect(instances.last?.hasReading == false, "a mismatched instance must wait for its own snapshot")
        try expect(instances.first?.session?.isStale(checkedAt: base, now: base.addingTimeInterval(600)) == true,
                   "a reset makes the last reading stale")

        let file = directory.appendingPathComponent("t3-history.json")
        let store = QuotaHistoryStore(fileURL: file)
        store.record(QuotaCapture(claudeWeekRemaining: 85, codexWeekRemaining: 44), at: base)
        store.record(QuotaCapture(claudeFiveHourRemaining: 48, claudeWeekRemaining: 71,
                                  t3ClaudeInstanceID: "claudeAgent"), at: base)
        store.record(QuotaCapture(t3ClaudeInstanceID: "claude-b"), at: base)
        try expect(store.t3ClaudePoints(for: "claude-b").isEmpty, "waiting must leave the other instance empty")
        store.record(QuotaCapture(claudeWeekRemaining: 98, t3ClaudeInstanceID: "claude-b"), at: base)
        store.record(QuotaCapture(claudeWeekRemaining: 69, t3ClaudeInstanceID: "claudeAgent"),
                     at: base.addingTimeInterval(60))
        store.record(QuotaCapture(t3ClaudeInstanceID: "claudeAgent"), at: base.addingTimeInterval(120))
        store.record(QuotaCapture(claudeWeekRemaining: 99, t3ClaudeInstanceID: "claude-b"),
                     at: base.addingTimeInterval(180))
        store.record(QuotaCapture(claudeWeekRemaining: 52, t3ClaudeInstanceID: "claudeAgent"),
                     at: base.addingTimeInterval(240))
        store.record(QuotaCapture(claudeWeekRemaining: 49), at: base.addingTimeInterval(300))
        store.flushPendingWrites()
        let reloaded = QuotaHistoryStore(fileURL: file)
        try expect(reloaded.points.first?.claudeWeekRemaining == 85 &&
                   reloaded.points.first?.codexWeekRemaining == 44, "T3 must not replace existing quota history")
        try expect(reloaded.t3ClaudePoints(for: "claudeAgent").first?.claudeWeekRemaining == 71,
                   "history must preserve A's value after recording B")
        try expect(reloaded.t3ClaudePoints(for: "claude-b").first?.claudeFiveHourRemaining == nil &&
                   reloaded.t3ClaudePoints(for: "claude-b").first?.claudeWeekRemaining == 98,
                   "B must not inherit A's 5-hour value")
        let shared = reloaded.t3ClaudePoints(for: "claudeAgent", includingClaudeLogin: true)
        try expect(shared.map(\.claudeWeekRemaining) == [71, 69, nil, 52, 49],
                   "shared history joins both sources, keeps an explicit gap and excludes B")
        let projection = QuotaHistoryProjection(points: shared, tool: .claude, breakOnMissingClaudeReadings: true)
        let weekly = projection.lineData.filter { $0.window == QuotaHistoryTool.claude.windowNames[1] }
        try expect(weekly.count == 4 && weekly[1].seriesID != weekly[2].seriesID,
                   "the line must break at a recorded wait")
        try expect(projection.dropEvents.map(\.drop).sorted() == [2, 3],
                   "the unknown change during the gap is not counted as usage")
        let date = { (point: QuotaHistoryPoint) in Date(timeIntervalSince1970: TimeInterval(point.timestamp)) }
        try expect(projection.waitingGaps == [QuotaWaitingGap(start: date(shared[1]), end: date(shared[3]))],
                   "the waiting gap runs from the last reading to the next one")
        let stillWaiting = QuotaHistoryProjection(points: Array(shared.prefix(3)), tool: .claude,
                                                  breakOnMissingClaudeReadings: true)
        try expect(stillWaiting.waitingGaps == [QuotaWaitingGap(start: date(shared[1]), end: nil)],
                   "a trailing wait stays open until the chart's end")
        try expect(QuotaHistoryProjection(points: shared, tool: .claude).waitingGaps.isEmpty,
                   "unlinked history never marks waiting gaps")
        let independent = reloaded.t3ClaudePoints(for: "claudeAgent")
        try expect(independent.map(\.claudeWeekRemaining) == [71, 69, 52],
                   "turning off sharing recovers the independent T3 history")
        try expect(reloaded.points.compactMap(\.claudeWeekRemaining) == [85, 49],
                   "turning off sharing recovers the independent official history")
    }

    private static func checkWindowReset(base: Date, directory: URL) throws {
        let store = QuotaHistoryStore(fileURL: directory.appendingPathComponent("reset.json"))
        let minute = base.addingTimeInterval(30 * 24 * 60 * 60)
        store.record(QuotaCapture(claudeWeekRemaining: 52, codexWeekRemaining: 24,
                                  claudeWeekReset: 1_000, codexWeekReset: 2_000), at: minute)
        try expect(store.points.last?.codexWeekReset == 2_000, "a reading keeps its window reset")
        store.record(QuotaCapture(codexWeekRemaining: 100, codexWeekReset: 9_000),
                     at: minute.addingTimeInterval(20))
        try expect(store.points.last?.codexWeekRemaining == 100 && store.points.last?.codexWeekReset == 9_000,
                   "the reset follows the reading that replaced it")
        try expect(store.points.last?.claudeWeekReset == 1_000, "an absent reading keeps its own reset")
        store.record(QuotaCapture(claudeWeekRemaining: 51, codexWeekReset: 9_000),
                     at: minute.addingTimeInterval(60))
        try expect(store.points.count == 2 && store.points.last?.codexWeekReset == nil,
                   "a reset without a reading is not recorded")
        store.flushPendingWrites()
    }

    private static func checkAntigravity(base: Date, directory: URL) throws {
        let file = directory.appendingPathComponent("antigravity-history.json")
        let legacy = """
        {"version":1,"points":[{"timestamp":1800000000,"claudeWeekRemaining":74,"claudeActivity":[],"codexActivity":[],"antigravityRemaining":{"antigravity-gemini-5h":0}}],
         "lastClaudeModelTotals":{},"lastCodexModelTotals":{},"hasClaudeBaseline":false,"hasCodexBaseline":false}
        """
        try Data(legacy.utf8).write(to: file)
        let store = QuotaHistoryStore(fileURL: file)
        try expect(store.points.count == 1, "existing history with old quota windows must load")
        let gemini = AntigravityHistoryWindow.geminiWeek.rawValue
        let fiveHour = "antigravity-gemini-5h"
        let thirdParty = AntigravityHistoryWindow.thirdPartyWeek.rawValue
        let argon = AntigravityHistoryWindow.argonWeek.rawValue
        store.record(QuotaCapture(antigravityRemaining: [gemini: 99, thirdParty: 100, argon: 99]), at: base)
        store.record(QuotaCapture(antigravityRemaining: [gemini: 95, thirdParty: -1, "invalid": .nan]),
                     at: base.addingTimeInterval(30))
        try expect(store.points.count == 1, "Antigravity updates aggregate by minute")
        try expect(store.points[0].claudeWeekRemaining == 74, "adding Antigravity preserves Claude history")
        try expect(store.points[0].antigravityRemaining?[gemini] == 95, "latest same-minute reading wins")
        try expect(store.points[0].antigravityRemaining?[thirdParty] == 100, "invalid partial reading cannot replace a valid value")
        try expect(store.points[0].antigravityRemaining?[fiveHour] == 0, "previously stored history is retained")
        try expect(AntigravityHistoryWindow.allCases.allSatisfy { $0.rawValue.hasSuffix("-weekly") },
                   "Antigravity history only offers weekly quotas")

        store.record(QuotaCapture(antigravityRemaining: [gemini: 90, thirdParty: 99, argon: 80]),
                     at: base.addingTimeInterval(60))
        store.record(QuotaCapture(), at: base.addingTimeInterval(120))
        try expect(store.points.count == 2, "missing quotas do not create fabricated samples")
        try expect(store.points[1].antigravityRemaining?[fiveHour] == nil, "missing windows stay unknown")
        let projection = QuotaHistoryProjection(points: store.points, tool: .antigravity,
                                                 selectedWindow: AntigravityHistoryWindow.geminiWeek.title)
        try expect(projection.windowNames == [AntigravityHistoryWindow.geminiWeek.title], "one selected quota pool per curve")
        try expect(projection.dropEvents.map(\.drop) == [5], "drops are calculated within the same pool")
        try expect(projection.activityEvents.isEmpty, "do not attribute other tools' tokens to Antigravity")
        let argonProjection = QuotaHistoryProjection(points: store.points, tool: .antigravity,
                                                      selectedWindow: AntigravityHistoryWindow.argonWeek.title)
        try expect(argonProjection.dropEvents.map(\.drop) == [19], "Argon stays separate from shared Gemini quota")

        store.record(QuotaCapture(antigravityRemaining: [gemini: 100, argon: 99]),
                     at: base.addingTimeInterval(180))
        let recovery = QuotaHistoryProjection.latestRecovery(from: store.points, tool: .antigravity,
                                                             selectedWindow: AntigravityHistoryWindow.geminiWeek.title)
        try expect(recovery?.remaining == 100 && recovery?.previousRemaining == 90, "recovery belongs to selected pool")
        let daily = QuotaHistoryProjection.dailyConsumption(from: store.points, tool: .antigravity)
        try expect(daily.first { $0.window == AntigravityHistoryWindow.geminiWeek.title }?.consumed == 5,
                   "refills do not subtract consumed quota")
        store.flushPendingWrites()
        let reloaded = QuotaHistoryStore(fileURL: file)
        try expect(reloaded.points == store.points, "Antigravity and legacy history survive reload together")
        store.record(QuotaCapture(antigravityRemaining: [gemini: 40, argon: 60], antigravityAccountKey: "first"),
                     at: base.addingTimeInterval(240))
        store.record(QuotaCapture(antigravityRemaining: [gemini: 82], antigravityAccountKey: "second"),
                     at: base.addingTimeInterval(245))
        try expect(store.antigravityPoints(for: "second").last?.antigravityRemaining == [gemini: 82],
                   "changing accounts cannot inherit a different window in the same minute")
        try expect(store.antigravityPoints(for: "first").isEmpty, "do not borrow other accounts")
        try expect(store.antigravityPoints(for: nil).isEmpty, "do not guess after sign-out")
        let encoded = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        try expect(encoded["version"] as? Int == 1, "compatible extension keeps history schema version")
    }

    private static func checkRecovery() throws {
        let base = 1_800_000_000
        func codex(_ offset: Int, _ remaining: Double?) -> QuotaHistoryPoint {
            QuotaHistoryPoint(timestamp: base + offset, codexWeekRemaining: remaining)
        }
        let reset = codex(120, 100)
        let points = [
            codex(0, 0), codex(60, nil), reset, codex(180, 99),
            codex(3600, 98), codex(26 * 3600, 77),
        ]
        let projection = QuotaHistoryProjection(points: points, tool: .codex)
        try expect(projection.recoveryEvents.count == 1, "0 -> 100 must be a recovery across a missing reading")
        let recovery = projection.recoveryEvents[0]
        try expect(recovery.previousRemaining == 0 && recovery.remaining == 100 && recovery.isFullRecovery,
                   "recovery must preserve zero and the full-quota reading")
        try expect(projection.changeEvents.count == 4 && projection.dropEvents.count == 3,
                   "recent changes must include the recovery and subsequent usage")
        try expect(projection.markerData.contains { $0.id == recovery.id && $0.activity.isEmpty },
                   "a recovery needs a chart marker even without token activity")
        try expect(projection.lineData.contains { $0.remaining == 100 },
                   "line compaction must retain the recovery to 100")

        let now = Date(timeIntervalSince1970: TimeInterval(base + 26 * 3600))
        let start = now.addingTimeInterval(-24 * 3600)
        let visible = QuotaHistoryProjection(
            points: points.filter { TimeInterval($0.timestamp) >= start.timeIntervalSince1970 }, tool: .codex)
        try expect(visible.recoveryEvents.isEmpty, "yesterday's reset can fall outside the 24h chart")
        try expect(QuotaHistoryProjection.latestRecovery(from: points, tool: .codex)?.id == recovery.id,
                   "the latest-recovery notice must use the full retained history")
        let weekStart = now.addingTimeInterval(-7 * 24 * 3600)
        let week = QuotaHistoryProjection(
            points: points.filter { TimeInterval($0.timestamp) >= weekStart.timeIntervalSince1970 }, tool: .codex)
        try expect(week.recoveryEvents.first?.id == recovery.id, "the one-week chart must reveal that recovery")

        let partial = QuotaHistoryProjection(
            points: [codex(0, 40), codex(60, 41), codex(120, 65)], tool: .codex)
        try expect(partial.recoveryEvents.count == 1 && !partial.recoveryEvents[0].isFullRecovery,
                   "small rises stay quiet; a large partial rise must not be labelled full")
        try expect(QuotaHistoryProjection.latestRecovery(from: partial.points, tool: .codex)?.remaining == 65,
                   "the notice and visible events must use the same recovery rules")
        let topUp = QuotaHistoryProjection(points: [codex(0, 99), codex(60, 100)], tool: .codex)
        try expect(topUp.recoveryEvents.first?.isFullRecovery == true,
                   "a rise to exactly 100 must remain visible even below the large-rise threshold")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-quota-reset-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("quota_history.json")
        let store = QuotaHistoryStore(fileURL: url)
        store.record(QuotaCapture(codexWeekRemaining: 0), at: Date(timeIntervalSince1970: TimeInterval(base)))
        store.record(QuotaCapture(codexWeekRemaining: 100), at: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        store.flushPendingWrites()
        let reloaded = QuotaHistoryStore(fileURL: url)
        try expect(reloaded.points.map(\.codexWeekRemaining) == [0, 100],
                   "a recorded reset must survive a store reload without treating zero as missing")
    }

    private static func checkProjection() throws {
        try expect(
            QuotaHistoryTool.claude.rawValue == "Claude Code",
            "Claude quota history should use the full product name"
        )
        let base = 1_800_000_000
        let points = [
            historyPoint(base, 80, 60, 20, activity: []),
            historyPoint(base + 60, 80, 60, 20, activity: []),
            historyPoint(base + 120, 80, 60, 20, activity: []),
            historyPoint(
                base + 180,
                79,
                59.5,
                19.5,
                activity: [
                    QuotaModelActivity(model: "Claude Opus", tokenDelta: 300),
                    QuotaModelActivity(model: "Claude Fable", tokenDelta: 100),
                ]
            ),
            historyPoint(
                base + 240,
                79,
                59.5,
                19.5,
                activity: [
                    QuotaModelActivity(model: "Claude Fable", tokenDelta: 200),
                    QuotaModelActivity(model: "Claude Opus", tokenDelta: 600),
                ]
            ),
            historyPoint(base + 300, 79, 59.5, 19.5, activity: []),
        ]
        let projection = QuotaHistoryProjection(points: points, tool: .claude)

        try expect(projection.latestValues["5 小时"] == 79, "projection should keep the latest value")
        try expect(projection.latestDatumIDs.count == 3, "each series should have one latest marker")
        try expect(projection.lineData.count == 12, "flat plateaus should compact to transition edges")
        try expect(projection.markerData.count == 6, "activity and latest markers should be preserved")
        try expect(projection.dropEvents.count == 3, "drops should be detected for every Claude window")
        try expect(projection.activityEvents.count == 2, "detailed model activity should remain visible")
        try expect(projection.hoverSamples.count == 6, "every sampled minute should remain hoverable")
        let nearest = projection.nearestHoverSample(
            to: Date(timeIntervalSince1970: TimeInterval(base + 250))
        )
        try expect(nearest?.timestamp.timeIntervalSince1970 == TimeInterval(base + 240),
                   "hover should find the nearest sampled minute")
        try expect(nearest?.rows.map(\.window) == ["5 小时", "周 · 全部", "周 · Fable"],
                   "hover should include every available quota window")
        try expect(nearest?.activity.map(\.model) == ["Claude Fable", "Claude Opus"],
                   "hover should retain activity for the selected minute")

        let fableMarker = projection.markerData.first {
            $0.window == "周 · Fable" && !$0.activity.isEmpty
        }
        try expect(
            fableMarker?.activity.map(\.model) == ["Claude Fable"],
            "Fable markers should only include Fable activity"
        )
    }

    /// 每天用了多少额度（issue #85）。
    private static func checkDailyConsumption() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = 1_800_000_000 - 1_800_000_000 % 86_400
        let hour = 3600
        func codex(_ offset: Int, _ remaining: Double) -> QuotaHistoryPoint {
            QuotaHistoryPoint(timestamp: day + offset, codexWeekRemaining: remaining)
        }
        let points = [
            // 第一天：从 00:30 采到 23:30，82 → 75，用掉 7 个点
            codex(hour / 2, 82), codex(10 * hour, 80), codex(23 * hour + hour / 2, 75),
            // 第二天：75 → 72，回满到 97，再用到 90；中间 90 → 91 的小回升不算回满也不抵扣
            codex(24 * hour + hour / 2, 75), codex(30 * hour, 72), codex(31 * hour, 97),
            codex(40 * hour, 90), codex(41 * hour, 91), codex(47 * hour + hour / 2, 88),
            // 第三天：只在下午有采样，前一晚到中午的下降都记在这天，标「约」
            codex(62 * hour, 85),
        ]
        let rows = QuotaHistoryProjection.dailyConsumption(
            from: points, tool: .codex, calendar: calendar)
        try expect(rows.count == 3, "one row per calendar day: \(rows.count)")
        try expect(rows[2].consumed == 7 && rows[2].refills == 0 && rows[2].isComplete,
                   "day one uses 7 points and is fully sampled")
        try expect(rows[1].consumed == 3 + 7 + 3, "day two: drops add up, rises never offset them")
        try expect(rows[1].refills == 1, "only the jump to 97 is a refill, not 90 -> 91")
        try expect(rows[1].isComplete, "day two is sampled at both ends")
        try expect(rows[0].consumed == 3 && !rows[0].isComplete,
                   "a drop across an overnight gap makes the receiving day approximate")

        // 夜里没用、读数过期不留快照：空档里额度没动，两天都说得准
        let quietNight = QuotaHistoryProjection.dailyConsumption(
            from: [codex(hour / 2, 60), codex(18 * hour, 55), codex(34 * hour, 55),
                   codex(40 * hour, 50)],
            tool: .codex, calendar: calendar)
        try expect(quietNight.count == 2 && quietNight.allSatisfy(\.isComplete),
                   "an overnight gap without any drop is not approximate")
        try expect(quietNight[0].consumed == 5 && quietNight[1].consumed == 5,
                   "each day keeps its own drops")

        // 最早那天之前没有记录，开头缺采样时说不准
        let partialStart = QuotaHistoryProjection.dailyConsumption(
            from: [codex(12 * hour, 60), codex(20 * hour, 55)], tool: .codex, calendar: calendar)
        try expect(partialStart.count == 1 && !partialStart[0].isComplete,
                   "the oldest day starting late is approximate")
    }

    private static func historyPoint(
        _ timestamp: Int,
        _ fiveHour: Double,
        _ week: Double,
        _ fable: Double,
        activity: [QuotaModelActivity]
    ) -> QuotaHistoryPoint {
        QuotaHistoryPoint(
            timestamp: timestamp,
            claudeFiveHourRemaining: fiveHour,
            claudeWeekRemaining: week,
            claudeFableWeekRemaining: fable,
            codexWeekRemaining: 50,
            claudeActivity: activity,
            codexActivity: []
        )
    }

    private static func checkQuotaTabs() throws {
        let name = "quota-tabs-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var tabs = QuotaTabs(defaults)
        try expect(tabs.visible == [.codex, .antigravity, .go] && tabs.initial == .codex, "fresh defaults")
        tabs.select(.go)
        tabs.fixed = .codex
        tabs.move(.go, to: 0)
        tabs.save(to: defaults)
        tabs = QuotaTabs(defaults)
        try expect(tabs.initial == .codex && tabs.visible.first == .go, "fixed start survives reordering")
        tabs.setVisible(false, .codex)
        try expect(tabs.fixed == nil && tabs.initial == .go, "hidden default uses last")
        tabs.setVisible(false, .go)
        tabs.setVisible(false, .antigravity)
        try expect(tabs.visible == [.antigravity] && tabs.initial == .antigravity, "last tab stays visible")
        tabs.setVisible(true, .claude)
        tabs.select(.claude)
        tabs.save(to: defaults)
        try expect(QuotaTabs(defaults).initial == .claude, "remember after restart")
        defaults.set(["bad", "Codex", "Codex"], forKey: "quotaTabs.order")
        try expect(QuotaTabs(defaults).order.count == 4, "repair saved order")
    }

    private static func checkGoHistory(_ directory: URL, _ base: Date) throws {
        let url = directory.appendingPathComponent("go.json")
        let store = QuotaHistoryStore(fileURL: url)
        let start = Int(base.timeIntervalSince1970)
        var source = try JSONDecoder().decode(ProviderQuotaStat.self, from: Data("""
        {"available":true, "updated":1800000000, "account_key":"a", "windows":[
          {"id":"opencode-go-5h", "used_pct":100},
          {"id":"opencode-go-weekly", "used_pct":24.5, "reset":1800000700},
          {"id":"opencode-go-monthly","used_pct":12,"reset":1800000000},
          {"id":"other", "used_pct":55}]}
        """.utf8))
        let actual = source.goHistoryReading(at: base)
        try expect(actual?.remaining == ["opencode-go-5h": 0, "opencode-go-weekly": 75.5],
                   "only known, unexpired Go windows are captured")
        try expect(source.goHistoryReading(at: base.addingTimeInterval(1800)) == nil, "old cache is not live")
        source.stale = true
        try expect(source.goHistoryReading(at: base) == nil, "no stale points")
        source.stale = false
        source.account_key = nil
        try expect(source.goHistoryReading(at: base) == nil, "no anonymous attribution")
        func record(_ key: String, _ offset: Int, _ usedAt: Int, _ values: [String: Double]) {
            var sample = QuotaCapture()
            sample.go = GoReading(account: key, updated: start + usedAt, remaining: values)
            store.record(sample, at: base.addingTimeInterval(Double(offset)))
        }
        let week = "opencode-go-weekly"
        record("a", 0, 0, [week: 72, "opencode-go-monthly": 90])
        record("b", 20, 20, [week: 0])
        record("a", 60, 0, [week: 72])
        record("a", 300, 300, [week: 62])
        record("a", 600, 600, ["opencode-go-5h": 82])
        record("a", 900, 900, [week: 32])
        record("a", 3600, 3600, [week: 20])
        store.flushPendingWrites()
        let read = QuotaHistoryStore(fileURL: url)
        let a = read.goPoints(for: "a")
        try expect(a.count == 5 && read.goPoints(for: "b").count == 1, "account isolation and cache deduplication")
        try expect(read.goPoints(for: nil).isEmpty, "no cross-account fallback")
        let projection = QuotaHistoryProjection(points: a, tool: .go, selectedWindow: GoWindow.week.title)
        try expect(projection.lineData.map(\.remaining) == [72, 62, 32, 20], "partial readings must not become zero")
        try expect(Set(projection.lineData.map(\.segment)).count == 3, "missing readings and long gaps split curves")
    }

    private static func expect(
        _ condition: @autoclosure () -> Bool,
        _ message: String
    ) throws {
        if !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
