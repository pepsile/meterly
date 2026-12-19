import SwiftUI
import Charts

struct InsightBar: View {
    let value: Double?
    let maximum: Double
    let color: Color
    var height: CGFloat = 9

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Color.secondary.opacity(0.12))
                .overlay(alignment: .leading) {
                    if let value, value > 0, maximum > 0 {
                        Capsule().fill(LinearGradient(colors: [color.opacity(0.6), color],
                                                       startPoint: .leading, endPoint: .trailing))
                            .frame(width: proxy.size.width * min(value / maximum, 1))
                    }
                }
        }.frame(height: height).accessibilityHidden(true)
    }
}

struct InsightModels: View {
    let all: [InsightModel]
    let interval: ClosedRange<String>
    @State private var sorting = InsightMetric.speed
    @State private var selection: [String]?
    @State private var expanded = false
    @State private var showDetails = true
    @State private var showTrend = false
    @State private var preferYuan = false
    @State private var hovered: String?
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

    var body: some View {
        let usd = all.contains { $0.stats.dollars != nil }
        let cny = all.contains { $0.stats.yuan != nil }
        let yuan = cny && (!usd || preferYuan)
        let groups = sorting == .speed ? all : sorting.rank(all, yuan: yuan)
        let colors = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1.id, Self.color($0)) })
        let chosen = selection?.compactMap { id in all.first { $0.id == id } } ?? Array(all.prefix(2))
        let ids = chosen.map(\.id)
        let candidates = groups.filter { $0.stats.perf?.ttft != nil }
        let points = candidates.enumerated().compactMap { i, item in
            i < 5 || ids.contains(item.id) || hovered == item.id ? item : nil
        }
        let nameCounts = Dictionary(grouping: groups, by: \.name).mapValues(\.count)
        let maximum = sorting == .cache ? 100 : groups.compactMap { sorting.value($0.stats, yuan: yuan) }.max() ?? 0
        VStack(alignment: .leading, spacing: 10) {
            if points.count == 1, let item = points.first, let perf = item.stats.perf, let delay = perf.ttft {
                Button { toggle(item.id, ids) } label: {
                    HStack(spacing: 10) {
                        Circle().fill(colors[item.id] ?? palette.accent).frame(width: 10, height: 10)
                        Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Text(reportTool(item.tool)).foregroundStyle(palette.secondary)
                        Spacer()
                        Label(String(format: "%.2f s", delay), systemImage: "timer").help(L("首字延迟"))
                        Label(String(format: "%.1f tok/s", perf.tps), systemImage: "speedometer").help(L("输出速度"))
                    }.padding(14).modifier(InsetSurface()).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(ids.contains(item.id) ? .isSelected : [])
            } else if !points.isEmpty {
                InsightScatter(items: points, colors: colors, selected: ids, hovered: $hovered) { toggle($0, ids) }
            } else {
                Text(L("缺少有效样本，请检查采集器版本和日志计时字段"))
                    .font(.system(size: Theme.fontSize(12))).foregroundStyle(palette.secondary).padding(12)
            }
            VStack(spacing: 8) {
                HStack {
                    Text(L("模型排行")).fontWeight(.semibold)
                    Text("· \(groups.count)").foregroundStyle(palette.secondary)
                    Spacer()
                    if sorting == .cost && usd && cny {
                        Picker(L("币种"), selection: $preferYuan) {
                            Text("USD").tag(false)
                            Text("CNY").tag(true)
                        }.labelsHidden().fixedSize().controlSize(.small)
                    }
                    SegmentedTabs(selection: $sorting, items: InsightMetric.allCases, title: \.title)
                        .frame(maxWidth: 365)
                }
                LazyVStack(spacing: 0) {
                    ForEach(groups.prefix(expanded ? groups.count : 5)) { item in
                        let checked = ids.contains(item.id)
                        let color = colors[item.id] ?? palette.accent
                        let value = sorting.value(item.stats, yuan: yuan)
                        let duplicate = nameCounts[item.name, default: 0] > 1
                        Button { toggle(item.id, ids) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: Theme.fontSize(16))).foregroundStyle(checked ? color : palette.tertiary.opacity(0.55))
                                Text(duplicate ? item.name + " · " + reportTool(item.tool) : item.name)
                                    .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                    .frame(width: 225, alignment: .leading)
                                InsightBar(value: value, maximum: maximum, color: color)
                                Text(formatted(value, yuan: yuan)).fontWeight(.semibold).lineLimit(1)
                                    .minimumScaleFactor(0.7).frame(width: 100, alignment: .trailing)
                            }
                            .frame(minHeight: 37).padding(.horizontal, 4)
                            .background(hovered == item.id ? color.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(item.id).accessibilityAddTraits(checked ? .isSelected : [])
                        .disabled(!checked && ids.count == 4)
                        .onHover { hovered = $0 ? item.id : nil }
                    }
                }
                Divider()
                HStack(spacing: 12) {
                    Text(L("已选 %@ / 4 个模型", ids.count)).foregroundStyle(palette.secondary)
                    if !ids.isEmpty {
                        Button(L("清除选择")) { selection = [] }
                    }
                    Spacer()
                    if groups.count > 5 {
                        Button(expanded ? L("收起") : L("全部 %@ 个模型", groups.count)) { expanded.toggle() }
                    }
                    if !ids.isEmpty {
                        Button {
                            showDetails.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Text(showDetails ? L("收起明细") : L("展开明细"))
                                Image(systemName: showDetails ? "chevron.up" : "chevron.down")
                            }
                        }
                    }
                }
                .buttonStyle(.plain).font(.system(size: Theme.fontSize(12))).foregroundStyle(palette.accent)
                .lineLimit(1).minimumScaleFactor(0.75)
            }.padding(14).modifier(InsetSurface())
            if !chosen.isEmpty {
                if showDetails {
                    let scale = chosen.flatMap { [$0.stats.perf?.ttft, $0.stats.p90, $0.stats.p95] }.compactMap { $0 }.max() ?? 0
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(chosen) { detail($0, color: colors[$0.id] ?? palette.accent, scale: scale) }
                    }
                }
                DisclosureGroup(isExpanded: $showTrend) {
                    if showTrend { trend(chosen, colors: colors, yuan: yuan) }
                } label: {
                    Label(L("每日趋势") + " · " + sorting.title, systemImage: "chart.xyaxis.line").fontWeight(.medium)
                }.padding(12).modifier(InsetSurface())
            }
        }
        .onChange(of: all.map(\.id).sorted()) { ids in
            if let selection, !selection.isEmpty {
                let remaining = selection.filter(ids.contains)
                self.selection = remaining.isEmpty ? nil : remaining
            }
            hovered = nil
        }
    }

    private static func color(_ index: Int) -> Color {
        let colors: [Color] = [Color(red: 0.26, green: 0.52, blue: 0.98), Color(red: 0.56, green: 0.39, blue: 0.92),
                               Color(red: 0.08, green: 0.7, blue: 0.62), .orange, .pink]
        if index < colors.count { return colors[index] }
        return Color(hue: (Double(index) * 0.618).truncatingRemainder(dividingBy: 1), saturation: 0.63, brightness: 0.82)
    }

    private func toggle(_ id: String, _ ids: [String]) {
        if ids.contains(id) { selection = ids.filter { $0 != id } }
        else if ids.count < 4 { selection = ids + [id]; showDetails = true }
    }

    private func formatted(_ value: Double?, yuan: Bool) -> String {
        guard let value else { return "—" }
        switch sorting {
        case .speed: return String(format: "%.1f tok/s", value)
        case .latency: return String(format: "%.2f s", value)
        case .cache: return String(format: "%.1f%%", value)
        case .cost: return insightPrice(value, yuan: yuan)
        }
    }

    private func detail(_ group: InsightModel, color: Color, scale: Double) -> some View {
        let stats = group.stats
        let share = stats.thinkingShare
        let missed = stats.uncached.map(Fmt.human) ?? "—"
        let price = stats.uncachedCost.map { nativeMoney($0) } ?? "—"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(group.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(group.id)
            }
            HStack(spacing: 14) {
                ZStack {
                    Circle().stroke(color.opacity(0.14), lineWidth: 8)
                    Circle().trim(from: 0, to: (share ?? 0) / 100)
                        .stroke(color, lineWidth: 8).rotationEffect(.degrees(-90))
                    VStack(spacing: 1) {
                        Text(share.map { String(format: "%.1f%%", $0) } ?? "—").fontWeight(.semibold)
                        Text(L("思考占比")).font(.system(size: Theme.fontSize(10))).foregroundStyle(palette.secondary)
                            .lineLimit(2).multilineTextAlignment(.center)
                    }.minimumScaleFactor(0.75).frame(width: 60)
                }.frame(width: 70, height: 70).padding(4)
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("首字延迟")).foregroundStyle(palette.secondary)
                    percentile("P50", stats.perf?.ttft, color, scale)
                    percentile("P90", stats.p90, color, scale)
                    percentile("P95", stats.p95, color, scale)
                }.font(.system(size: Theme.fontSize(11.5)))
            }
            HStack(spacing: 4) {
                Text(reportTool(group.tool) + " · " + Fmt.human(stats.tokens) + " Token")
                Spacer(minLength: 0)
                Text(L("未命中输入") + " " + missed + " · " + price).help(L("未命中输入估价"))
            }.font(.system(size: Theme.fontSize(11))).lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(palette.secondary)
        }.padding(14)
        .background(LinearGradient(colors: [color.opacity(0.1), .clear], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 12))
        .modifier(InsetSurface())
    }

    private func percentile(_ name: String, _ value: Double?, _ color: Color, _ scale: Double) -> some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(palette.secondary)
            InsightBar(value: value, maximum: scale, color: color, height: 5)
            Text(value.map { String(format: "%.2f s", $0) } ?? "—").frame(minWidth: 51, alignment: .trailing)
        }
    }

    private struct Sample: Identifiable {
        var id: String { series + day }
        let series, day: String
        let date: Date
        let value: Double
        let color: Color
    }

    private func samples(_ groups: [InsightModel], colors: [String: Color], yuan: Bool) -> [Sample] {
        var points: [Sample] = []
        for item in groups {
            let daily = Dictionary(grouping: item.rows, by: \.date)
            var last: Date?
            var segment = 0
            for day in daily.keys.sorted() {
                guard let date = InsightDates.parse(day), let entries = daily[day],
                      let value = sorting.value(InsightSummary(entries), yuan: yuan) else { continue }
                if let last, InsightDates.calendar.dateComponents([.day], from: last, to: date).day != 1 { segment += 1 }
                points.append(Sample(series: "\(item.id)-\(segment)", day: day, date: date, value: value,
                                     color: colors[item.id] ?? palette.accent))
                last = date
            }
        }
        return points
    }

    private func trend(_ items: [InsightModel], colors: [String: Color], yuan: Bool) -> some View {
        let points = samples(items, colors: colors, yuan: yuan)
        let first = InsightDates.parse(interval.lowerBound) ?? Date()
        let last = InsightDates.parse(interval.upperBound) ?? first
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(sorting == .speed ? "tok/s" : sorting == .latency ? "s" : sorting == .cache ? "%" : yuan ? "CNY" : "USD").foregroundStyle(palette.tertiary)
                Spacer()
                Text(interval.lowerBound + " – " + interval.upperBound)
                    .font(.system(size: Theme.fontSize(11))).foregroundStyle(palette.secondary)
            }
            if points.isEmpty {
                Text(L("缺少有效样本，请检查采集器版本和日志计时字段")).foregroundStyle(palette.secondary)
            } else {
                Chart(points) { point in
                    LineMark(x: .value(L("日期"), point.date), y: .value(sorting.title, point.value),
                             series: .value(L("模型"), point.series))
                        .foregroundStyle(point.color)
                    PointMark(x: .value(L("日期"), point.date), y: .value(sorting.title, point.value))
                        .foregroundStyle(point.color).symbolSize(points.count > 90 ? 5 : 15)
                }
                .chartXScale(domain: first...max(last, first.addingTimeInterval(1)))
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { AxisValueLabel(format: .dateTime.month().day()) } }
                .frame(height: 110)
                HStack {
                    ForEach(items.indices, id: \.self) { i in
                        Circle().fill(colors[items[i].id] ?? palette.accent).frame(width: 7, height: 7)
                        Text(items[i].name).lineLimit(1).help(items[i].id)
                    }
                }.font(.system(size: Theme.fontSize(11)))
            }
        }.padding(.top, 8)
    }
}

