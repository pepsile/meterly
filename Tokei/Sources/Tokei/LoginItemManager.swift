import Combine
import Darwin
import Foundation
import ServiceManagement

protocol LoginItemServicing: AnyObject {
    var status: SMAppService.Status { get }
    var diagnosticName: String { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemServicing {
    var diagnosticName: String { "serviceManagement" }
}

private enum LaunchAgentLoginItemError: LocalizedError {
    case invalidApplication
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidApplication:
            return L("找不到 Meterly.app，请将应用移到“应用程序”后重试")
        case .commandFailed(let message):
            return message.isEmpty ? L("系统未能加载登录项") : L("系统未能加载登录项：%@", message)
        }
    }
}

final class LaunchAgentLoginItemService: LoginItemServicing {
    typealias CommandResult = (status: Int32, output: String)
    typealias CommandRunner = ([String]) -> CommandResult

    static let label = "com.tokei.app.login"

    let diagnosticName = "launchAgent"
    let applicationURL: URL
    let plistURL: URL

    private let commandRunner: CommandRunner
    private let fileManager: FileManager
    private var domain: String { "gui/\(getuid())" }
    private var serviceTarget: String { "\(domain)/\(Self.label)" }

    init(applicationURL: URL = Bundle.main.bundleURL,
         plistURL: URL? = nil,
         fileManager: FileManager = .default,
         commandRunner: @escaping CommandRunner = LaunchAgentLoginItemService.runLaunchctl) {
        self.applicationURL = applicationURL.standardizedFileURL
        self.fileManager = fileManager
        self.plistURL = plistURL ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
        self.commandRunner = commandRunner
    }

    var hasConfiguration: Bool {
        fileManager.fileExists(atPath: plistURL.path)
    }

    var status: SMAppService.Status {
        guard configurationMatchesCurrentApplication() else { return .notRegistered }
        return commandRunner(["print", serviceTarget]).status == 0 ? .enabled : .requiresApproval
    }

    func register() throws {
        guard applicationURL.pathExtension == "app",
              fileManager.fileExists(atPath: applicationURL.path) else {
            throw LaunchAgentLoginItemError.invalidApplication
        }

        let data = try PropertyListSerialization.data(
            fromPropertyList: configuration(),
            format: .xml,
            options: 0
        )
        try fileManager.createDirectory(
            at: plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: plistURL, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plistURL.path)

        _ = commandRunner(["bootout", serviceTarget])
        _ = commandRunner(["enable", serviceTarget])
        let result = commandRunner(["bootstrap", domain, plistURL.path])
        guard result.status == 0 else {
            throw LaunchAgentLoginItemError.commandFailed(result.output)
        }
    }

    func unregister() throws {
        _ = commandRunner(["bootout", serviceTarget])
        if fileManager.fileExists(atPath: plistURL.path) {
            try fileManager.removeItem(at: plistURL)
        }
    }

    private func configuration() -> [String: Any] {
        [
            "Label": Self.label,
            "ProgramArguments": ["/usr/bin/open", applicationURL.path],
            "RunAtLoad": true,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
        ]
    }

    private func configurationMatchesCurrentApplication() -> Bool {
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
              ) as? [String: Any],
              plist["Label"] as? String == Self.label,
              let arguments = plist["ProgramArguments"] as? [String] else {
            return false
        }
        return arguments == ["/usr/bin/open", applicationURL.path]
    }

    private static func runLaunchctl(arguments: [String]) -> CommandResult {
        runCommand(executableURL: URL(fileURLWithPath: "/bin/launchctl"), arguments: arguments)
    }

    static func runCommand(executableURL: URL, arguments: [String]) -> CommandResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            // Drain while the child is running: waiting first can fill the pipe
            // and deadlock both startup and the settings view on the main thread.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (process.terminationStatus, output)
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}

enum LoginItemServiceFactory {
    static func make() -> LoginItemServicing {
        let fallback = LaunchAgentLoginItemService()
        if fallback.hasConfiguration {
            return fallback
        }
        let service = SMAppService.mainApp
        return service.status == .notFound ? fallback : service
    }
}

