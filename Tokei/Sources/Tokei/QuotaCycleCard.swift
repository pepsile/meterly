import SwiftUI

struct QuotaCycleCard: View {
    let cycle: QuotaCycle
    let tint: Color
    let deviceKey: String?
    @State private var expanded = false
    @AppStorage(SubscriptionQuotaPresentation.decimalKey) private var quotaDecimal = false
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

    private var title: String {
        if cycle.tool == "antigravity" {
            return ["Antigravity", cycle.window_title.map(L10n.data)].compactMap { $0 }.joined(separator: " · ")
        }
        let name = cycle.tool == "claude" ? "Claude Code" : "Codex"
        return cycle.isMonthly ? L("%@ 月额度", name) : L("%@ 周额度", name)
    }

    private var usageTitle: String {
        guard let deviceKey else { return L("已用 Token") }
        return deviceKey == DeviceScope.localLedgerKey ? L("本机本周期已用") : L("%@ 本周期已用", deviceKey)
    }

    private var usage: String {
        (cycle.approx ? "≈ " : "") + Fmt.human(cycle.tokens) + (deviceKey == nil ? "" : " Token")
    }

    private var referenceHelp: String {
        usedCost == nil ? L("匀速参考按本周期已过时间计算。")
            : L("匀速参考按本周期已过时间计算。金额为 API 估价，不代表订阅实付。")
    }

