import SwiftUI

enum MainPanelLayout: String, CaseIterable, Identifiable {
    case double, single

    static let defaultsKey = "mainPanelLayout"

    var id: String { rawValue }
    var label: String { self == .double ? L("双列") : L("单列") }
    var width: CGFloat { self == .double ? 720 : 360 }
    var columns: Int { self == .double ? 2 : 1 }
}

struct PanelUsageNumbers {
    let tokens: Int
    let sessions: Int
    let hit: Double
    let input: Int
    let output: Int
    let cacheRead: Int
    var cacheWrite = 0
    var reasoning = 0
    var inclusiveIO = false
    let cost: String
    let perf: PerfStat?

    func metricTokens(_ value: Int) -> String { tokens > 0 ? Fmt.human(value) : "—" }
}

struct PanelModelRow: Identifiable {
    let id: String
    let name: String
    let cost: String
    let perf: PerfModelStat?
    let usage: ModelUsageBreakdown

    var speed: Double? { perf.flatMap { $0.n > 0 && $0.tps > 0 ? $0.tps : nil } }
    var ttft: Double? { perf.flatMap { $0.n > 0 ? $0.ttft : nil } }

    init(id: String, name: String, cost: String, perf: PerfStat?, usage: ModelUsageBreakdown) {
        self.id = id
        self.name = name
        self.cost = cost
        self.perf = perf?.model(named: name)
        self.usage = usage
    }
}

