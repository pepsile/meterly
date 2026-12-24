import Foundation
import ServiceManagement

private enum TestFailure: Error {
    case assertion(String)
}

private final class FakeLoginItemService: LoginItemServicing {
    let diagnosticName = "fake"
    private let lock = NSLock()
    private var _status: SMAppService.Status
    private var _registerCount = 0
    private var _unregisterCount = 0
    private var _statusCallsOnMainThread = 0
    private var _statusCallsOffMainThread = 0
    private var _registerCallsOffMainThread = 0
    private var _unregisterCallsOffMainThread = 0

    var status: SMAppService.Status {
        get {
            lock.lock()
            defer { lock.unlock() }
            if Thread.isMainThread {
                _statusCallsOnMainThread += 1
            } else {
                _statusCallsOffMainThread += 1
            }
            return _status
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _status = newValue
        }
    }

    var registerCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _registerCount
    }

    var unregisterCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _unregisterCount
    }

    var statusCallsOnMainThread: Int {
        lock.lock()
        defer { lock.unlock() }
        return _statusCallsOnMainThread
    }

    var statusCallsOffMainThread: Int {
        lock.lock()
        defer { lock.unlock() }
        return _statusCallsOffMainThread
    }

    var registerCallsOffMainThread: Int {
        lock.lock()
        defer { lock.unlock() }
        return _registerCallsOffMainThread
    }

    var unregisterCallsOffMainThread: Int {
        lock.lock()
        defer { lock.unlock() }
        return _unregisterCallsOffMainThread
    }

    init(status: SMAppService.Status) {
        self._status = status
    }

    func register() throws {
        lock.lock()
        _registerCount += 1
        if !Thread.isMainThread {
            _registerCallsOffMainThread += 1
        }
        _status = .enabled
        lock.unlock()
    }

    func unregister() throws {
        lock.lock()
        _unregisterCount += 1
        if !Thread.isMainThread {
            _unregisterCallsOffMainThread += 1
        }
        _status = .notRegistered
        lock.unlock()
    }
}

