import AppKit
import SwiftUI

enum InterfaceAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let defaultsKey = "interfaceAppearance"
    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system
    }

    var id: Self { self }
    var label: String {
        switch self {
        case .system: L("跟随系统")
        case .light: L("浅色")
        case .dark: L("深色")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct PopoverPalette {
    let scheme: ColorScheme

    private var dark: Bool { scheme == .dark }
    var surface: Color { dark ? rgb(0x2c2d31) : .white }
    var control: Color { dark ? rgb(0x343539) : .white }
    var sunken: Color { dark ? .black.opacity(0.26) : .black.opacity(0.045) }
    var rule: Color { (dark ? Color.white : .black).opacity(0.08) }
    var primary: Color { dark ? rgb(0xf5f5f7) : rgb(0x1d1d1f) }
    var secondary: Color { dark ? rgb(0xb8b8c0) : rgb(0x515154) }
    var tertiary: Color { dark ? rgb(0x8e8e98) : rgb(0x6e6e73) }
    var accentFill: Color { dark ? rgb(0x0a84ff) : rgb(0x007aff) }
    var accent: Color { dark ? rgb(0x4da3ff) : rgb(0x0066d6) }
    var selection: Color { accent.opacity(dark ? 0.18 : 0.11) }
    var ok: Color { dark ? rgb(0x30d158) : rgb(0x15803d) }

    func heat(_ level: Int) -> Color {
        let ramp = dark ? [0x2c2d31, 0x2e4262, 0x41628f, 0x5083c9, 0x60a5fa]
            : [0xe8eaee, 0xc4dcfe, 0x93bffe, 0x528fff, 0x1d5bdf]
        return rgb(ramp[min(max(level, 0), ramp.count - 1)])
    }

    private func rgb(_ value: Int) -> Color {
        Color(red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255)
    }
}

struct InsetSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var radius: CGFloat = 12

    func body(content: Content) -> some View {
        let palette = PopoverPalette(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .background(palette.surface, in: shape)
            .overlay { shape.strokeBorder(palette.rule, lineWidth: 0.5).allowsHitTesting(false) }
    }
}

struct PopoverButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = PopoverPalette(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: 6)
        configuration.label
            .font(.system(size: Theme.fontSize(11.5), weight: .medium))
            .foregroundStyle(prominent ? .white : palette.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(prominent ? palette.accentFill.opacity(configuration.isPressed ? 0.8 : 1)
                        : configuration.isPressed ? palette.selection : palette.control, in: shape)
            .overlay { shape.strokeBorder(palette.rule, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.45)
    }
}

struct RelativeSyncTime: View {
    let date: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Text(Self.formatted(date: date, relativeTo: context.date))
                .monospacedDigit()
        }
    }

    static func formatted(date: Date, relativeTo now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: AppLanguage.current.rawValue)
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }
}

struct IconButton: View {
    var icon: String
    var label: String
    var selected = false
    var iconOnly = false
    var action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: Theme.fontSize(10), weight: .semibold))
                if !iconOnly {
                    Text(label)
                        .font(.system(size: Theme.fontSize(11), weight: .medium))
                        .fixedSize()
                }
            }
            .foregroundStyle(selected ? PopoverPalette(scheme: scheme).accent : hover ? Color.primary : Color.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(hover || selected ? 0.10 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(label)
        .help(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