struct PanelCardSurface<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var tint: Color?
    var logo: MenuBarProviderLogo?
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(14)
            .background(alignment: .topTrailing) {
                ZStack(alignment: .topTrailing) {
                    Theme.mainPanelSurface(scheme)
                    if let tint {
                        LinearGradient(colors: [tint.opacity(0.16), tint.opacity(0.03)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        if let logo {
                            Canvas { context, size in
                                let scale = size.width / 24
                                let transform = CGAffineTransform(scaleX: scale, y: scale)
                                context.fill(Path(logo.path).applying(transform), with: .color(tint))
                            }
                            .frame(width: 120, height: 120)
                            .opacity(0.08)
                            .offset(x: 18, y: -18)
                            .accessibilityHidden(true)
                        }
                    }
                }
                .clipShape(shape)
            }
            .overlay {
                shape.strokeBorder(tint?.opacity(0.34) ?? Color.primary.opacity(0.10), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

struct PanelCountBadge: View {
    let count: Int
    var tint = Color.primary

    var body: some View {
        Text(count.formatted())
            .font(.system(size: Theme.fontSize(10), weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Theme.panelSecondary)
            .padding(.horizontal, 6)
            .frame(minWidth: 20, minHeight: 20)
            .background(tint.opacity(0.16), in: Capsule())
            .fixedSize()
            .accessibilityLabel(L("%@ 个会话", count))
    }
}

struct PanelUsageHeadline: View {
    let tokens: Int
    let ttft: Double?
    let speed: Double?
    let includesWait: Bool
    var overview = false
    var tint = Color.secondary
    var ttftHelp = ""
    var speedHelp = ""

    var body: some View {
        HStack(spacing: 6) {
            cell("square.stack.3d.up", overview ? L("总 Token") : "Token", Fmt.human(tokens))
            cell("timer", overview ? L("TTFT 中位数") : L("首字 TTFT"),
                 ttft.map(Fmt.seconds) ?? "—", help: ttftHelp)
            cell("gauge.medium", overview ? L("平均速度") : L("输出速度"),
                 speed.map(Fmt.tps) ?? "—", help: speedHelp, showsWait: includesWait)
        }
        .accessibilityElement(children: .contain)
    }

    private func cell(_ icon: String, _ label: String, _ value: String, help: String = "",
                      showsWait: Bool = false) -> some View {
        let parts = value.split(separator: " ", maxSplits: 1)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(label + (showsWait ? " · " + L("含等待") : ""))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .font(.system(size: Theme.fontSize(11), weight: .medium))
            .foregroundStyle(Theme.panelTertiary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(parts.first.map(String.init) ?? value)
                    .font(.system(size: Theme.fontSize(overview ? 26 : 21), weight: .bold))
                    .foregroundStyle(Theme.panelPrimary)
                if parts.count == 2 {
                    Text(String(parts[1]))
                        .font(.system(size: Theme.fontSize(10.5), weight: .medium))
                        .foregroundStyle(Theme.panelSecondary)
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .help(help)
    }
}

struct PanelModelTable: View {
    let models: [PanelModelRow]
    let reserveModels: [PanelModelRow]
    let tint: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Set<String>

    private let spacing: CGFloat = 6
    // Keep the numeric tracks stable so larger type still has room for model names.
    private let ttftWidth: CGFloat = 36
    private let speedWidth: CGFloat = 32
    private let tokenWidth: CGFloat = 50
    private let costWidth: CGFloat = 62

    init(models: [PanelModelRow], reserveModels: [PanelModelRow], tint: Color, initiallyExpanded: String? = nil) {
        self.models = models
        self.reserveModels = reserveModels
        self.tint = tint
        _expanded = State(initialValue: Set(initiallyExpanded.map { [$0] } ?? []))
    }

    var body: some View {
        if !models.isEmpty || !reserveModels.isEmpty {
            let maxTokens = max(1, (models + reserveModels).map(\.usage.tokens).max() ?? 0)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: spacing) {
                    leadingCell { Text(L("模型")) }
                    heading("TTFT", width: ttftWidth)
                    heading("tok/s", width: speedWidth)
                    heading("Token", width: tokenWidth)
                    heading(L("花费"), width: costWidth)
                }
                .font(.system(size: Theme.fontSize(10.5)))
                .foregroundStyle(Theme.panelTertiary)
                .accessibilityHidden(true)

                ForEach(models) { model in
                    row(model, key: model.id, maxTokens: maxTokens)
                }
                if !reserveModels.isEmpty {
                    Text("Reserve")
                        .font(.system(size: Theme.fontSize(10.5), weight: .medium))
                        .foregroundStyle(Theme.panelTertiary)
                    ForEach(reserveModels) { model in
                        row(model, key: "reserve:\(model.id)", maxTokens: maxTokens)
                    }
                }
            }
            .monospacedDigit()
            .foregroundStyle(Theme.panelPrimary)
        }
    }

    private func row(_ model: PanelModelRow, key: String, maxTokens: Int) -> some View {
        let isExpanded = expanded.contains(key)
        let name = L10n.data(model.name)
        let ttft = model.ttft.map(Fmt.seconds) ?? "—"
        let speed = model.speed.map { Fmt.tps($0).replacingOccurrences(of: " tok/s", with: "") } ?? "—"
        let tokens = Fmt.human(model.usage.tokens)
        return VStack(alignment: .leading, spacing: 5) {
            Button {
                if isExpanded { expanded.remove(key) } else { expanded.insert(key) }
            } label: {
                HStack(spacing: spacing) {
                    leadingCell {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: Theme.fontSize(8), weight: .semibold))
                                    .foregroundStyle(Theme.panelTertiary)
                                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isExpanded)
                                    .frame(width: 9)
                                    .accessibilityHidden(true)
                                Text(name).lineLimit(1).truncationMode(.middle)
                            }
                            GeometryReader { geometry in
                                Capsule()
                                    .fill(Color.primary.opacity(0.09))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(tint)
                                            .frame(width: geometry.size.width * CGFloat(model.usage.tokens) / CGFloat(maxTokens))
                                    }
                            }
                            .frame(height: 3)
                            .accessibilityHidden(true)
                        }
                    }
                    cell(ttft, width: ttftWidth).fontWeight(.semibold)
                    cell(speed, width: speedWidth).fontWeight(.semibold)
                    cell(tokens, width: tokenWidth).fontWeight(.semibold)
                    costCell(model.cost)
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.system(size: Theme.fontSize(11.5), weight: .medium))
            .accessibilityLabel(name)
            .accessibilityValue(L("%@，TTFT %@，%@ tok/s，%@ Token，花费 %@",
                                  isExpanded ? L("已展开") : L("已收起"), ttft, speed, tokens, model.cost))
            .help(name)

            if isExpanded && !model.usage.lines.isEmpty {
                VStack(spacing: 4) {
                    ForEach(model.usage.lines, content: detailRow)
                }
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(tint.opacity(0.35))
                        .frame(width: 1.5)
                        .padding(.leading, 4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func detailRow(_ line: ModelUsageBreakdown.Line) -> some View {
        let price = line.includedInOutput ? L("计入输出") : line.price.map {
            "$\($0.formatted(.number.grouping(.never).precision(.fractionLength(0...6))))/M"
        } ?? ""
        let cost = line.includedInOutput ? "" : line.cost.map { nativeMoney($0) } ?? "—"
        return HStack(spacing: spacing) {
            leadingCell {
                Text(line.id.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(Theme.panelSecondary)
                    .padding(.leading, 13)
            }
            cell(price, width: ttftWidth + spacing + speedWidth)
                .foregroundStyle(Theme.panelTertiary)
            cell(Fmt.human(line.tokens), width: tokenWidth).fontWeight(.medium)
            costCell(cost)
        }
        .font(.system(size: Theme.fontSize(11)))
        .accessibilityElement(children: .combine)
    }

    private func leadingCell<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func heading(_ value: String, width: CGFloat) -> some View {
        Text(value)
            .fixedSize()
            .frame(width: width, alignment: .trailing)
    }

    private func cell(_ value: String, width: CGFloat) -> some View {
        Text(value)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: width, alignment: .trailing)
    }

    private func costCell(_ value: String) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            let parts = value.components(separatedBy: " + ")
            cell(parts[0], width: costWidth)
            if parts.count > 1 {
                cell("+ " + parts[1], width: costWidth)
            }
        }
        .fontWeight(.regular)
        .foregroundStyle(Theme.panelSecondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value)
        .accessibilityHidden(value.isEmpty)
    }
}

private extension ModelUsageBreakdown.Line.Kind {
    var label: String {
        switch self {
        case .input: L("输入")
        case .output: L("输出")
        case .cacheRead: L("缓存读")
        case .cacheWrite: L("缓存写")
        case .reasoning: L("推理")
        }
    }
}