@main
struct LoginItemManagerCheck {
    @MainActor
    static func main() throws {
        // 断言的是中文输出，不能随跑测试那台机器的系统语言变化。
        L10n.forcedLanguage = .zh
        let suiteName = "com.tokei.tests.login-item.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure.assertion("could not create isolated defaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = FakeLoginItemService(status: .notRegistered)
        let manager = LoginItemManager(service: service, defaults: defaults)
        manager.setEnabled(true)
        try expect(service.registerCount == 1, "enable should register once")
        try expect(manager.enabled, "registered service should be enabled")
        try expect(defaults.bool(forKey: LoginItemManager.requestedDefaultsKey),
                   "enable intent should persist")

        manager.setEnabled(false)
        try expect(service.unregisterCount == 1, "disable should unregister once")
        try expect(!manager.enabled, "unregistered service should be disabled")
        try expect(!defaults.bool(forKey: LoginItemManager.requestedDefaultsKey),
                   "disable intent should persist")

        defaults.set(true, forKey: LoginItemManager.requestedDefaultsKey)
        let staleService = FakeLoginItemService(status: .notRegistered)
        let repaired = LoginItemManager(service: staleService, defaults: defaults)
        try expect(staleService.registerCount == 1,
                   "saved intent should repair a missing registration")
        try expect(repaired.enabled, "repaired registration should be enabled")

        try testStaleAsyncResponsesCannotOverwriteNewerToggles()
        try testBackgroundExecutorRunsOffMainThread()

        let appURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("Tokei-\(UUID().uuidString).app")
        let plistURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("LaunchAgents-\(UUID().uuidString)/\(LaunchAgentLoginItemService.label).plist")
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: appURL)
            try? FileManager.default.removeItem(at: plistURL.deletingLastPathComponent())
        }
        var loaded = false
        let launchAgent = LaunchAgentLoginItemService(
            applicationURL: appURL,
            plistURL: plistURL,
            commandRunner: { arguments in
                switch arguments.first {
                case "print": return (loaded ? 0 : 1, "")
                case "bootstrap": loaded = true; return (0, "")
                case "bootout": loaded = false; return (0, "")
                default: return (0, "")
                }
            }
        )
        try expect(launchAgent.status == .notRegistered, "missing plist should be unregistered")
        try launchAgent.register()
        try expect(launchAgent.status == .enabled, "loaded launch agent should be enabled")
        let plistData = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(
            from: plistData, options: [], format: nil
        ) as? [String: Any]
        let arguments = plist?["ProgramArguments"] as? [String]
        try expect(arguments == ["/usr/bin/open", appURL.path],
                   "launch agent should open the exact app path")
        try launchAgent.unregister()
        try expect(!FileManager.default.fileExists(atPath: plistURL.path),
                   "unregister should remove the plist")

        print("login item manager checks passed")
    }

    @MainActor
    private static func testStaleAsyncResponsesCannotOverwriteNewerToggles() throws {
        let suiteName = "com.tokei.tests.login-item.stale.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure.assertion("could not create isolated defaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var pending: [@Sendable () -> Void] = []
        let service = FakeLoginItemService(status: .notRegistered)
        let manager = LoginItemManager(
            service: service,
            defaults: defaults,
            execute: { pending.append($0) }
        )
        try expect(service.statusCallsOnMainThread == 0,
                   "deferred executor should not query status synchronously in init")
        try expect(pending.count == 1, "init should enqueue one status check")

        // Enqueue a refresh, then a newer enable toggle, then a newer disable toggle.
        manager.refresh()
        manager.setEnabled(true)
        try expect(manager.enabled, "optimistic enable should immediately reflect toggle")
        manager.setEnabled(false)
        try expect(!manager.enabled, "optimistic disable should immediately reflect toggle")
        try expect(pending.count == 4, "expected 4 queued operations")

        // Run the newer disable first, then the stale enable, then the stale refresh/init.
        // The stale enable sets service.status = .enabled when it runs, but its MainActor
        // completion must be discarded because its generation is older than setEnabled(false).
        pending[3]()
        try expect(!manager.enabled, "latest disable should leave manager disabled")
        pending[2]()
        try expect(!manager.enabled,
                   "stale enable response must not overwrite newer disable toggle")
        pending[1]()
        try expect(!manager.enabled,
                   "stale refresh response must not overwrite newer disable toggle")
        pending[0]()
        try expect(!manager.enabled,
                   "stale init response must not overwrite newer disable toggle")
    }

    @MainActor
    private static func testBackgroundExecutorRunsOffMainThread() throws {
        let suiteName = "com.tokei.tests.login-item.bg.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure.assertion("could not create isolated defaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = FakeLoginItemService(status: .notRegistered)
        let manager = LoginItemManager(
            service: service,
            defaults: defaults,
            execute: LoginItemManager.backgroundExecutor
        )
        try expect(service.statusCallsOnMainThread == 0,
                   "background init must never query service.status on main thread")

        manager.setEnabled(true)
        try waitUntil(timeout: 2.0) {
            service.registerCount == 1 && manager.enabled
        }
        try expect(service.statusCallsOnMainThread == 0,
                   "background executor must keep all service.status calls off main thread")
        try expect(service.statusCallsOffMainThread >= 1,
                   "service.status should run on background queue")
        try expect(service.registerCallsOffMainThread == 1,
                   "service.register() should run on background queue")

        manager.setEnabled(false)
        try waitUntil(timeout: 2.0) {
            service.unregisterCount == 1 && !manager.enabled
        }
        try expect(service.unregisterCallsOffMainThread == 1,
                   "service.unregister() should run on background queue")
        try expect(service.statusCallsOnMainThread == 0,
                   "all service calls must remain off the main thread")
    }

    @MainActor
    private static func waitUntil(timeout: TimeInterval, condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline {
                throw TestFailure.assertion("timed out waiting for async login item update")
            }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool,
                               _ message: String) throws {
        if !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
