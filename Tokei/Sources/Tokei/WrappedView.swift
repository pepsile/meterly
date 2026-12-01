import SwiftUI

struct WrappedView: View {
    let review: WrappedReview
    let sessionCount: Int?
    let preview: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("seenWrappedTiers") private var seenTiers = ""
    @State private var expanded: WrappedBadge?
    @State private var width: CGFloat = 640

    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }
    init(review: WrappedReview, sessionCount: Int? = nil, preview: Bool = false) {
        self.review = review
        self.sessionCount = sessionCount
        self.preview = preview
        _expanded = State(initialValue: preview ? .tokens : nil)
    }
    private var badgeColumns: Int { width > 568 ? 3 : width > 368 ? 2 : 1 }
    private var badgeProgress: [WrappedBadge: WrappedBadge.Progress] {
        Dictionary(uniqueKeysWithValues: WrappedBadge.allCases.map {
            ($0, $0.evaluate(review.values[$0, default: 0]))
        })
    }

    var body: some View {
        let progress = badgeProgress
        let seen = Set(seenTiers.split(separator: ",").map(String.init))
        let achieved = Set(progress.flatMap { badge, state in
            state.current.map { index in (0...index).map { badge.tierID($0) } } ?? []
        })
        let pending = review.partial || preview ? [] : achieved.subtracting(seen)
        VStack(alignment: .leading, spacing: 12) {
            overview
            if review.partial {
                Text(L("部分设备的回顾数据不完整"))
                    .font(reviewFont(11)).foregroundStyle(palette.secondary)
            }
            badgeWall(progress, seen: seen)
            peakDays
            rhythm
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: pending) {
            guard !pending.isEmpty else { return }
            do {
                try await Task.sleep(for: .seconds(1.8))
                try Task.checkCancellation()
                seenTiers = Set(seenTiers.split(separator: ",").map(String.init)).union(pending)
                    .sorted().joined(separator: ",")
            } catch { return }
        }
    }

    private var overview: some View {
        let tiles: [(String, String, String?)] = [
            (L("累计 Token"), WrappedBadge.tokens.amount(Double(review.totalTokens)),
             sessionCount.map { L("%@ 次会话", Fmt.grouped($0)) }),
            (L("≈累计花费"), WrappedBadge.cost.amount(review.totalCost),
             review.nativeCost > 0 ? "+ ¥" + Fmt.credits(review.nativeCost) : nil),
            (L("活跃天数"), L("%@ 天", Fmt.grouped(review.activeDays)),
             review.firstDay.map { L("自 %@ 起", $0) }),
            (L("连续天数"), L("%@ 天", Fmt.grouped(review.currentStreak)),
             L("最长 %@ 天", Fmt.grouped(review.longestStreak))),
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8),
                                        count: width < 450 ? 2 : 4), spacing: 8) {
            ForEach(tiles.indices, id: \.self) { index in
                let (title, value, caption) = tiles[index]
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(reviewFont(11.5)).foregroundStyle(palette.secondary)
                    Text(value).font(reviewFont(21, .bold)).lineLimit(1).minimumScaleFactor(0.6).help(value)
                    Text(caption ?? " ").font(reviewFont(10.5)).foregroundStyle(palette.secondary)
                        .lineLimit(1).minimumScaleFactor(0.75).accessibilityHidden(caption == nil)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(InsetSurface())
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func badgeWall(_ progress: [WrappedBadge: WrappedBadge.Progress], seen: Set<String>) -> some View {
        let all = WrappedBadge.allCases
        let unlocked = all.filter { progress[$0]?.unlocked == true }
        let badges = unlocked + all.filter { progress[$0]?.unlocked != true }
        return section(L("勋章"), meta: L("已解锁 %@ / %@", String(unlocked.count), String(all.count))) {
            VStack(spacing: 8) {
                ForEach(badgeRows(badges), id: \.self) { row in
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(row) { badge in
                            if let state = progress[badge] {
                                WrappedBadgeCard(badge: badge, progress: state, open: badge == expanded,
                                                 fresh: isFresh(badge, state: state, seen: seen),
                                                 topProject: review.topProject) {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                        expanded = expanded == badge ? nil : badge
                                    }
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        if row != [expanded].compactMap({ $0 }) {
                            ForEach(row.count..<badgeColumns, id: \.self) { _ in
                                Color.clear.frame(height: 0).frame(maxWidth: .infinity)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func isFresh(_ badge: WrappedBadge, state: WrappedBadge.Progress, seen: Set<String>) -> Bool {
        guard let current = state.current, !review.partial else { return false }
        if preview { return badge == .cost || badge == .record }
        return !seen.contains(badge.tierID(current))
    }

    private func badgeRows(_ badges: [WrappedBadge]) -> [[WrappedBadge]] {
        var remaining = badges
        var rows: [[WrappedBadge]] = []
        while let first = remaining.first {
            if first == expanded {
                rows.append([remaining.removeFirst()])
            } else {
                let row = Array(remaining.lazy.filter { $0 != expanded }.prefix(badgeColumns))
                rows.append(row)
                // A full-width badge cannot fill a partial row. Pack the next compact
                // badges into the gap before starting the expanded row.
                remaining.removeAll { row.contains($0) }
            }
        }
        return rows
    }

    private var peakDays: some View {
        section(L("巅峰日")) {
            if let maximum = review.peaks.first?.tokens {
                ForEach(Array(review.peaks.enumerated()), id: \.element.id) { index, peak in
                    let gold = WrappedBadge.tokens.tint(scheme)
                    let projects = (peak.projects ?? []).joined(separator: " · ")
                    HStack(alignment: .top, spacing: 8) {
                        Group {
                            if index == 0 { Image(systemName: "crown.fill") }
                            else { Text(String(index + 1)) }
                        }
                        .font(reviewFont(11, .semibold))
                        .foregroundStyle(index == 0 ? gold : palette.secondary)
                        .frame(width: 22, height: 22)
                        .background(index == 0 ? gold.opacity(0.14) : palette.sunken,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel(String(index + 1))
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(peak.date).font(reviewFont(12, .medium)).fixedSize()
                                if let day = WrappedReview.weekday(peak.date) {
                                    Text(weekdayTitles[day]).font(reviewFont(11))
                                        .foregroundStyle(palette.secondary).fixedSize()
                                }
                                WrappedMeter(fraction: WrappedReview.share(peak.tokens, of: maximum),
                                             tint: index == 0 ? gold : palette.accentFill.opacity(0.72), height: 6)
                                Text(WrappedBadge.tokens.amount(Double(peak.tokens))).font(reviewFont(12, .semibold))
                                    .frame(minWidth: 52, alignment: .trailing)
                                    .help(Fmt.grouped(peak.tokens))
                                if width > 548 {
                                    peakProjects(projects)
                                        .frame(width: min(212, width * 0.29), alignment: .trailing)
                                }
                            }
                            if width <= 548, !projects.isEmpty { peakProjects(projects) }
                        }
                        .frame(minHeight: 22)
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                Text(L("暂无用量")).font(reviewFont(11)).foregroundStyle(palette.secondary)
            }
        }
    }

    private func peakProjects(_ names: String) -> some View {
        Text(names).font(reviewFont(11)).foregroundStyle(palette.secondary).lineLimit(1).help(names)
    }

    private var weekdayTitles: [String] {
        [L("周一"), L("周二"), L("周三"), L("周四"), L("周五"), L("周六"), L("周日")]
    }

    private var rhythm: some View {
        let maxHour = review.hours.max() ?? 0
        let peak = maxHour > 0 ? review.hours.firstIndex(of: maxHour) : nil
        let hourlyTotal = review.hours.reduce(0, +)
        let maxDay = review.weekdays.max() ?? 0
        let weeklyTotal = review.weekdays.reduce(0, +)
        return section(L("活跃时段"), meta: peak.map { L("高峰 %@", String(format: "%02d:00", $0)) }) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(review.hours.indices, id: \.self) { hour in
                    let tokens = review.hours[hour]
                    let fraction = WrappedReview.share(tokens, of: maxHour)
                    let caption = String(format: "%02d:00 · %.1f%%", hour,
                                         100 * WrappedReview.share(tokens, of: hourlyTotal))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(tokens == 0 ? palette.sunken : palette.accentFill.opacity(hour == peak ? 1 : 0.36))
                        .frame(height: tokens == 0 ? 2 : max(4, 72 * fraction))
                        .frame(maxWidth: .infinity)
                        .help(caption).accessibilityLabel(caption)
                }
            }
            .frame(height: 72, alignment: .bottom)
            HStack {
                ForEach([0, 6, 12, 18, 23], id: \.self) { hour in
                    if hour != 0 { Spacer(minLength: 0) }
                    Text(String(format: "%02d", hour))
                }
            }
            .font(reviewFont(10)).foregroundStyle(palette.secondary).accessibilityHidden(true)
            Divider().overlay(palette.rule)
            HStack(spacing: 6) {
                ForEach(review.weekdays.indices, id: \.self) { index in
                    let weekday = weekdayTitles[index]
                    let tokens = review.weekdays[index]
                    let isPeak = maxDay > 0 && tokens == maxDay
                    let share = WrappedReview.share(tokens, of: weeklyTotal)
                    VStack(spacing: 4) {
                        Text(weekday).font(reviewFont(11, isPeak ? .semibold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.65)
                            .foregroundStyle(isPeak ? palette.accent : palette.secondary)
                        WrappedMeter(fraction: WrappedReview.share(tokens, of: maxDay),
                                     tint: palette.accentFill.opacity(isPeak ? 1 : 0.5), height: 3)
                        Text(String(format: "%.0f%%", share * 100)).font(reviewFont(10))
                            .foregroundStyle(palette.secondary)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 5)
                    .frame(maxWidth: .infinity)
                    .background(palette.sunken, in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, meta: String? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(reviewFont(13, .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let meta { Text(meta).font(reviewFont(11)).foregroundStyle(palette.secondary) }
            }
            content()
        }
        .padding(14)
        .modifier(InsetSurface())
    }
}

private struct WrappedBadgeCard: View {
    let badge: WrappedBadge
    let progress: WrappedBadge.Progress
    let open: Bool
    let fresh: Bool
    let topProject: String?
    let toggle: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }
    private var tint: Color { progress.unlocked ? badge.tint(scheme) : palette.secondary }
    private var names: [String] { badge.names }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        let name = names[progress.current ?? 0]
        let description = progress.unlocked ? badge.description(progress.value, project: topProject) : badge.condition(0)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: badge.icon)
                            .font(reviewFont(15, .semibold)).foregroundStyle(tint)
                            .frame(width: 34, height: 34).background(tint.opacity(0.14), in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Text(name).font(reviewFont(12, .semibold)).lineLimit(1).help(name)
                                if fresh { tag(L("新"), tint: tint) }
                                Spacer(minLength: 0)
                                Image(systemName: open ? "chevron.up" : "chevron.down")
                                    .font(reviewFont(8, .semibold)).foregroundStyle(palette.secondary)
                                    .accessibilityHidden(true)
                            }
                            Text(description).font(reviewFont(10.5)).foregroundStyle(palette.secondary)
                                .lineLimit(1).help(description)
                        }
                    }
                    if let next = progress.next {
                        WrappedMeter(fraction: progress.fraction, tint: tint.opacity(progress.unlocked ? 1 : 0.5),
                                     height: 4)
                        let hint = badge.hint(progress, next: next)
                        Text(hint).font(reviewFont(10)).foregroundStyle(palette.secondary).lineLimit(1).help(hint)
                    } else {
                        Text(names.count == 1 ? L("已达成") : L("已满级"))
                            .font(reviewFont(10.5, .semibold)).foregroundStyle(tint)
                            .frame(minHeight: 22, alignment: .bottomLeading)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? L("收起档位") : L("展开档位"))
            if open { tiers }
        }
        .background(hovering || open || progress.unlocked ? palette.sunken : .clear, in: shape)
        .overlay { shape.strokeBorder(open && progress.unlocked ? tint.opacity(0.48) : palette.rule,
                                      lineWidth: open ? 1 : 0.5).allowsHitTesting(false) }
        .onHover { hovering = $0 }
    }

    private var tiers: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider().padding(.bottom, 3)
            HStack {
                Text(badge.series)
                Spacer()
                Text(badge.currentValue(progress.value))
            }
            .font(reviewFont(10.5)).foregroundStyle(palette.secondary)
            LazyVGrid(columns: [GridItem(names.count == 1 ? .flexible() : .adaptive(minimum: 170),
                                         spacing: 14)], spacing: 5) {
                ForEach(names.indices, id: \.self) { index in
                    let current = index == progress.current
                    let achieved = index <= (progress.current ?? -1)
                    let requirement = badge.tierRequirement(index)
                    HStack(spacing: 5) {
                        Image(systemName: achieved ? "checkmark" : "circle")
                            .font(reviewFont(10, .semibold)).foregroundStyle(achieved ? tint : palette.tertiary)
                            .frame(width: 12)
                            .accessibilityLabel(achieved ? L("已达成") : L("尚未达成"))
                        Text(names[index]).font(reviewFont(11, current ? .semibold : .medium))
                            .lineLimit(1).help(names[index])
                        if current, names.count > 1 { tag(L("当前"), tint: tint) }
                        Spacer(minLength: 2)
                        Text(requirement).font(reviewFont(10.5)).foregroundStyle(palette.secondary)
                            .lineLimit(1).fixedSize(horizontal: names.count > 1, vertical: false)
                            .help(requirement)
                    }
                    .padding(.horizontal, 4).padding(.vertical, 3)
                    .background(current ? tint.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
    }

    private func tag(_ text: String, tint: Color) -> some View {
        Text(text).font(reviewFont(9.5, .semibold)).foregroundStyle(tint)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 3))
            .fixedSize()
    }
}

private struct WrappedMeter: View {
    let fraction: Double
    let tint: Color
    let height: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(PopoverPalette(scheme: scheme).sunken)
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: geometry.size.width * fraction)
                }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

private func reviewFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: Theme.fontSize(size), weight: weight)
}

private extension WrappedBadge {
    func tierID(_ index: Int) -> String { "\(rawValue):\(index)" }

    var names: [String] {
        switch self {
        case .tokens: [L("亿级玩家"), L("十亿先生"), L("百亿先生"), L("千亿先生"), L("万亿先生")]
        case .cost: [L("破百刀"), L("破千刀"), L("破万刀"), L("十万刀")]
        case .streak: [L("坚持"), L("铁人"), L("百日筑基"), L("全年无休")]
        case .tenure: [L("常客"), L("元老"), L("一周年")]
        case .burst: [L("加班日"), L("爆肝日"), L("通宵达旦")]
        case .record: [L("小有突破"), L("纪录收割机"), L("破纪录狂魔")]
        case .multitask: [L("多面手"), L("多线作战"), L("八爪鱼")]
        case .projects: [L("广撒网"), L("项目收藏家"), L("百项目")]
        case .tools: [L("尝鲜"), L("全家桶"), L("工具控")]
        case .models: [L("识货"), L("模型收藏家"), L("模型图鉴")]
        case .loop: ["Loop Engineering", L("Loop 滴神")]
        case .devices: [L("双开"), L("机房")]
        case .nightowl: [L("夜猫子")]
        case .earlybird: [L("早起鸟")]
        case .weekend: [L("周末战士")]
        case .perpetual: [L("永动机")]
        case .focused: [L("专一")]
        case .newyear: [L("跨年不打烊")]
        }
    }

    var series: String {
        switch self {
        case .tokens: L("Token 里程碑")
        case .cost: L("花费里程碑")
        case .streak: L("连续打卡")
        case .tenure: L("资历")
        case .burst: L("单日爆发")
        case .record: L("破纪录")
        case .multitask: L("多线作战")
        case .projects: L("项目广度")
        case .tools: L("工具全家桶")
        case .models: L("模型收藏家")
        case .loop: "Loop"
        case .devices: L("多机协同")
        default: L("单项勋章")
        }
    }

    var icon: String {
        switch self {
        case .tokens: "diamond"
        case .cost: "dollarsign.circle"
        case .streak: "flame"
        case .tenure: "calendar"
        case .burst: "bolt"
        case .record: "trophy"
        case .multitask: "square.grid.2x2"
        case .projects: "folder"
        case .tools: "wrench.and.screwdriver"
        case .models: "cpu"
        case .loop: "repeat"
        case .devices: "desktopcomputer"
        case .nightowl: "moon.stars"
        case .earlybird: "sunrise"
        case .weekend: "calendar.badge.clock"
        case .perpetual: "clock"
        case .focused: "scope"
        case .newyear: "sparkles"
        }
    }

    func tint(_ scheme: ColorScheme) -> Color {
        let colors: (light: UInt32, dark: UInt32) = switch self {
        case .tokens, .record: (0x794a00, 0xfcc86d)
        case .cost: (0x125f30, 0x5cdb8d)
        case .streak, .burst: (0x9f2b1b, 0xff9a84)
        case .tenure, .newyear: (0x9d1852, 0xf79dc8)
        case .multitask, .projects, .tools, .devices, .focused: (0x1d50aa, 0x8abbff)
        default: (0x692bb9, 0xc6a5ff)
        }
        let rgb = scheme == .dark ? colors.dark : colors.light
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    func amount(_ value: Double) -> String {
        let integer = Int(value.rounded(.up))
        let count = Fmt.grouped(integer)
        switch self {
        case .tokens, .burst:
            if L10n.isChinese {
                if value >= 1_000_000_000_000 {
                    return L("%@ 万亿", Fmt.credits(value / 1_000_000_000_000))
                }
                if value >= 100_000_000 {
                    return L("%@亿", Fmt.credits(value / 100_000_000))
                }
            }
            return Fmt.human(integer)
        case .cost:
            if value.rounded() == value { return "$" + count }
            return value.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
        case .streak, .tenure, .loop: return L("%@ 天", count)
        case .record: return L("%@ 次", count)
        case .projects, .multitask: return L("%@ 个项目", count)
        case .models: return L("%@ 个模型", count)
        case .tools: return L("%@ 种工具", count)
        case .devices: return L("%@ 台设备", count)
        case .perpetual: return L("%@ / 24 时段", count)
        case .newyear: return value > 0 ? L("已达成") : L("尚未达成")
        default: return Fmt.credits((value * 10).rounded() / 10) + "%"
        }
    }

    func currentValue(_ value: Double) -> String {
        switch self {
        case .tokens, .cost, .tenure, .projects: L("累计 %@", amount(value))
        case .streak, .loop: L("最长 %@", amount(value))
        case .burst: L("单日最高 %@", amount(value))
        case .record: L("刷新 %@", amount(value))
        case .multitask: L("单日 %@", amount(value))
        case .tools, .models: L("已用 %@", amount(value))
        case .devices: L("同步 %@", amount(value))
        case .newyear: amount(value)
        default: L("当前 %@", amount(value))
        }
    }

    func tierRequirement(_ index: Int) -> String {
        let target = amount(thresholds[index])
        switch self {
        case .burst, .multitask: return L("单日 %@", target)
        case .record: return L("刷新 %@", target)
        case .devices: return L("同步 %@", target)
        case .loop: return L("连续 %@ · 24h", target)
        default: return thresholds.count == 1 ? condition(index) : target
        }
    }

    func condition(_ index: Int) -> String {
        let amount = amount(thresholds[index])
        return switch self {
        case .tokens: L("累计消耗 %@ Token", amount)
        case .cost: L("累计花费达 %@", amount)
        case .streak: L("连续使用 %@", amount)
        case .tenure: L("累计活跃 %@", amount)
        case .burst: L("单日消耗 %@ Token", amount)
        case .record: L("单日最高纪录刷新 %@", amount)
        case .multitask: L("单日活跃 %@", amount)
        case .projects: L("累计参与 %@", amount)
        case .tools: L("使用 %@", amount)
        case .models: L("调用 %@", amount)
        case .loop: L("连续 %@ 24 小时都有活跃", amount)
        case .devices: L("同步 %@", amount)
        case .nightowl: L("凌晨 0–6 点占 ≥5%")
        case .earlybird: L("清晨 5–9 点占 ≥12%")
        case .weekend: L("周末占 ≥30%")
        case .perpetual: L("24 个时段都有活跃")
        case .focused: L("主项目占 ≥50%")
        case .newyear: L("1 月 1 日 0 点有用量")
        }
    }

    func description(_ value: Double, project: String?) -> String {
        let amount = amount(value)
        return switch self {
        case .tokens: L("累计消耗 %@ Token", amount)
        case .cost: L("累计花费 ≈ %@", amount)
        case .streak: L("最长连续打卡 %@", amount)
        case .tenure: L("累计活跃 %@", amount)
        case .burst: L("单日最高 %@ Token", amount)
        case .record: L("单日纪录已刷新 %@", amount)
        case .multitask: L("单日同时推进 %@", amount)
        case .projects: L("累计参与 %@", amount)
        case .tools: L("已使用 %@", amount)
        case .models: L("已调用 %@", amount)
        case .loop: L("连续 %@ 24 小时都有活跃", amount)
        case .devices: L("已同步 %@", amount)
        case .nightowl: L("凌晨 0–6 点用量占 %@", amount)
        case .earlybird: L("清晨 5–9 点用量占 %@", amount)
        case .weekend: L("周末用量占 %@", amount)
        case .perpetual: L("24 个时段均有活跃")
        case .focused: L("主项目 %@ 占 %@", project ?? "—", amount)
        case .newyear: L("曾在 1 月 1 日 0 点活跃")
        }
    }

    func hint(_ progress: Progress, next: Int) -> String {
        switch self {
        case .nightowl, .earlybird, .weekend, .focused:
            L("当前 %@ · 还差 %@", amount(progress.value), amount(progress.remaining))
        case .perpetual: L("已点亮 %@", amount(progress.value))
        case .newyear: L("尚未达成")
        default: L("距「%@」还差 %@", names[next], amount(progress.remaining))
        }
    }
}
