import Foundation

struct WrappedAchievement: Codable, Identifiable {
    var icon: String; var title: String; var desc: String
    var tint: String = "coral"
    /// 带「亿」的描述另附原始数和模板，其他语言按 K / M / B 重写，见 displayDesc。
    var tokens: Int? = nil
    var tokens_template: String? = nil
    var id: String { title }

    var displayDesc: String {
        if !L10n.isChinese, let tokens, let template = tokens_template {
            return L(template, Fmt.human(tokens))
        }
        return L10n.data(desc)
    }
}

struct WrappedProject: Codable, Identifiable {
    var name: String; var tokens: Int; var cost: Double
    var cost_cny: Double? = nil
    var id: String { name }
}

struct WrappedBusiest: Codable { var date = ""; var tokens = 0 }
struct WrappedModel: Codable { var name = "-"; var tokens = 0 }
struct WrappedPeakDay: Codable { var date: String; var tokens: Int; var projects: [String]? }

struct WrappedData: Codable {
    var total_tokens = 0
    var cost_cny: Double? = nil
    var total_cost: Double = 0
    var active_days = 0
    var streak_max = 0
    var streak_cur = 0
    var busiest = WrappedBusiest()
    var peak_days: [WrappedPeakDay]?          // 可选:老 JSON 缺字段时为 nil
    var day_projects: [String: [String]]?     // 日期→当日项目(合并视图回填用)
    var top_model = WrappedModel()
    var hours: [Int] = []
    var weekday: [Int] = []
    var projects: [WrappedProject] = []
    var max_projs_day = 0
    var night_share: Double = 0
    var first_day = ""
    var achievements: [WrappedAchievement] = []
    var period: String = "all"
}

enum WrappedPeriod: String, CaseIterable {
    case day = "1d", week = "7d", month = "30d", year = "365d", all = "all"
    var label: String {
        switch self {
        case .day: return L("今日")
        case .week: return L("本周")
        case .month: return L("本月")
        case .year: return L("今年")
        case .all: return L("全部")
        }
    }
}