    private func dollars(_ value: Double, digits: Int = 2) -> String {
        if value > 0 && value < 0.005 { return "<$0.01" }
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: Locale(identifier: "en_US"))
        return value.formatted(format.precision(.fractionLength(digits)))
    }

    private var usedCost: String? {
        guard let cost = cycle.cost, cost.isFinite, cost >= 0 else { return nil }
        return dollars(cost)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = Int(context.date.timeIntervalSince1970)
            let pace = cycle.used_pct.flatMap { used -> QuotaPace? in
                guard cycle.projection_available != false else { return nil }
                return QuotaPace(start: cycle.start, end: cycle.end, now: now, used: used,
                                 tokens: cycle.tokens, capacity: cycle.projectedTotal)
            }
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 8) {
                    Circle().fill(tint).frame(width: 8, height: 8)
                    Text(title).font(.system(size: Theme.fontSize(14), weight: .semibold))
                    Spacer()
                    Label(now >= cycle.end ? L("已重置") : L("%@ 后回满", Fmt.countdown(cycle.end)), systemImage: "clock")
                        .font(.system(size: Theme.fontSize(12))).foregroundStyle(palette.secondary)
                }
                if let pace {
                    HStack(spacing: 25) {
                        ring(pace)
                        gauge(pace)
                    }
                    Divider()
                }
                Button { expanded.toggle() } label: {
                    HStack(spacing: 14) {
                        metric(usageTitle, usage)
                        if let left = pace?.remaining, let daily = pace?.daily {
                            Divider().frame(height: 36)
                            metric(L("预计剩余"), Fmt.human(left))
                            Divider().frame(height: 36)
                            metric(L("每日预算"), Fmt.human(daily))
                        } else if pace == nil, let cost = usedCost {
                            metric(L("API 估价"), "≈ " + cost)
                        }
                        HStack(spacing: 4) {
                            Text(L("明细"))
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        }.font(.system(size: Theme.fontSize(12))).foregroundStyle(palette.accent).fixedSize()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? L("收起明细") : L("展开明细"))
                if expanded { details(pace) }
            }
            .monospacedDigit()
        }
    }

    private func ring(_ pace: QuotaPace) -> some View {
        let remaining = 100 - pace.used
        let value = SubscriptionQuotaPresentation.number(remaining, key: cycle.window_id ?? (cycle.tool + "Week"),
                                                         reset: cycle.end, decimal: quotaDecimal) + "%"
        return ZStack {
            Circle().stroke(palette.rule, lineWidth: 9)
            Circle().trim(from: 0, to: remaining / 100)
                .stroke(AngularGradient(colors: [tint.opacity(0.72), tint], center: .center), lineWidth: 9)
                .rotationEffect(.degrees(-90))
            VStack(spacing: 1) {
                Text(value).font(.system(size: Theme.fontSize(21), weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(L("剩余额度")).font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(palette.secondary).lineLimit(2).minimumScaleFactor(0.8)
            }.frame(width: 74).multilineTextAlignment(.center)
        }
        .frame(width: 91, height: 91).padding(5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("剩余额度")).accessibilityValue(value)
    }

    private func gauge(_ pace: QuotaPace) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text(L("已用")).fontWeight(.medium)
                Text(QuotaPace.percentage(pace.used))
                    .font(.system(size: Theme.fontSize(21), weight: .bold, design: .rounded))
                if let cost = usedCost {
                    Text("≈ " + cost).font(.system(size: Theme.fontSize(14))).foregroundStyle(palette.secondary)
                        .help(L("按 API 价估算；缺少完整明细时，周期首尾按 token 占比分摊"))
                }
                Spacer(minLength: 2)
                status(pace)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            QuotaPaceBar(pace: pace, tint: tint, palette: palette)
                .frame(height: 22)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("匀速参考"))
                .accessibilityValue(QuotaPace.percentage(pace.elapsed))
                .help(referenceHelp)
            if let full = cycle.projectedCost {
                let amount = dollars(full, digits: full < 1 ? 2 : 0)
                Text(L("满额 API 估价 ≈ %@", amount))
                    .font(.system(size: Theme.fontSize(12)))
                    .foregroundStyle(palette.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private func status(_ pace: QuotaPace) -> some View {
        let label: String
        let symbol: String
        let color: Color
        switch pace.status {
        case .exhausted:
            (label, symbol, color) = (L("已用尽"), "exclamationmark.circle", .red)
        case .early, .imminent:
            if case .early(let end) = pace.status {
                label = L("预计 %@ 后用尽", Fmt.countdown(end))
            } else {
                label = L("即将用尽")
            }
            symbol = "exclamationmark.triangle"
            color = scheme == .dark ? .orange : Color(red: 0.67, green: 0.30, blue: 0.02)
        case .onPace:
            (label, symbol, color) = (L("与时间进度一致"), "checkmark.circle", palette.ok)
        case .withinBudget:
            (label, symbol, color) = (L("预计可用到重置"), "checkmark.circle", palette.ok)
        }
        return HStack(spacing: 4) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(label)
        }
        .font(.system(size: Theme.fontSize(11.5), weight: .medium))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .foregroundStyle(color).background(color.opacity(0.11), in: Capsule())
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.system(size: Theme.fontSize(11.5))).foregroundStyle(palette.secondary)
                .lineLimit(1).truncationMode(.middle).help(name)
            Text(value).font(.system(size: Theme.fontSize(18), weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func details(_ pace: QuotaPace?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack {
                Text(L("本期已用 %@ Token", (cycle.approx ? "≈ " : "") + Fmt.grouped(cycle.tokens)))
                Spacer()
                if pace != nil, let total = cycle.projectedTotal {
                    Text(L("预计满额 %@ Token", Fmt.human(total)))
                }
            }
            let devices = cycle.deviceBreakdown
            if devices.count > 1 {
                ForEach(devices, id: \.name) { device in
                    HStack(spacing: 12) {
                        Text(L10n.data(device.name)).lineLimit(1).truncationMode(.middle)
                            .frame(width: 140, alignment: .leading).help(L10n.data(device.name))
                        InsightBar(value: Double(device.tokens), maximum: Double(cycle.tokens), color: tint, height: 6)
                        Text(Fmt.human(device.tokens)).fontWeight(.medium)
                            .frame(width: 86, alignment: .trailing)
                    }
                }
            }
            if pace != nil {
                Text(referenceHelp)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.font(.system(size: Theme.fontSize(12))).foregroundStyle(palette.secondary)
    }
}

private struct QuotaPaceBar: View {
    let pace: QuotaPace
    let tint: Color
    let palette: PopoverPalette

    var body: some View {
        Canvas { context, size in
            let used = size.width * pace.used / 100
            let target = size.width * pace.elapsed / 100
            let track = CGRect(x: 0, y: 5, width: size.width, height: 12)
            let capsule = Path(roundedRect: track, cornerRadius: 6)
            context.fill(capsule, with: .color(palette.rule))
            context.drawLayer { layer in
                layer.clip(to: capsule)
                let fill = CGRect(x: 0, y: track.minY, width: used, height: track.height)
                layer.fill(Path(roundedRect: fill, cornerRadius: 6),
                           with: .linearGradient(Gradient(colors: [tint.opacity(0.75), tint]), startPoint: .zero,
                                                 endPoint: CGPoint(x: used, y: 0)))
                let gap = CGRect(x: min(target, used), y: track.minY, width: abs(target - used), height: track.height)
                layer.clip(to: Path(gap))
                let ahead = used > target
                layer.fill(Path(gap), with: .color(ahead ? .orange : tint.opacity(0.12)))
                var stripes = Path()
                for x in stride(from: gap.minX - 8, to: gap.maxX, by: 6) {
                    stripes.move(to: CGPoint(x: x, y: track.maxY))
                    stripes.addLine(to: CGPoint(x: x + 7, y: track.minY))
                }
                layer.stroke(stripes, with: .color(ahead ? .white.opacity(0.45) : tint.opacity(0.5)), lineWidth: 2)
            }
            let needle = Path(roundedRect: CGRect(x: target - 1, y: 2, width: 2, height: 18), cornerRadius: 1)
            context.stroke(needle, with: .color(palette.surface), lineWidth: 3)
            context.fill(needle, with: .color(palette.primary))
            var diamond = Path()
            diamond.move(to: CGPoint(x: target, y: 0))
            diamond.addLine(to: CGPoint(x: target + 5, y: 5))
            diamond.addLine(to: CGPoint(x: target, y: 10))
            diamond.addLine(to: CGPoint(x: target - 5, y: 5))
            diamond.closeSubpath()
            context.fill(diamond, with: .color(palette.primary))
        }
    }
}
