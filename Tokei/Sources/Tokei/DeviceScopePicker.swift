import AppKit
import SwiftUI

extension DeviceStatus {
    private var color: NSColor {
        switch self {
        case .online: return .systemGreen
        case .lagging: return .systemOrange
        case .offline: return .secondaryLabelColor
        }
    }

    var label: String {
        switch self {
        case .online: return L("在线")
        case .lagging: return L("同步滞后")
        case .offline: return L("离线")
        }
    }

    var dot: some View {
        Circle()
            .fill(self == .offline ? .clear : Color(nsColor: color))
            .overlay { Circle().strokeBorder(Color(nsColor: color), lineWidth: self == .offline ? 1.3 : 0) }
            .frame(width: 7, height: 7)
            .accessibilityLabel(label)
    }

    var menuImage: NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { _ in
            let dot = NSBezierPath(ovalIn: NSRect(x: 2.5, y: 2.5, width: 7, height: 7))
            self.color.set()
            if self == .offline {
                dot.lineWidth = 1.3
                dot.stroke()
            } else {
                dot.fill()
            }
            return true
        }
        // Native menu templates lose the distinction between fresh and lagging snapshots.
        image.isTemplate = false
        image.accessibilityDescription = label
        return image
    }
}

struct DeviceScopePicker: View {
    @ObservedObject var store: Store
    var maxWidth: CGFloat = 144

    private var scope: DeviceScope { store.effectiveDeviceScope }
    private var count: Int { store.peers.count + 1 }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let label = selectedLabel(now: context.date)
            HStack(spacing: 5) {
                if let status = label.status { status.dot.fixedSize() }
                Text(label.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if scope == .all {
                    Text(count.formatted())
                        .monospacedDigit()
                        .foregroundStyle(Theme.panelTertiary)
                        .fixedSize()
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: Theme.fontSize(8), weight: .semibold))
                    .foregroundStyle(Theme.panelSecondary)
                    .fixedSize()
            }
            .font(.system(size: Theme.fontSize(11), weight: .medium))
            .foregroundStyle(Theme.panelPrimary)
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.09)) }
            .frame(maxWidth: maxWidth)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityHidden(true)
            .overlay {
                // SwiftUI Menu flattens this label on macOS, dropping the count and status dot.
                DeviceScopeMenuButton(
                    selection: scope,
                    value: label.status.map { label.title + ", " + $0.label } ?? allDevicesTitle,
                    tooltip: label.title,
                    rows: { menuRows(now: Date()) },
                    select: { store.selectDeviceScope($0) }
                )
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var allDevicesTitle: String { L("全部设备 · %@ 台", count) }
    private var localTitle: String { L("%@（本机）", store.localDeviceName) }

    private func selectedLabel(now: Date) -> (title: String, status: DeviceStatus?) {
        switch scope {
        case .all: return (L("全部设备"), nil)
        case .local: return (localTitle, .online)
        case .peer(let id):
            return (id, store.peers.first { $0.deviceId == id }.map { DeviceStatus(lastSync: $0.lastSync, now: now) })
        }
    }

    private func menuRows(now: Date) -> [DeviceScopeMenuButton.Row] {
        let localTime = store.localLastSync.map { RelativeSyncTime.formatted(date: $0, relativeTo: now) }
            ?? L("尚无同步记录")
        return [
            .init(scope: .all, title: allDevicesTitle),
            .init(scope: .local, title: localTitle, detail: "macOS · " + localTime, status: .online),
        ] + store.peers.map { peer in
            let time = RelativeSyncTime.formatted(date: peer.lastSync, relativeTo: now)
            let detail = [platformName(peer.platform), time].compactMap { $0 }.joined(separator: " · ")
            return .init(scope: .peer(peer.deviceId), title: peer.deviceId, detail: detail,
                         status: DeviceStatus(lastSync: peer.lastSync, now: now))
        }
    }

    private func platformName(_ platform: String?) -> String? {
        switch platform {
        case "darwin": return "macOS"
        case "win32": return "Windows"
        case "linux": return "Linux"
        default: return nil
        }
    }
}

private struct DeviceScopeMenuButton: NSViewRepresentable {
    struct Row {
        let scope: DeviceScope
        let title: String
        var detail: String?
        var status: DeviceStatus?
    }

    let selection: DeviceScope
    let value: String
    let tooltip: String
    let rows: () -> [Row]
    let select: (DeviceScope) -> Void

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.open(_:)))
        button.isBordered = false
        button.setAccessibilityRole(.popUpButton)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.button = self
        button.setAccessibilityLabel(L("数据范围"))
        button.setAccessibilityValue(value)
        button.toolTip = tooltip
    }

    func makeCoordinator() -> Coordinator { Coordinator(button: self) }

    @MainActor
    final class Coordinator: NSObject {
        var button: DeviceScopeMenuButton

        init(button: DeviceScopeMenuButton) { self.button = button }

        @objc func open(_ anchor: NSButton) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for row in button.rows() {
                if row.scope == .local { menu.addItem(.separator()) }
                let item = NSMenuItem(title: row.title, action: #selector(pick(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = row.scope
                item.state = row.scope == button.selection ? .on : .off
                item.image = row.status?.menuImage
                if #available(macOS 14.4, *) {
                    item.subtitle = row.detail
                } else if let detail = row.detail {
                    item.title += " · " + detail
                }
                menu.addItem(item)
            }
            let y = anchor.isFlipped ? anchor.bounds.maxY + 4 : anchor.bounds.minY - 4
            menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: y), in: anchor)
        }

        @objc private func pick(_ item: NSMenuItem) {
            guard let scope = item.representedObject as? DeviceScope else { return }
            button.select(scope)
        }
    }
}
