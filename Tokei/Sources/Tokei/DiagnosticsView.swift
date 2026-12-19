import AppKit
import SwiftUI

struct DiagnosticsView: View {
    private struct Check: Identifiable {
        let title: String
        let detail: String
        let state: State
        var id: String { title }

        enum State {
            case ok, warn, unknown
            var label: String {
                switch self {
                case .ok: L("正常")
                case .warn: L("需检查")
                case .unknown: L("暂无读数")
                }
            }
        }
    }

    @ObservedObject var store: Store
    @Environment(\.colorScheme) private var scheme
    @State private var running = false
    @State private var report = ""
    @State private var completed: Date?
    @State private var elapsed: TimeInterval?
    @State private var checks: [Check] = []
    @State private var copied = false
    var onClose: () -> Void
    var onCopy: () -> Void

    private var palette: PopoverPalette { PopoverPalette(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("采集与额度诊断"))
                    .font(.system(size: Theme.fontSize(15), weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark") }
                    .buttonStyle(PopoverButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(L("关闭"))
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if running {
                        ProgressView(L("检查中…")).controlSize(.small)
                    } else if !report.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(visibleChecks + syncChecks) { check in
                                if check.id != checks.first?.id {
                                    Rectangle().fill(palette.rule).frame(height: 0.5)
                                }
                                checkRow(check)
                            }
                        }
                        .modifier(InsetSurface(radius: 9))
                        DisclosureGroup(L("诊断日志")) {
                            Text(report)
                                .font(.system(size: Theme.fontSize(11), design: .monospaced))
                                .foregroundStyle(palette.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            Divider()
            HStack(spacing: 8) {
                if let completed, let elapsed {
                    Text(L("上次检查 %@ · 耗时 %@", completed.formatted(date: .omitted, time: .shortened),
                           String(format: "%.2fs", elapsed)))
                        .font(.system(size: Theme.fontSize(11)))
                        .foregroundStyle(palette.tertiary)
                }
                Spacer()
                Button(copied ? L("已复制诊断") : L("复制日志")) {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(report, forType: .string)
                    if copied { onCopy() }
                }
                .buttonStyle(PopoverButtonStyle())
                .disabled(running || report.isEmpty)
                Button(L("重新诊断"), action: run)
                    .buttonStyle(PopoverButtonStyle(prominent: true))
                    .disabled(running)
            }
            .padding(16)
        }
        .modifier(InsetSurface())
        .shadow(color: .black.opacity(0.24), radius: 12, y: 4)
        .foregroundStyle(palette.primary)
        .onAppear(perform: run)
    }

    private func checkRow(_ check: Check) -> some View {
        let tint: Color = switch check.state {
        case .ok: palette.ok
        case .warn: .orange
        case .unknown: palette.tertiary
        }
        return HStack(spacing: 9) {
            Circle().fill(tint).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title).font(.system(size: Theme.fontSize(12), weight: .medium))
                if !check.detail.isEmpty {
                    Text(check.detail)
                        .font(.system(size: Theme.fontSize(10.5)))
                        .foregroundStyle(palette.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Text(check.state.label)
                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(tint.opacity(0.12), in: Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var syncChecks: [Check] {
        guard store.syncEnabled else { return [] }
        let state: Check.State = store.syncSucceeded.map { $0 ? .ok : .warn } ?? .unknown
        return [Check(title: L("多设备同步"), detail: store.syncStatus, state: state)]
    }

    private var visibleChecks: [Check] {
        guard store.claudeQuotaSource == .t3Code else { return checks }
        let claudeTitle = L("%@ 额度读数", "Claude Code")
        let readings = [store.t3ClaudeInstance?.session, store.t3ClaudeInstance?.weekly,
                        store.t3ClaudeInstance?.fable].compactMap { $0 }
        let now = Date()
        let stale = store.t3ClaudeInstance?.checkedAt.map { checkedAt in
            !readings.isEmpty && readings.allSatisfy { $0.isStale(checkedAt: checkedAt, now: now) }
        } ?? false
        let source = ["T3 Code", store.t3ClaudeInstance?.name].compactMap { $0 }.joined(separator: " · ")
        let status = readings.isEmpty ? store.t3ClaudeStatus : stale ? L("上次读到的额度，尚未刷新") : nil
        return checks.map { check in
            guard check.title == claudeTitle else { return check }
            return Check(title: claudeTitle, detail: [source, status].compactMap { $0 }.joined(separator: " · "),
                         state: readings.isEmpty ? .unknown : stale ? .warn : .ok)
        }
    }

    private func run() {
        copied = false
        #if DEBUG
        if Shot.isPanelPreview {
            // Keep preview diagnostics independent of the collector and local account data.
            completed = Date()
            elapsed = 0.12
            checks = [Check(title: L("采集脚本"), detail: "0.12s", state: .ok)] +
                ["Claude Code", "Codex", "Antigravity"].map {
                    Check(title: L("%@ 额度读数", $0), detail: "", state: .ok)
                }
            report = "json: ok tools: claude,codex,antigravity\nerrors: none"
            return
        }
        #endif
        running = true
        DispatchQueue.global(qos: .utility).async {
            let result = DataLoader.runScriptRaw(args: ["--json"], timeout: 8)
            let output = Self.formatDiagnostics(result)
            let payload = (try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8))) as? [String: Any]
            let errors = payload?["_errors"] as? [String: Any] ?? [:]
            let succeeded = result.exitCode == 0 && !result.timedOut && payload != nil && errors.isEmpty
            var rows = [Check(title: L("采集脚本"), detail: String(format: "%.2fs", result.elapsed),
                              state: succeeded ? .ok : .warn)]
            let usage = try? Usage.decode(from: Data(result.stdout.utf8))
            let quotaSources: [(name: String, key: String, sources: [MenuBarQuotaSource])] = [
                ("Claude Code", "claude", [.claude5h, .claudeWeek, .claudeFable]),
                ("Codex", "codex", [.codex5h, .codexWeek]),
                ("Antigravity", "antigravity", [.antigravityGeminiWeek, .antigravityGemini5h,
                                                .antigravityClaudeGPTWeek, .antigravityClaudeGPT5h,
                                                .antigravityArgonWeek])
            ]
            for (name, key, sources) in quotaSources {
                let readings = sources.compactMap { source in usage.map { source.reading(in: $0) } }
                    .filter { $0.value != nil }
                let stale = !readings.isEmpty && readings.allSatisfy { $0.stale == true }
                let error = errors[key].map { L10n.dataLines(String(describing: $0)) }
                let detail = error ?? (stale ? L("上次读到的额度，尚未刷新") : "")
                let state: Check.State = error != nil || stale ? .warn : readings.isEmpty ? .unknown : .ok
                rows.append(Check(title: L("%@ 额度读数", name), detail: detail, state: state))
            }
            DispatchQueue.main.async {
                completed = Date()
                elapsed = result.elapsed
                checks = rows
                report = output
                running = false
            }
        }
    }

    private static func formatDiagnostics(_ result: DataLoader.ScriptResult) -> String {
        let fm = FileManager.default
        let script = DataLoader.scriptPath
        let exists = fm.fileExists(atPath: script)
        let size = ((try? fm.attributesOfItem(atPath: script)[.size] as? NSNumber)?.intValue) ?? 0
        var lines = [
            "script: \(script)",
            "exists: \(exists) size: \(size)B",
            String(format: "exit: %d timeout: %@ elapsed: %.2fs",
                   result.exitCode, result.timedOut ? "yes" : "no", result.elapsed),
            "stdout: \(result.stdout.count)B stderr: \(result.stderr.count)B",
        ]

        if let data = result.stdout.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let tools = ["claude", "codex", "gemini", "antigravity", "zcode", "pi",
                             "deepseek_harness", "opencode"]
                .filter { json[$0] != nil }
                .joined(separator: ",")
            lines.append("json: ok tools: \(tools)")
            if let pricing = json["_pricing"] as? [String: Any] {
                lines.append("pricing: \(pricing["count"] ?? "?") \(pricing["updated_at"] ?? "")")
            }
            if let errors = json["_errors"] as? [String: Any], !errors.isEmpty {
                lines.append("errors:")
                for key in errors.keys.sorted() {
                    lines.append("- \(key): \(errors[key] ?? "")")
                }
            } else {
                lines.append("errors: none")
            }
        } else if !result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("json: invalid")
            lines.append(result.stdout.prefix(600).description)
        }

        if !result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("stderr:")
            lines.append(result.stderr.prefix(600).description)
        }
        return lines.joined(separator: "\n")
    }

}
