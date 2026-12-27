import SwiftUI

struct WrappedView: View {
    @Environment(\.displayMoney) private var money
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
            (L("累计 Token"), BadgeLabels(badge: .tokens, money: money).amount(Double(review.totalTokens)),
             sessionCount.map { L("%@ 次会话", Fmt.grouped($0)) }),
            (L("≈累计花费"), money.text(review.totalCost, review.nativeCost), nil),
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
        let locked = all.filter { progress[$0]?.unlocked != true }
        let fraction = all.isEmpty ? 0 : Double(unlocked.count) / Double(all.count)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(L("勋章"))
                    .font(reviewFont(13, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("\(unlocked.count) / \(all.count)")
                    .font(reviewFont(10.5, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(palette.sunken, in: Capsule())
                    .accessibilityLabel(L("已解锁 %@ / %@", String(unlocked.count), String(all.count)))
                Spacer(minLength: 8)
                HStack(spacing: 7) {
                    GeometryReader { geo in
                        Capsule().fill(palette.sunken)
                            .overlay(alignment: .leading) {
                                Capsule()
                                    .fill(LinearGradient(
                                        colors: [WrappedBadge.multitask.tint(scheme),
                                                 WrappedBadge.models.tint(scheme)],
                                        startPoint: .leading, endPoint: .trailing))
                                    .frame(width: geo.size.width * fraction)
                            }
                    }
                    .frame(width: 68, height: 4)
                    .accessibilityHidden(true)
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(reviewFont(10.5))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondary)
                }
            }
            .padding(.horizontal, 2)
            if !unlocked.isEmpty {
                badgeGrid(unlocked, progress: progress, seen: seen)
            }
            if !locked.isEmpty {
                HStack(spacing: 8) {
                    Text(L("待解锁 · %@", String(locked.count)))
                        .font(reviewFont(11, .semibold))
                        .foregroundStyle(palette.tertiary)
                        .fixedSize()
                    Rectangle()
                        .fill(palette.rule)
                        .frame(height: 0.75)
                }
                .padding(.top, unlocked.isEmpty ? 0 : 5)
                .padding(.horizontal, 2)
                badgeGrid(locked, progress: progress, seen: seen)
            }
        }
    }