private struct InsightScatter: View {
    let items: [InsightModel]
    let colors: [String: Color]
    let selected: [String]
    @Binding var hovered: String?
    let toggle: (String) -> Void
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(L("响应表现")).fontWeight(.semibold).fixedSize()
                Spacer()
                if let item = items.first(where: { $0.id == hovered }), let perf = item.stats.perf, let delay = perf.ttft {
                    Text(item.name + " · " + reportTool(item.tool) + String(format: " · %.2f s · %.1f tok/s", delay, perf.tps))
                        .lineLimit(1).truncationMode(.middle)
                } else {
                    Text(L("↖ 等待更短，输出更快")).font(.system(size: Theme.fontSize(11.5))).foregroundStyle(palette.secondary)
                }
            }
            Chart(items) { item in
                if let perf = item.stats.perf, let delay = perf.ttft {
                    PointMark(x: .value(L("首字延迟"), delay), y: .value(L("输出速度"), perf.tps))
                        .symbolSize(1).foregroundStyle(.clear)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                    AxisGridLine(stroke: StrokeStyle(dash: [3, 2]))
                    AxisValueLabel()
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine(stroke: StrokeStyle(dash: [3, 2]))
                    AxisValueLabel()
                }
            }
            .chartXScale(range: .plotDimension(padding: 12))
            .chartYScale(range: .plotDimension(padding: 12))
            .chartPlotStyle { plot in
                plot.background(RadialGradient(colors: [.teal.opacity(0.12), .clear],
                                               center: .topLeading, startRadius: 0, endRadius: 360))
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    let frame = geo[proxy.plotAreaFrame]
                    let marks = layout(proxy, frame: frame)
                    ForEach(marks, id: \.item.id) { mark in
                        let item = mark.item
                        let tint = colors[item.id] ?? palette.accent
                        let active = hovered == item.id
                        if let rect = mark.label {
                            Text(item.name).font(.system(size: Theme.fontSize(11.5), weight: .semibold))
                                .lineLimit(1).truncationMode(.middle)
                                .frame(width: rect.width).position(x: rect.midX, y: rect.midY)
                                .allowsHitTesting(false)
                        }
                        Button { toggle(item.id) } label: {
                            Circle().fill(tint).frame(width: active ? 15 : 11, height: active ? 15 : 11)
                                .overlay(Circle().stroke(palette.surface, lineWidth: 1.5))
                                .frame(width: 25, height: 25).background(tint.opacity(0.16), in: Circle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(item.name)
                        .accessibilityAddTraits(selected.contains(item.id) ? .isSelected : [])
                        .onHover { hovered = $0 ? item.id : nil }
                        .position(mark.point).zIndex(active ? 1 : 0)
                    }
                }
            }
            .frame(height: 190)
            HStack {
                Text("↑ " + L("输出速度") + " (tok/s)")
                Spacer()
                Text(L("首字延迟") + " (s) →")
            }.font(.system(size: Theme.fontSize(11))).foregroundStyle(palette.secondary)
        }.padding(14).modifier(InsetSurface())
    }

    private struct Mark {
        let item: InsightModel
        let point: CGPoint
        var label: CGRect?
    }

    // Try each side before omitting a crowded label. Its name remains available on hover.
    private func layout(_ proxy: ChartProxy, frame: CGRect) -> [Mark] {
        var marks = items.compactMap { item -> Mark? in
            guard let perf = item.stats.perf, let delay = perf.ttft,
                  let x = proxy.position(forX: delay), let y = proxy.position(forY: perf.tps) else { return nil }
            return Mark(item: item, point: CGPoint(x: frame.minX + x, y: frame.minY + y))
        }
        var occupied = marks.map { CGRect(x: $0.point.x - 13, y: $0.point.y - 13, width: 26, height: 26) }
        let font = NSFont.systemFont(ofSize: Theme.fontSize(11.5), weight: .semibold)
        for i in marks.indices {
            let p = marks[i].point
            let width = min(195, (marks[i].item.name as NSString).size(withAttributes: [.font: font]).width + 10)
            let x = min(max(p.x - width / 2, frame.minX), frame.maxX - width)
            let candidates = [CGPoint(x: p.x + 15, y: p.y - 9), CGPoint(x: p.x - width - 15, y: p.y - 9),
                              CGPoint(x: x, y: p.y + 15), CGPoint(x: x, y: p.y - 33)]
            for origin in candidates {
                let rect = CGRect(origin: origin, size: CGSize(width: width, height: 18))
                if frame.contains(rect) && !occupied.contains(where: { $0.intersects(rect) }) {
                    marks[i].label = rect
                    occupied.append(rect)
                    break
                }
            }
        }
        return marks
    }
}
