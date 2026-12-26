import SwiftUI

struct QuotaChips: View {
    enum Spacing { case regular, tight, dense }

    let tools: [QuotaHistoryTool]
    var spacing: Spacing = .regular
    let selected: QuotaHistoryTool
    let select: (QuotaHistoryTool) -> Void
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(tools) { item in
                let selected = item == self.selected
                let shape = RoundedRectangle(cornerRadius: 9)
                Button {
                    select(item)
                } label: {
                    HStack(spacing: spacing == .regular ? 7 : 5) {
                        if selected || spacing != .dense {
                            Circle()
                                .fill(item.tint.opacity(selected ? 1 : 0.55))
                                .frame(width: 7, height: 7)
                        }
                        Text(item.rawValue)
                            .font(.system(size: Theme.fontSize(13), weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? palette.primary : palette.secondary)
                    }
                    .padding(.leading, spacing == .regular ? 12 : 7)
                    .padding(.trailing, spacing == .regular ? 14 : 8)
                    .frame(height: 32)
                    .background(selected ? palette.surface : palette.sunken, in: shape)
                    .overlay {
                        if selected {
                            shape.fill(item.tint.opacity(0.13))
                            shape.strokeBorder(item.tint.opacity(0.4), lineWidth: 1)
                        }
                    }
                    .contentShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("工具"))
    }
}

struct QuotaSourceRow: View {
    let tool: QuotaHistoryTool
    @Binding var tabs: QuotaTabs
    @GestureState private var drag: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }
    private var shown: Bool { !tabs.hidden.contains(tool) }
    private var locked: Bool { shown && tabs.visible.count == 1 }
    private let height: CGFloat = 56

    private var logo: MenuBarProviderLogo {
        switch tool {
        case .claude: .claude
        case .codex: .openAI
        case .antigravity: .gemini
        case .go: .opencode
        }
    }

    private var caption: String {
        switch tool {
        case .go: L("5 小时 · 周额度 · 月额度")
        case .antigravity: L("Gemini、Claude / GPT · 5 小时及周额度")
        case .claude, .codex: L("5 小时 · 周额度")
        }
    }

    private func move(_ delta: Int) {
        guard let index = tabs.order.firstIndex(of: tool) else { return }
        tabs.move(tool, to: min(max(index + delta, 0), tabs.order.count - 1))
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 3) {
                        Circle().frame(width: 3, height: 3)
                        Circle().frame(width: 3, height: 3)
                    }
                }
            }
                .foregroundStyle(palette.tertiary)
                .frame(width: 24, height: 32).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .updating($drag) { value, offset, _ in offset = value.translation.height }
                    .onEnded { move(Int(($0.translation.height / height).rounded())) })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("调整 %@ 顺序", tool.rawValue))
                .accessibilityAdjustableAction { move($0 == .increment ? 1 : -1) }
                .focusable()
                .onMoveCommand { direction in
                    if direction == .up { move(-1) }
                    if direction == .down { move(1) }
                }
            Canvas { context, size in
                let scale = size.width / 24
                context.fill(Path(logo.path).applying(.init(scaleX: scale, y: scale)), with: .color(tool.tint))
            }
            .frame(width: 19, height: 19).frame(width: 32, height: 32)
            .background(tool.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            .opacity(shown ? 1 : 0.55)
            VStack(alignment: .leading, spacing: 2) {
                Text(tool.rawValue).fontWeight(.medium)
                Text(caption).font(.system(size: Theme.fontSize(11))).foregroundStyle(palette.secondary)
            }
            .opacity(shown ? 1 : 0.58)
            Spacer()
            Toggle(tool.rawValue, isOn: Binding(get: { shown }, set: { tabs.setVisible($0, tool) }))
                .labelsHidden().toggleStyle(SettingsSwitchStyle())
                .disabled(locked)
                .help(locked ? L("至少保留一个标签") : tool.rawValue)
        }
        .padding(.leading, 8).padding(.trailing, 14).frame(height: height)
        .background(drag == 0 ? Color.clear : palette.control, in: RoundedRectangle(cornerRadius: 9))
        .shadow(color: .black.opacity(drag == 0 ? 0 : 0.16), radius: 6)
        .offset(y: drag).zIndex(drag == 0 ? 0 : 1)
    }
}