private enum LoginItemManagerError: LocalizedError {
    case applicationNotFound

    var errorDescription: String? {
        switch self {
        case .applicationNotFound:
            return L("找不到可注册的 Meterly.app，请将应用移到“应用程序”后重试")
        }
    }
}

@MainActor
final class LoginItemManager: ObservableObject {
    typealias WorkExecutor = (@escaping @Sendable () -> Void) -> Void

    static let shared = LoginItemManager()
    nonisolated static let requestedDefaultsKey = "launchAtLoginRequested"

    private nonisolated static let workerQueue = DispatchQueue(
        label: "com.tokei.app.login-item",
        qos: .userInitiated
    )

    nonisolated static func backgroundExecutor(_ work: @escaping @Sendable () -> Void) {
        workerQueue.async(execute: work)
    }

    nonisolated static func immediateExecutor(_ work: @escaping @Sendable () -> Void) {
        work()
    }

    private struct UncheckedSendable<Value>: @unchecked Sendable {
        let value: Value
    }

    private struct OperationResult: Sendable {
        let status: SMAppService.Status
        let error: String?
        let didAttemptRepair: Bool
    }

    @Published private(set) var enabled = false
    @Published private(set) var requiresApproval = false
    @Published private(set) var errorMessage: String?

    private let service: LoginItemServicing
    private let defaults: UserDefaults
    private let execute: WorkExecutor
    private var generation: UInt64 = 0
    private var mutationGeneration: UInt64 = 0

    private init() {
        self.service = LoginItemServiceFactory.make()
        self.defaults = .standard
        self.execute = Self.backgroundExecutor
        repairRegistrationIfNeeded()
    }

    init(
        service: LoginItemServicing,
        defaults: UserDefaults,
        execute: @escaping WorkExecutor = LoginItemManager.immediateExecutor
    ) {
        self.service = service
        self.defaults = defaults
        self.execute = execute
        repairRegistrationIfNeeded()
    }

    func refresh() {
        let gen = nextGeneration()
        let expectedMutation = mutationGeneration
        Self.performStatus(service: service, execute: execute) { [weak self] status in
            guard let self,
                  self.generation == gen,
                  self.mutationGeneration == expectedMutation else { return }
            self.applyStatus(status)
        }
    }

    func setEnabled(_ shouldEnable: Bool) {
        errorMessage = nil
        enabled = shouldEnable
        if !shouldEnable {
            requiresApproval = false
        }
        defaults.set(shouldEnable, forKey: Self.requestedDefaultsKey)
        let gen = nextGeneration()
        let mutation = nextMutationGeneration()
        Self.performSetEnabled(shouldEnable, service: service, execute: execute) { [weak self] result in
            guard let self, self.mutationGeneration == mutation else { return }
            if let error = result.error {
                self.errorMessage = error
            }
            guard self.generation == gen else { return }
            self.applyStatus(result.status)
            self.scheduleRefresh(for: gen)
        }
    }

