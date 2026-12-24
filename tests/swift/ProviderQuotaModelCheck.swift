import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure.assertion(message) }
}

@main
struct ProviderQuotaModelCheck {
    static func main() throws {
        // 断言的是中文输出，不能随跑测试那台机器的系统语言变化。
        L10n.forcedLanguage = .zh
        let data = Data("""
        {
          "available": true,
          "plan": "Pro",
          "account": "user@example.com",
          "windows": [
            {
              "id": "weekly",
              "title": "周额度",
              "used_pct": 35.5,
              "reset": 1788220800,
              "window_minutes": 10080,
              "detail": "35.5 / 100",
              "usage_known": true
            }
          ],
          "details": [
            {"label": "余额", "value": "$42.50", "secondary": "USD"}
          ],
          "usage": {
            "ranges": {
              "today": {"tokens": 205, "in": 140, "out": 25, "cr": 30, "cw": 10, "requests": 2, "cost": 0.15, "models": [{"name": "GPT-5.6 Sol", "tokens": 205}]},
              "yesterday": {}, "week": {}, "last_week": {},
              "month": {}, "year": {"coverage": "近30天"}
            }
          },
          "source": "fixture",
          "updated": 1787702400,
          "stale": false
        }
        """.utf8)
        let quota = try JSONDecoder().decode(ProviderQuotaStat.self, from: data)
        try expect(quota.available, "available")
        try expect(quota.plan == "Pro", "plan")
        try expect(quota.windows.first?.used_pct == 35.5, "window percent")
        try expect(quota.windows.first?.window_minutes == 10080, "window minutes")
        try expect(quota.details.first?.secondary == "USD", "detail secondary")

        let empty = try JSONDecoder().decode(ProviderQuotaStat.self, from: Data("{}".utf8))
        try expect(!empty.available, "empty availability")
        try expect(empty.windows.isEmpty, "empty windows")
        try expect(empty.details.isEmpty, "empty details")

        let geminiRanges = try JSONDecoder().decode(GeminiRanges.self, from: Data("""
        {
          "today": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "models": [], "sessions": 0},
          "yesterday": {"hit": 75, "in": 100, "out": 20, "cached": 30, "thoughts": 10, "cost": 1.25, "models": [], "sessions": 1},
          "week": {"hit": 75, "in": 100, "out": 20, "cached": 30, "thoughts": 10, "cost": 1.25, "models": [], "sessions": 1},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "models": [], "sessions": 0},
          "month": {"hit": 75, "in": 100, "out": 20, "cached": 30, "thoughts": 10, "cost": 1.25, "models": [], "sessions": 1},
          "year": {"hit": 75, "in": 100, "out": 20, "cached": 30, "thoughts": 10, "cost": 1.25, "models": [], "sessions": 1}
        }
        """.utf8))
        try expect(!geminiRanges.get(.today).hasUsage,
                   "Gemini card should stay hidden when the selected range is empty")
        try expect(geminiRanges.get(.yesterday).hasUsage,
                   "Gemini card should appear when the selected range has usage")
        try expect(geminiRanges.get(.yesterday).totalTokens == 160,
                   "Gemini selected-range total")

        let historyQuota = try JSONDecoder().decode(ProviderQuotaStat.self, from: Data("""
        {"available":true,"stale":false,"windows":[
          {"id":"full","used_pct":0,"reset":2001},
          {"id":"empty","used_pct":100},
          {"id":"expired","used_pct":30,"reset":2000},
          {"id":"unknown","used_pct":0,"usage_known":false},
          {"id":"missing"},{"id":"invalid","used_pct":-1},
          {"id":"invalid-high","used_pct":101},{"id":"","used_pct":20}
        ]}
        """.utf8))
        let at = Date(timeIntervalSince1970: 2000)
        try expect(historyQuota.remainingByWindow(at: at) == ["full": 100, "empty": 0],
                   "only known, current quota readings may be recorded; retain real 0/100")
        var staleHistory = historyQuota
        staleHistory.stale = true
        try expect(staleHistory.remainingByWindow(at: at).isEmpty, "stale quotas cannot become fresh samples")
        staleHistory.stale = false
        staleHistory.available = false
        try expect(staleHistory.remainingByWindow(at: at).isEmpty, "unavailable quotas are skipped")

        let legacyTokenUsage = try JSONDecoder().decode(TokenUsageStat.self, from: Data("""
        {
          "ranges": {
            "today": {"tokens": 120}, "yesterday": {}, "week": {}, "last_week": {}, "month": {}, "year": {}
          }
        }
        """.utf8))
        try expect(legacyTokenUsage.ranges.today.tokens == 120, "legacy TokenUsageStat tokens")
        try expect(legacyTokenUsage.quota == nil, "legacy TokenUsageStat without quota must decode with quota == nil")

        let tokenUsageWithQuota = try JSONDecoder().decode(TokenUsageStat.self, from: Data("""
        {
          "ranges": {
            "today": {"tokens": 450}, "yesterday": {}, "week": {}, "last_week": {}, "month": {}, "year": {}
          },
          "quota": {
            "available": true,
            "plan": "OpenCode Go",
            "windows": [{"id": "weekly", "title": "周额度", "used_pct": 25.0, "usage_known": true}],
            "stale": false
          }
        }
        """.utf8))
        try expect(tokenUsageWithQuota.ranges.today.tokens == 450, "TokenUsageStat with quota tokens")
        try expect(tokenUsageWithQuota.quota?.available == true, "TokenUsageStat quota should decode when present")
        try expect(tokenUsageWithQuota.quota?.plan == "OpenCode Go", "TokenUsageStat quota plan")
        try expect(tokenUsageWithQuota.quota?.windows.first?.used_pct == 25.0, "TokenUsageStat quota window")

        print("provider quota model checks passed")
    }
}
