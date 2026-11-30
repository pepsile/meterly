import SwiftUI
import AppKit
import TokeiSupport

struct TrailProject: Codable, Identifiable {
    var path: String
    var name: String
    var last_active: String
    var sessions: Int
    var tokens: Int
    var cost_cny: Double? = nil
    var cost: Double
    var top_model: String
    var tools: [String]
    var ports: [Int]?
    var id: String { path }
}

struct ProjectTrailView: View {
    private let pinnedProjectTint = Color(red: 0.90, green: 0.75, blue: 0.35)
    @Binding var cached: [TrailProject]?
    var peers: [PeerDevice] = []
    var includesLocal = true
    var fixture: [TrailProject]?
    @Environment(\.colorScheme) private var scheme
    @State private var loading = false
    @State private var loadFailed = false
    @State private var query = ""
    @AppStorage("pinnedProjects") private var pinnedRaw = ""

    private var projects: [TrailProject] { includesLocal ? fixture ?? cached ?? [] : [] }
    private var waitingForLocal: Bool { includesLocal && fixture == nil && cached == nil && !loadFailed }
    private var loadingLocal: Bool { includesLocal && loading }
    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

    private var pinned: Set<String> {
        Set(pinnedRaw.split(separator: "\n").map(String.init))
    }

    private func togglePin(_ path: String) {
        var s = pinned
        if s.contains(path) { s.remove(path) } else { s.insert(path) }
        pinnedRaw = s.sorted().joined(separator: "\n")
    }

    private var filtered: [TrailProject] {
        let q = query.lowercased()
        let list = q.isEmpty ? projects : projects.filter {
            $0.name.lowercased().contains(q) || $0.path.lowercased().contains(q)
        }
        return list.sorted { a, b in
            let ap = pinned.contains(a.path), bp = pinned.contains(b.path)
            if ap != bp { return ap }
            return a.last_active > b.last_active
        }
    }

    private enum Group: String, CaseIterable { case pinned, today, week, earlier, dormant }