    @discardableResult
    func repairRegistrationIfNeeded() -> Bool {
        guard defaults.bool(forKey: Self.requestedDefaultsKey) else {
            refresh()
            return false
        }
        let gen = nextGeneration()
        let mutation = nextMutationGeneration()
        var repairedSynchronously = false
        Self.performRepair(service: service, execute: execute) { [weak self] result in
            guard let self, self.mutationGeneration == mutation else { return }
            if let error = result.error {
                self.errorMessage = error
            } else if result.didAttemptRepair {
                self.errorMessage = nil
            }
            guard self.generation == gen else { return }
            self.applyStatus(result.status)
            if result.didAttemptRepair {
                repairedSynchronously = self.enabled
                self.scheduleRefresh(for: gen)
            }
        }
        return repairedSynchronously
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func nextGeneration() -> UInt64 {
        generation &+= 1
        return generation
    }

    private func nextMutationGeneration() -> UInt64 {
        mutationGeneration &+= 1
        return mutationGeneration
    }

    private func applyStatus(_ status: SMAppService.Status) {
        enabled = status == .enabled || status == .requiresApproval
        requiresApproval = status == .requiresApproval
        if enabled {
            defaults.set(true, forKey: Self.requestedDefaultsKey)
            if status == .enabled {
                errorMessage = nil
            }
        } else if status == .notFound,
                  defaults.bool(forKey: Self.requestedDefaultsKey) {
            errorMessage = LoginItemManagerError.applicationNotFound.localizedDescription
        }
    }

    private func scheduleRefresh(for expectedGeneration: UInt64) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.generation == expectedGeneration else { return }
            self.refresh()
        }
    }

    private nonisolated static func deliverOnMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                work()
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    work()
                }
            }
        }
    }

    private nonisolated static func performStatus(
        service: LoginItemServicing,
        execute: WorkExecutor,
        completion: @escaping @MainActor @Sendable (SMAppService.Status) -> Void
    ) {
        let box = UncheckedSendable(value: service)
        execute {
            let status = box.value.status
            deliverOnMain { completion(status) }
        }
    }

    private nonisolated static func performSetEnabled(
        _ shouldEnable: Bool,
        service: LoginItemServicing,
        execute: WorkExecutor,
        completion: @escaping @MainActor @Sendable (OperationResult) -> Void
    ) {
        let box = UncheckedSendable(value: service)
        execute {
            let service = box.value
            var errorMessage: String?
            do {
                switch (shouldEnable, service.status) {
                case (true, .notRegistered):
                    try service.register()
                case (true, .notFound):
                    throw LoginItemManagerError.applicationNotFound
                case (false, .enabled), (false, .requiresApproval):
                    try service.unregister()
                default:
                    break
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            let status = service.status
            let result = OperationResult(status: status, error: errorMessage, didAttemptRepair: false)
            deliverOnMain { completion(result) }
        }
    }

    private nonisolated static func performRepair(
        service: LoginItemServicing,
        execute: WorkExecutor,
        completion: @escaping @MainActor @Sendable (OperationResult) -> Void
    ) {
        let box = UncheckedSendable(value: service)
        execute {
            let service = box.value
            let initialStatus = service.status
            guard initialStatus == .notRegistered else {
                let result = OperationResult(status: initialStatus, error: nil, didAttemptRepair: false)
                deliverOnMain { completion(result) }
                return
            }
            var errorMessage: String?
            do {
                try service.register()
            } catch {
                errorMessage = error.localizedDescription
            }
            let status = service.status
            let result = OperationResult(status: status, error: errorMessage, didAttemptRepair: true)
            deliverOnMain { completion(result) }
        }
    }
}

enum LoginItemCommandLine {
    private static let commands = [
        "--login-item-status",
        "--login-item-register",
        "--login-item-unregister",
    ]

    static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Bool {
        guard let command = commands.first(where: arguments.contains) else { return false }
        let service = LoginItemServiceFactory.make()
        let defaults = UserDefaults.standard
        let outputPath = argumentValue(after: "--login-item-output", in: arguments)

        do {
            switch command {
            case "--login-item-register":
                defaults.set(true, forKey: LoginItemManager.requestedDefaultsKey)
                if service.status != .enabled && service.status != .requiresApproval {
                    try service.register()
                }
            case "--login-item-unregister":
                defaults.set(false, forKey: LoginItemManager.requestedDefaultsKey)
                if service.status == .enabled || service.status == .requiresApproval {
                    try service.unregister()
                }
            default:
                break
            }
            emit(service: service, error: nil, outputPath: outputPath)
        } catch {
            emit(service: service, error: error.localizedDescription, outputPath: outputPath)
        }
        return true
    }

    private static func argumentValue(after name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }

    private static func emit(service: LoginItemServicing, error: String?, outputPath: String?) {
        let status = "\(service.diagnosticName):\(statusName(service.status))"
        let value = error.map { "\(status)\nerror=\($0)" } ?? status
        print(value)
        if let outputPath {
            try? value.write(toFile: outputPath, atomically: true, encoding: .utf8)
        }
    }

    private static func statusName(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }
}
