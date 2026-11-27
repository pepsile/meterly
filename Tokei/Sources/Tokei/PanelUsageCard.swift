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

    var speed: Double? { perf.flatMap { $0.n > 0 && $0.tps > 0 ? $0.tps : nil } }
    var ttft: Double? { perf.flatMap { $0.n > 0 ? $0.ttft : nil } }

    init(id: String, name: String, cost: String, perf: PerfStat?) {
        self.id = id
        self.name = name
        self.cost = cost
        self.perf = perf?.model(named: name)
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
            cell("timer", overview ? L("平均 TTFT") : L("首字 TTFT"),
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

    var body: some View {
        if !models.isEmpty || !reserveModels.isEmpty {
            let maxSpeed = (models + reserveModels).compactMap(\.speed).max() ?? 0
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 7) {
                GridRow {
                    Text(L("模型")).frame(maxWidth: .infinity, alignment: .leading)
                    Text("TTFT").gridColumnAlignment(.trailing)
                    Text("tok/s").gridColumnAlignment(.trailing)
                    Text(L("花费")).gridColumnAlignment(.trailing)
                }
                .font(.system(size: Theme.fontSize(10.5)))
                .foregroundStyle(Theme.panelTertiary)

                ForEach(models) { model in
                    row(model, maxSpeed: maxSpeed)
                }
                if !reserveModels.isEmpty {
                    GridRow {
                        Text("Reserve")
                            .font(.system(size: Theme.fontSize(10.5), weight: .medium))
                            .foregroundStyle(Theme.panelTertiary)
                            .gridCellColumns(4)
                    }
                    ForEach(reserveModels) { model in
                        row(model, maxSpeed: maxSpeed)
                    }
                }
            }
            .font(.system(size: Theme.fontSize(11.5), weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Theme.panelPrimary)
        }
    }

    private func row(_ model: PanelModelRow, maxSpeed: Double) -> some View {
        GridRow {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.data(model.name))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(L10n.data(model.name))
                GeometryReader { geometry in
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                        .overlay(alignment: .leading) {
                            if let speed = model.speed, maxSpeed > 0 {
                                Capsule().fill(tint)
                                    .frame(width: geometry.size.width * (speed / maxSpeed))
                            }
                        }
                }
                .frame(height: 3)
                .accessibilityHidden(true)
            }
            Text(model.ttft.map(Fmt.seconds) ?? "—")
            Text(model.speed.map { Fmt.tps($0).replacingOccurrences(of: " tok/s", with: "") } ?? "—")
            Text(model.cost)
                .foregroundStyle(Theme.panelSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 94, alignment: .trailing)
                .help(model.cost)
        }
        .accessibilityElement(children: .combine)
    }
}