    private func group(for p: TrailProject) -> Group {
        if pinned.contains(p.path) { return .pinned }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        guard let d = Self.parseDate(p.last_active) else { return .dormant }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: today).day ?? 999
        if days == 0 { return .today }
        if days <= 7 { return .week }
        if days > 14 { return .dormant }
        return .earlier
    }

    private func groupLabel(_ g: Group) -> String {
        switch g {
        case .pinned: return L("置顶")
        case .today: return L("今天")
        case .week: return L("本周")
        case .earlier: return L("更早")
        case .dormant: return L("沉睡")
        }
    }

    private var remoteProjects: [(device: String, projects: [WrappedProject])] {
        let search = query.lowercased()
        return peers.compactMap { peer in
            guard let rows = peer.dashboard?.wrapped[WrappedPeriod.all.rawValue]?.projects else { return nil }
            let matches = rows.filter { search.isEmpty || $0.name.lowercased().contains(search) }
            return matches.isEmpty ? nil : (peer.deviceId, matches)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                searchBar.frame(maxWidth: 240)
                if includesLocal {
                    Button(action: loadData) { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(PopoverButtonStyle())
                        .accessibilityLabel(L("刷新"))
                        .help(L("刷新"))
                }
                Spacer()
                Text(L("共 %@ 个项目", filtered.count + remoteProjects.reduce(0) { $0 + $1.projects.count }))
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(palette.tertiary)
            }
            if loadingLocal || waitingForLocal {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            }
            if includesLocal && loadFailed { Text(L("加载失败")).foregroundStyle(palette.tertiary) }
            if !loadingLocal && !waitingForLocal && filtered.isEmpty && remoteProjects.isEmpty {
                Text(L("无匹配项目"))
                    .foregroundStyle(palette.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else if !loadingLocal {
                let grouped = Dictionary(grouping: filtered, by: group)
                if !filtered.isEmpty && !remoteProjects.isEmpty { sectionHeader(L("本机")) }
                ForEach(Group.allCases, id: \.self) { group in
                    if let items = grouped[group], !items.isEmpty {
                        sectionHeader(groupLabel(group))
                        VStack(spacing: 0) {
                            ForEach(items) { project in
                                if project.id != items.first?.id { rule }
                                projectRow(project)
                            }
                        }
                        .modifier(InsetSurface())
                    }
                }
                ForEach(remoteProjects, id: \.device) { group in
                    sectionHeader(group.device)
                    VStack(spacing: 0) {
                        ForEach(group.projects) { project in
                            if project.id != group.projects.first?.id { rule }
                            HStack {
                                Text(project.name).fontWeight(.semibold)
                                Spacer()
                                Text(Fmt.human(project.tokens)).foregroundStyle(palette.tertiary)
                                Text(nativeMoney(project.cost, project.cost_cny)).fontWeight(.semibold)
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 10)
                        }
                    }
                    .modifier(InsetSurface())
                }
            }
        }
        .onAppear { if waitingForLocal { loadData() } }
        .onChange(of: includesLocal) { _ in if waitingForLocal { loadData() } }
    }

    private var rule: some View { Rectangle().fill(palette.rule).frame(height: 0.5) }

    var searchBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: Theme.fontSize(10), weight: .medium))
                .foregroundStyle(palette.tertiary)
            TextField(L("搜索项目…"), text: $query)
                .font(.system(size: Theme.fontSize(11)))
                .textFieldStyle(.plain)
                .foregroundStyle(palette.primary)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: Theme.fontSize(10))).foregroundStyle(palette.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.primary.opacity(0.06)))
    }

    func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: Theme.fontSize(11), weight: .semibold))
            .foregroundStyle(palette.secondary)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }

    func projectRow(_ p: TrailProject) -> some View {
        HStack(spacing: 10) {
            Button { openInTerminal(p.path) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(p.name).font(.system(size: Theme.fontSize(13), weight: .semibold))
                        ForEach(p.tools, id: \.self) { tool in
                            Circle().fill(toolColor(tool)).frame(width: 5, height: 5).help(tool)
                        }
                    }
                    Text([abbreviatePath(p.path), L10n.data(p.top_model)].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: Theme.fontSize(10.5), design: .monospaced))
                        .foregroundStyle(palette.tertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("在终端打开"))
            if let ports = p.ports, !ports.isEmpty {
                ForEach(ports, id: \.self) { port in
                    Button {
                        if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
                    } label: {
                        Text(":\(String(port))")
                            .font(.system(size: Theme.fontSize(10), weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.ok)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(palette.ok.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .help("localhost:\(port)")
                }
            }
            VStack(alignment: .trailing, spacing: 3) {
                Text(nativeMoney(p.cost, p.cost_cny))
                    .font(.system(size: Theme.fontSize(12), weight: .semibold))
                Text(Fmt.human(p.tokens) + " · " + L("%@ 会话", p.sessions))
                    .font(.system(size: Theme.fontSize(10.5)))
                    .foregroundStyle(palette.tertiary)
            }
            .fixedSize()
            Button { togglePin(p.path) } label: {
                Image(systemName: pinned.contains(p.path) ? "star.fill" : "star")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(pinned.contains(p.path) ? pinnedProjectTint : palette.tertiary)
                    .frame(width: 21, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pinned.contains(p.path) ? L("取消置顶") : L("置顶"))
            .help(pinned.contains(p.path) ? L("取消置顶") : L("置顶"))
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .contextMenu {
            Button(L("在终端打开")) { openInTerminal(p.path) }
            Button(L("在 Ghostty 打开")) { openInGhostty(p.path) }
            Button(L("在 iTerm 打开")) { openInITerm(p.path) }
            Divider()
            Button(L("在 Finder 中显示")) { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: p.path) }
            Button(L("用 VS Code 打开")) { openInVSCode(p.path) }
            Divider()
            Button(L("复制路径")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(p.path, forType: .string)
            }
        }
    }

    // MARK: - Helpers

    func toolColor(_ t: String) -> Color {
        switch t {
        case "claude": return Theme.claude
        case "codex": return Theme.codex
        case "zcode": return Theme.zcode
        case "pi": return Theme.pi
        case "deepseek_harness": return Theme.deepseekHarness
        case "opencode": return Theme.opencode
        default: return palette.tertiary
        }
    }

    func abbreviatePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }

    func openInTerminal(_ path: String) {
        let command = "cd -- \(ShellEscaping.singleQuoted(path))"
        runAppleScript(
            """
            on run argv
                tell application "Terminal"
                    do script (item 1 of argv)
                    activate
                end tell
            end run
            """,
            argument: command
        )
    }

    func openInGhostty(_ path: String) {
        let escaped = ShellEscaping.singleQuoted(path)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["ghostty", "-e", "/bin/zsh", "-c", "cd -- \(escaped) && exec zsh"]
        try? proc.run()
    }

    func openInITerm(_ path: String) {
        let shellCommand = "cd -- \(ShellEscaping.singleQuoted(path)) && exec /bin/zsh"
        let launchCommand = "/bin/zsh -c \(ShellEscaping.singleQuoted(shellCommand))"
        runAppleScript(
            """
            on run argv
                tell application "iTerm"
                    create window with default profile command (item 1 of argv)
                    activate
                end tell
            end run
            """,
            argument: launchCommand
        )
    }

    private func runAppleScript(_ source: String, argument: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", source, argument]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    func openInVSCode(_ path: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["code", path]
        try? proc.run()
    }

    static func parseDate(_ s: String) -> Date? {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }

    func loadData() {
        guard includesLocal, fixture == nil, !loading else { return }
        loading = true
        DispatchQueue.global(qos: .utility).async {
            let result = DataLoader.runScriptRaw(args: ["--projects"], timeout: 90)
            let data = Data(result.stdout.utf8)
            let list = result.exitCode == 0 && !result.timedOut
                ? try? JSONDecoder().decode([TrailProject].self, from: data) : nil
            DispatchQueue.main.async {
                if let list { cached = list }
                loadFailed = list == nil
                loading = false
            }
        }
    }
}