    private func badgeGrid(_ badges: [WrappedBadge], progress: [WrappedBadge: WrappedBadge.Progress],
                           seen: Set<String>) -> some View {
        VStack(spacing: 9) {
            ForEach(badgeRows(badges), id: \.self) { row in
                HStack(alignment: .top, spacing: 9) {
                    ForEach(row) { badge in
                        if let state = progress[badge] {
                            WrappedBadgeCard(badge: badge, progress: state, open: badge == expanded,
                                             fresh: isFresh(badge, state: state, seen: seen),
                                             topProject: review.topProject, width: width) {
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
                                Text(BadgeLabels(badge: .tokens, money: money).amount(Double(peak.tokens))).font(reviewFont(12, .semibold))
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
    let width: CGFloat
    let toggle: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }
    private var tint: Color { progress.unlocked ? badge.tint(scheme) : palette.tertiary }
    @Environment(\.displayMoney) private var money
    private var labels: BadgeLabels { BadgeLabels(badge: badge, money: money) }
    private var names: [String] { labels.names }
    private var isMax: Bool { progress.unlocked && progress.next == nil }
    private var isSingle: Bool { names.count == 1 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let name = names[progress.current ?? 0]
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: 0) {
                    topRow(name: name)
                    if progress.unlocked {
                        metricRow
                            .padding(.top, 9)
                    } else {
                        let condition = labels.condition(0)
                        Text(condition)
                            .font(reviewFont(10.5))
                            .foregroundStyle(palette.tertiary)
                            .lineLimit(1)
                            .help(condition)
                            .padding(.top, 6)
                    }
                    Spacer(minLength: 8)
                    footerRow
                }
                .padding(.horizontal, 12)
                .padding(.top, 11)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, minHeight: progress.unlocked ? 98 : 86, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? L("收起档位") : L("展开档位"))
            if open { tiers }
        }
        .background { cardBackground(shape) }
        .overlay { cardBorder(shape).allowsHitTesting(false) }
        .onHover { hovering = $0 }
    }

    private func topRow(name: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: badge.icon)
                .font(reviewFont(13, .semibold))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(
                    progress.unlocked
                        ? tint.opacity(scheme == .dark ? 0.16 : 0.12)
                        : palette.sunken,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .accessibilityHidden(true)
            Text(name)
                .font(reviewFont(12.5, .semibold))
                .foregroundStyle(progress.unlocked ? palette.primary : palette.secondary)
                .lineLimit(1)
                .help(name)
            if fresh { tag(L("新"), tint: tint) }
            Spacer(minLength: 4)
            if progress.unlocked {
                tierIndicator
            }
        }
    }

    @ViewBuilder
    private var tierIndicator: some View {
        if isSingle {
            Image(systemName: "checkmark")
                .font(reviewFont(8.5, .bold))
                .foregroundStyle(tint)
                .frame(width: 15, height: 15)
                .background(tint.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
        } else {
            let current = progress.current ?? -1
            HStack(spacing: 3) {
                ForEach(names.indices, id: \.self) { idx in
                    Circle()
                        .fill(idx <= current ? tint : Color.primary.opacity(scheme == .dark ? 0.16 : 0.14))
                        .frame(width: 4.5, height: 4.5)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private var metricRow: some View {
        let valueText = labels.metricValue(progress.value)
        let unitText = labels.metricUnit(project: topProject)
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(valueText)
                .font(.system(size: Theme.fontSize(16.5), weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .help(labels.description(progress.value, project: topProject))
            Text(unitText)
                .font(reviewFont(10.5, .medium))
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .help(unitText)
        }
    }

    private var footerRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let next = progress.next {
                let fillTint = progress.unlocked ? tint : palette.tertiary.opacity(0.65)
                WrappedMeter(fraction: progress.fraction, tint: fillTint,
                             gradient: progress.unlocked, height: 3)
                HStack(spacing: 6) {
                    let hint = labels.compactHint(progress, next: next)
                    Text(hint)
                        .font(reviewFont(10))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondary)
                        .lineLimit(1)
                        .help(hint)
                    Spacer(minLength: 4)
                    if progress.fraction > 0 {
                        Text("\(Int((progress.fraction * 100).rounded()))%")
                            .font(reviewFont(10, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(progress.unlocked ? tint : palette.secondary)
                            .fixedSize()
                    }
                }
            } else {
                WrappedMeter(fraction: 1, tint: tint.opacity(0.75), gradient: true, height: 3)
                HStack(spacing: 6) {
                    Text(isSingle ? L("已达成") : L("已满级"))
                        .font(reviewFont(10, .medium))
                        .foregroundStyle(tint)
                    Spacer(minLength: 4)
                    Text(isSingle ? "✓" : "MAX")
                        .font(reviewFont(10, .semibold))
                        .foregroundStyle(tint)
                        .fixedSize()
                }
            }
        }
    }

    @ViewBuilder
    private func cardBackground(_ shape: RoundedRectangle) -> some View {
        if progress.unlocked {
            let startOpacity = isMax ? (scheme == .dark ? 0.17 : 0.125) : (scheme == .dark ? 0.13 : 0.085)
            let endOpacity = isMax ? (scheme == .dark ? 0.035 : 0.025) : (scheme == .dark ? 0.025 : 0.015)
            ZStack(alignment: .topTrailing) {
                Theme.mainPanelSurface(scheme)
                LinearGradient(colors: [tint.opacity(startOpacity), tint.opacity(endOpacity), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                // Oversized subtle watermark matching PanelCardSurface's visual language.
                Image(systemName: badge.icon)
                    .font(.system(size: open ? 48 : 52, weight: .regular))
                    .foregroundStyle(tint)
                    .opacity(scheme == .dark ? (open ? 0.065 : 0.08) : (open ? 0.05 : 0.065))
                    .offset(x: open ? -16 : 8, y: open ? 10 : 22)
                    .accessibilityHidden(true)
            }
            .clipShape(shape)
        } else {
            shape.fill(hovering || open ? Theme.mainPanelSurface(scheme) : palette.sunken)
        }
    }

    @ViewBuilder
    private func cardBorder(_ shape: RoundedRectangle) -> some View {
        if progress.unlocked {
            let opacity = open ? 0.52 : hovering ? 0.44 : (isMax ? (scheme == .dark ? 0.36 : 0.30) : (scheme == .dark ? 0.26 : 0.20))
            shape.strokeBorder(tint.opacity(opacity), lineWidth: 1)
        } else if hovering || open {
            shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.18 : 0.14), lineWidth: 1)
        } else {
            shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.14 : 0.12),
                               style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }

    private var tiers: some View {
        let nodeColumns = max(1, min(names.count, width > 520 ? names.count : 3))
        return VStack(alignment: .leading, spacing: 9) {
            Divider().overlay(palette.rule)
            HStack {
                Text(badge.series)
                Spacer()
                Text(progress.unlocked ? labels.currentValue(progress.value) : labels.hint(progress, next: progress.next ?? 0))
                    .monospacedDigit()
            }
            .font(reviewFont(10.5))
            .foregroundStyle(palette.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: nodeColumns), spacing: 7) {
                ForEach(names.indices, id: \.self) { index in
                    let isCurrent = index == progress.current
                    let achieved = index <= (progress.current ?? -1)
                    let requirement = labels.tierRequirement(index)
                    let nodeShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(names[index])
                                .font(reviewFont(11, achieved ? .semibold : .medium))
                                .foregroundStyle(achieved ? palette.primary : palette.secondary)
                                .lineLimit(1)
                                .help(names[index])
                            Spacer(minLength: 2)
                            if achieved {
                                Image(systemName: "checkmark")
                                    .font(reviewFont(8, .bold))
                                    .foregroundStyle(scheme == .dark ? Color(red: 0.09, green: 0.09, blue: 0.11) : .white)
                                    .frame(width: 13, height: 13)
                                    .background(tint, in: Circle())
                                    .accessibilityLabel(L("已达成"))
                            } else {
                                Circle()
                                    .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.20 : 0.16), lineWidth: 1.4)
                                    .frame(width: 13, height: 13)
                                    .accessibilityLabel(L("尚未达成"))
                            }
                        }
                        HStack(spacing: 4) {
                            Text(requirement)
                                .font(reviewFont(10))
                                .monospacedDigit()
                                .foregroundStyle(palette.secondary)
                                .lineLimit(1)
                                .help(requirement)
                            Spacer(minLength: 2)
                            if isCurrent, names.count > 1 {
                                tag(L("当前"), tint: tint)
                            }
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        isCurrent ? tint.opacity(scheme == .dark ? 0.15 : 0.11)
                        : achieved ? tint.opacity(scheme == .dark ? 0.08 : 0.055)
                        : palette.sunken,
                        in: nodeShape
                    )
                    .overlay {
                        nodeShape.strokeBorder(
                            isCurrent ? tint.opacity(0.42)
                            : achieved ? tint.opacity(0.18)
                            : palette.rule,
                            lineWidth: 1
                        )
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 11)
    }

    private func tag(_ text: String, tint: Color) -> some View {
        Text(text).font(reviewFont(8.5, .semibold)).foregroundStyle(tint)
            .padding(.horizontal, 4.5).padding(.vertical, 1)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
    }
}

private struct WrappedMeter: View {
    let fraction: Double
    let tint: Color
    var gradient = false
    let height: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.09 : 0.075))
                .overlay(alignment: .leading) {
                    if gradient {
                        Capsule()
                            .fill(LinearGradient(colors: [tint.opacity(0.65), tint],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: geometry.size.width * fraction)
                    } else {
                        Capsule().fill(tint).frame(width: geometry.size.width * fraction)
                    }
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
        // Airy palette aligned with Meterly's main panel cards (amber / emerald / coral / sky / lavender).
        let colors: (light: UInt32, dark: UInt32) = switch self {
        case .tokens, .record: (0xd98218, 0xf7be58)
        case .cost: (0x1f9d57, 0x57d68d)
        case .streak, .tenure, .burst, .newyear: (0xdd6547, 0xf08a6c)
        case .multitask, .projects, .tools, .devices, .focused: (0x3178e8, 0x6cb0ff)
        default: (0x7e5ce6, 0xb497ff)
        }
        let rgb = scheme == .dark ? colors.dark : colors.light
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

/// Cost milestones retain their USD thresholds regardless of display currency.
private struct BadgeLabels {
    let badge: WrappedBadge
    let money: DisplayMoney
    var names: [String] {
        guard badge == .cost, money.currency == .cny, money.rate != nil else { return badge.names }
        return badge.thresholds.map { money.format(money.amount($0), digits: 0) }
    }

    func metricValue(_ value: Double) -> String {
        switch badge {
        case .cost where value >= 1_000:
            return money.format(money.amount(value), digits: 0)
        case .projects, .tools, .models, .devices:
            return Fmt.grouped(Int(value.rounded(.up)))
        case .perpetual:
            return "\(Int(value.rounded(.up))) / 24"
        case .newyear:
            return value > 0 ? "01-01" : "—"
        default:
            return amount(value)
        }
    }

    func metricUnit(project: String?) -> String {
        switch badge {
        case .tokens: return "Token"
        case .cost: return L("累计花费")
        case .streak: return L("最长连续")
        case .tenure: return L("累计活跃")
        case .burst: return L("单日峰值")
        case .record: return L("刷新纪录")
        case .multitask: return L("单日并行")
        case .projects: return L("累计项目")
        case .tools: return L("已用工具")
        case .models: return L("已调模型")
        case .loop: return L("连续 24h")
        case .devices: return L("同步设备")
        case .nightowl: return L("凌晨 0–6 点")
        case .earlybird: return L("清晨 5–9 点")
        case .weekend: return L("周末占比")
        case .perpetual: return L("全时段点亮")
        case .focused: return project ?? L("主项目占比")
        case .newyear: return L("跨年活跃")
        }
    }

    func amount(_ value: Double) -> String {
        let integer = Int(value.rounded(.up))
        let count = Fmt.grouped(integer)
        switch badge {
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
            return money.format(money.amount(value), digits: value.rounded() == value ? 0 : 2)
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
        switch badge {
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
        let target = amount(badge.thresholds[index])
        switch badge {
        case .burst, .multitask: return L("单日 %@", target)
        case .record: return L("刷新 %@", target)
        case .devices: return L("同步 %@", target)
        case .loop: return L("连续 %@ · 24h", target)
        default: return badge.thresholds.count == 1 ? condition(index) : target
        }
    }

    func condition(_ index: Int) -> String {
        let amount = amount(badge.thresholds[index])
        return switch badge {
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
        return switch badge {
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

    func compactHint(_ progress: WrappedBadge.Progress, next: Int) -> String {
        switch badge {
        case .nightowl, .earlybird, .weekend, .focused, .perpetual, .newyear:
            return hint(progress, next: next)
        default:
            if !progress.unlocked {
                return L("当前 %@ · 还差 %@", amount(progress.value), amount(progress.remaining))
            }
            return L("→ %@ · 差 %@", names[next], amount(progress.remaining))
        }
    }

    func hint(_ progress: WrappedBadge.Progress, next: Int) -> String {
        switch badge {
        case .nightowl, .earlybird, .weekend, .focused:
            L("当前 %@ · 还差 %@", amount(progress.value), amount(progress.remaining))
        case .perpetual: L("已点亮 %@", amount(progress.value))
        case .newyear: L("尚未达成")
        default: L("距「%@」还差 %@", names[next], amount(progress.remaining))
        }
    }
}
