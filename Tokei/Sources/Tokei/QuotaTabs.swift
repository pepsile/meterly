import Foundation

struct QuotaTabs {
    private(set) var order: [QuotaHistoryTool]
    private(set) var hidden: Set<QuotaHistoryTool>
    private(set) var last: QuotaHistoryTool
    var fixed: QuotaHistoryTool?
    var visible: [QuotaHistoryTool] { order.filter { !hidden.contains($0) } }
    var initial: QuotaHistoryTool { fixed ?? last }

    init(_ defaults: UserDefaults) {
        let saved = defaults.stringArray(forKey: "quotaTabs.order") ?? []
        var tools = [QuotaHistoryTool]()
        for item in saved.compactMap(QuotaHistoryTool.init(rawValue:)) + [.codex, .antigravity, .go, .claude]
            where !tools.contains(item) { tools.append(item) }
        order = tools
        let off = defaults.stringArray(forKey: "quotaTabs.hidden") ?? [QuotaHistoryTool.claude.rawValue]
        hidden = Set(off.compactMap(QuotaHistoryTool.init(rawValue:)))
        if hidden.count == order.count { hidden.remove(.codex) }
        let available = tools.filter { [hidden] in !hidden.contains($0) }
        let lastName = defaults.string(forKey: "quotaTabs.last")
        let fixedName = defaults.string(forKey: "quotaTabs.fixed")
        last = available.first { $0.rawValue == lastName } ?? available[0]
        fixed = available.first { $0.rawValue == fixedName }
    }

    func save(to defaults: UserDefaults) {
        defaults.set(order.map(\.rawValue), forKey: "quotaTabs.order")
        defaults.set(hidden.map(\.rawValue), forKey: "quotaTabs.hidden")
        defaults.set(last.rawValue, forKey: "quotaTabs.last")
        defaults.set(fixed?.rawValue, forKey: "quotaTabs.fixed")
    }

    mutating func select(_ tool: QuotaHistoryTool) {
        if !hidden.contains(tool) { last = tool }
    }

    mutating func setVisible(_ show: Bool, _ tool: QuotaHistoryTool) {
        if show {
            hidden.remove(tool)
        } else if visible.count > 1 {
            hidden.insert(tool)
            if fixed == tool { fixed = nil }
            if last == tool { last = visible[0] }
        }
    }

    mutating func move(_ tool: QuotaHistoryTool, to index: Int) {
        guard let old = order.firstIndex(of: tool), order.indices.contains(index), index != old else { return }
        order.remove(at: old)
        order.insert(tool, at: index)
    }
}
