import Foundation

private final class ClaudeQuotaNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum ClaudeCLIQuotaBridge {
    struct Credential: Equatable {
        let accessToken: String
        let expiresAtMilliseconds: Int64?
    }

    enum RequestResult {
        case success([String: Any])
        case rateLimited(retryAfter: Int?)
        case unauthorized
        case failure
    }

    private struct Snapshot: Codable, Equatable {
        var q5: Double?
        var q5Reset: Int?
        var q7: Double?
        var q7Reset: Int?
        var qf: Double?
        var qfReset: Int?
        var updated: Int
    }

    private struct State: Codable {
        var version = 1
        var fetchedAt = 0
        var failedAt = 0
        var blockedUntil: Int?
        var snapshot: Snapshot?
        // Expiry of the Claude Code token that was missing, expired or rejected. Tokei never
        // refreshes that token, so nothing changes until Claude Code writes a new one; keeping
        // the old expiry lets us spot the new token and retry at once instead of after backoff.
        var rejectedCredentialExpiry: Int64?
    }

    private static let lock = NSLock()
    private static var immediateRefreshRequested = false
    private static let refreshInterval = 5 * 60
    // A manual refresh skips the cache and failure backoff, but repeated clicks still must not
    // hammer the endpoint.
    private static let forcedRefreshMinInterval = 30
    // 额度耗尽、还没到重置时刻时放慢到每小时查一次。不一直睡到重置：
    // 提前重置和升级套餐要靠这次复查才看得到。
    private static let exhaustedRefreshInterval = 60 * 60
    private static let staleInterval = 30 * 60
    private static let maxCredentialBytes = 1024 * 1024
    private static let maxResponseBytes = 1024 * 1024
    private static let betaHeader = "oauth-2025-04-20"
    private static let fallbackClaudeCodeVersion = "2.1.0"
    private static let endpoint = URL(
        string: "https://api.anthropic.com/api/oauth/usage?at_wall=1&skip_spend=1"
    )!
    private static let claudeCodeVersion = detectClaudeCodeVersion() ?? fallbackClaudeCodeVersion

    private static var cacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".tokei/claude_cli_quota_cache.json")
    }

    static func fetchQuota(now: Date = Date()) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        let force = immediateRefreshRequested
        immediateRefreshRequested = false
        return fetchQuota(
            nowEpoch: Int(now.timeIntervalSince1970),
            cacheURL: cacheURL,
            force: force,
            credentialLoader: loadCredential,
            requester: requestQuota
        )
    }

    /// The next fetch skips the fresh-cache window and failure backoff (e.g. right after a
    /// plan upgrade). A server-imposed Retry-After is still honoured.
    static func requestImmediateRefresh() {
        lock.lock()
        immediateRefreshRequested = true
        lock.unlock()
    }

    /// True while the readings are frozen because Claude Code's login token is expired or was
    /// rejected; they resume once Claude Code renews it.
    static var isWaitingForClaudeCodeLogin: Bool {
        isWaitingForClaudeCodeLogin(cacheURL: cacheURL)
    }

    static func isWaitingForClaudeCodeLogin(cacheURL: URL) -> Bool {
        loadState(from: cacheURL).rejectedCredentialExpiry != nil
    }

    static func fetchQuota(
        nowEpoch: Int,
        cacheURL: URL,
        force: Bool = false,
        credentialLoader: () -> Credential?,
        requester: (String) -> RequestResult
    ) -> [String: Any]? {
        var state = loadState(from: cacheURL)
        let cached = { state.snapshot.map { dictionary(from: $0, nowEpoch: nowEpoch) } }
        let fetchedAge = nowEpoch - state.fetchedAt
        let forced = force && !(-300..<forcedRefreshMinInterval ~= fetchedAge)
        if let snapshot = state.snapshot, !forced {
            let interval = isExhausted(snapshot, nowEpoch: nowEpoch)
                ? exhaustedRefreshInterval : refreshInterval
            if -300...interval ~= fetchedAge,
               !resetReached(snapshot, nowEpoch: nowEpoch) {
                return dictionary(from: snapshot, nowEpoch: nowEpoch)
            }
        }

        if let blockedUntil = state.blockedUntil, blockedUntil > nowEpoch {
            return cached()
        }

        var credential: Credential?
        let failedAge = nowEpoch - state.failedAt
        if state.failedAt > 0, -300...refreshInterval ~= failedAge, !forced {
            // Only a renewed token can change the outcome of an auth failure; network
            // failures keep the normal backoff.
            guard let rejected = state.rejectedCredentialExpiry,
                  let renewed = credentialLoader(),
                  credentialIsUsable(renewed, nowEpoch: nowEpoch),
                  credentialFingerprint(renewed) != rejected else { return cached() }
            credential = renewed
        }

        let loaded = credential ?? credentialLoader()
        guard let credential = loaded, credentialIsUsable(credential, nowEpoch: nowEpoch) else {
            state.failedAt = nowEpoch
            state.blockedUntil = nil
            state.rejectedCredentialExpiry = loaded.map(credentialFingerprint) ?? 0
            saveState(state, to: cacheURL)
            return cached()
        }

        let requestResult = requester(credential.accessToken)
        let payload: [String: Any]
        switch requestResult {
        case let .success(value):
            payload = value
        case let .rateLimited(retryAfter):
            state.failedAt = nowEpoch
            state.blockedUntil = max(nowEpoch + refreshInterval, retryAfter ?? 0)
            state.rejectedCredentialExpiry = nil
            saveState(state, to: cacheURL)
            return cached()
        case .unauthorized:
            state.failedAt = nowEpoch
            state.blockedUntil = nil
            state.rejectedCredentialExpiry = credentialFingerprint(credential)
            saveState(state, to: cacheURL)
            return cached()
        case .failure:
            state.failedAt = nowEpoch
            state.blockedUntil = nil
            state.rejectedCredentialExpiry = nil
            saveState(state, to: cacheURL)
            return cached()
        }

        guard let snapshot = snapshot(from: payload, updated: nowEpoch) else {
            state.failedAt = nowEpoch
            state.blockedUntil = nil
            state.rejectedCredentialExpiry = nil
            saveState(state, to: cacheURL)
            return cached()
        }

        state.fetchedAt = nowEpoch
        state.failedAt = 0
        state.blockedUntil = nil
        state.rejectedCredentialExpiry = nil
        state.snapshot = snapshot
        saveState(state, to: cacheURL)
        return dictionary(from: snapshot, nowEpoch: nowEpoch)
    }

    private static func loadCredential() -> Credential? {
        let executable = "/usr/bin/security"
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }

        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [
            "find-generic-password", "-s", "Claude Code-credentials", "-w",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        guard finished.wait(timeout: .now() + 3) == .success else {
            process.terminate()
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0,
              !data.isEmpty,
              data.count <= maxCredentialBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String,
              !token.isEmpty,
              token.utf8.count <= 32_768,
              token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let rawExpiry = (oauth["expiresAt"] as? NSNumber)?.int64Value
        let expiry = rawExpiry.map { $0 < 10_000_000_000 ? $0 * 1000 : $0 }
        return Credential(accessToken: token, expiresAtMilliseconds: expiry)
    }

    private static func requestQuota(accessToken: String) -> RequestResult {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        let delegate = ClaudeQuotaNoRedirectDelegate()
        let session = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }

        let request = makeRequest(
            accessToken: accessToken,
            claudeVersion: claudeCodeVersion
        )

        let finished = DispatchSemaphore(value: 0)
        var responseData: Data?
        var response: HTTPURLResponse?
        let task = session.dataTask(with: request) { data, urlResponse, _ in
            responseData = data
            response = urlResponse as? HTTPURLResponse
            finished.signal()
        }
        task.resume()
        guard finished.wait(timeout: .now() + 9) == .success else {
            task.cancel()
            return .failure
        }
        guard let response,
              response.url?.scheme?.lowercased() == "https",
              response.url?.host?.lowercased() == "api.anthropic.com"
        else { return .failure }
        if response.statusCode == 401 || response.statusCode == 403 {
            return .unauthorized
        }
        if response.statusCode == 429 {
            return .rateLimited(
                retryAfter: retryAfterEpoch(
                    response.value(forHTTPHeaderField: "Retry-After"),
                    nowEpoch: Int(Date().timeIntervalSince1970)
                )
            )
        }
        guard response.statusCode == 200,
              let responseData,
              !responseData.isEmpty,
              responseData.count <= maxResponseBytes,
              let payload = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any]
        else { return .failure }
        return .success(payload)
    }

    static func makeRequest(accessToken: String, claudeVersion: String?) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(betaHeader, forHTTPHeaderField: "anthropic-beta")
        let version = normalizedClaudeCodeVersion(claudeVersion) ?? fallbackClaudeCodeVersion
        request.setValue("claude-code/\(version)", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func retryAfterEpoch(_ raw: String?, nowEpoch: Int) -> Int? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value), seconds >= 0 {
            return nowEpoch + Int(seconds.rounded(.up))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        return formatter.date(from: value).map { Int($0.timeIntervalSince1970) }
    }

    private static func normalizedClaudeCodeVersion(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let token = raw.split(whereSeparator: \.isWhitespace).first.map(String.init),
              token.count <= 64,
              token.range(
                  of: #"^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$"#,
                  options: .regularExpression
              ) != nil else { return nil }
        return token
    }

    static func claudeExecutableCandidates(
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        fileManager: FileManager = .default
    ) -> [String] {
        var rawCandidates: [String] = [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]

        if let pathEnv {
            for entry in pathEnv.split(separator: ":").map(String.init) {
                guard entry.hasPrefix("/") else { continue }
                let path = URL(fileURLWithPath: entry, isDirectory: true)
                    .appendingPathComponent("claude").standardizedFileURL.path
                rawCandidates.append(path)
            }
        }

        rawCandidates.append(contentsOf: [
            "\(home)/.volta/bin/claude",
            "\(home)/.bun/bin/claude",
            "\(home)/.npm-global/bin/claude",
            "\(home)/.fnm/current/bin/claude",
            "\(home)/.local/share/fnm/aliases/default/bin/claude",
            "\(home)/Library/Application Support/fnm/aliases/default/bin/claude",
            "\(home)/.asdf/shims/claude",
            "\(home)/.local/share/mise/shims/claude",
        ])

        rawCandidates.append(contentsOf: versionedClaudeCandidates(
            root: "\(home)/.nvm/versions/node",
            suffix: "bin/claude",
            fileManager: fileManager
        ))
        for fnmRoot in [
            "\(home)/.fnm/node-versions",
            "\(home)/.local/share/fnm/node-versions",
            "\(home)/Library/Application Support/fnm/node-versions",
        ] {
            rawCandidates.append(contentsOf: versionedClaudeCandidates(
                root: fnmRoot,
                suffix: "installation/bin/claude",
                fileManager: fileManager
            ))
        }

        var seen = Set<String>()
        var executables: [String] = []
        for candidate in rawCandidates {
            let standardized = URL(fileURLWithPath: candidate).standardizedFileURL.path
            guard seen.insert(standardized).inserted else { continue }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: standardized, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  fileManager.isExecutableFile(atPath: standardized) else { continue }
            executables.append(standardized)
        }
        return executables
    }

    private static func versionedClaudeCandidates(
        root: String,
        suffix: String,
        fileManager: FileManager
    ) -> [String] {
        guard let entries = try? fileManager.contentsOfDirectory(atPath: root) else {
            return []
        }
        let sorted = entries.sorted {
            $0.localizedStandardCompare($1) == .orderedDescending
        }
        return sorted.map { entry in
            URL(fileURLWithPath: root, isDirectory: true)
                .appendingPathComponent(entry, isDirectory: true)
                .appendingPathComponent(suffix)
                .standardizedFileURL.path
        }
    }

    static func detectClaudeCodeVersion(
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        fileManager: FileManager = .default,
        timeoutSeconds: TimeInterval = 2
    ) -> String? {
        let candidates = claudeExecutableCandidates(
            home: home,
            pathEnv: pathEnv,
            fileManager: fileManager
        )
        guard !candidates.isEmpty else { return nil }

        let deadline = Date().addingTimeInterval(max(0.05, timeoutSeconds))
        for executable in candidates.prefix(4) {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return nil }
            if let version = readClaudeVersion(
                executable: executable,
                pathEnv: pathEnv,
                timeoutSeconds: remaining
            ) {
                return version
            }
        }
        return nil
    }

    private static func readClaudeVersion(
        executable: String,
        pathEnv: String?,
        timeoutSeconds: TimeInterval
    ) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["--version"]
        var environment = ProcessInfo.processInfo.environment
        let binDir = URL(fileURLWithPath: executable).deletingLastPathComponent().path
        let existingPath = pathEnv ?? environment["PATH"] ?? ""
        let pathParts = ([binDir, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            + existingPath.split(separator: ":").map(String.init))
            .filter { !$0.isEmpty }
        var seenDirs = Set<String>()
        environment["PATH"] = pathParts.filter { seenDirs.insert($0).inserted }.joined(separator: ":")
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        guard finished.wait(timeout: .now() + timeoutSeconds) == .success else {
            process.terminate()
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0,
              !data.isEmpty,
              data.count <= 4096,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return normalizedClaudeCodeVersion(value)
    }

    private static func credentialFingerprint(_ credential: Credential) -> Int64 {
        credential.expiresAtMilliseconds ?? 0
    }

    private static func credentialIsUsable(_ credential: Credential, nowEpoch: Int) -> Bool {
        guard let expiry = credential.expiresAtMilliseconds else { return true }
        return expiry > Int64(nowEpoch + 30) * 1000
    }

    private static func snapshot(from payload: [String: Any], updated: Int) -> Snapshot? {
        let fiveHour = payload["five_hour"] as? [String: Any] ?? [:]
        let sevenDay = payload["seven_day"] as? [String: Any] ?? [:]
        let fable = (payload["limits"] as? [[String: Any]])?.first { limit in
            guard limit["kind"] as? String == "weekly_scoped",
                  let scope = limit["scope"] as? [String: Any],
                  let model = scope["model"] as? [String: Any],
                  let name = model["display_name"] as? String else { return false }
            return name.caseInsensitiveCompare("Fable") == .orderedSame
        } ?? [:]
        let value = Snapshot(
            q5: percentage(fiveHour["utilization"]),
            q5Reset: isoToEpoch(fiveHour["resets_at"] as? String),
            q7: percentage(sevenDay["utilization"]),
            q7Reset: isoToEpoch(sevenDay["resets_at"] as? String),
            qf: percentage(fable["percent"]),
            qfReset: isoToEpoch(fable["resets_at"] as? String),
            updated: updated
        )
        return value.q5 != nil || value.q7 != nil || value.qf != nil ? value : nil
    }

    private static func percentage(_ raw: Any?) -> Double? {
        guard let value = (raw as? NSNumber)?.doubleValue,
              value.isFinite,
              (0...100).contains(value) else { return nil }
        return value
    }

    private static func isoToEpoch(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) { return Int(date.timeIntervalSince1970) }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw).map { Int($0.timeIntervalSince1970) }
    }

    // 只看 5h 和周额度：模型专属窗口用尽后其他模型还能用，读数还会变。
    private static func isExhausted(_ snapshot: Snapshot, nowEpoch: Int) -> Bool {
        [(snapshot.q5, snapshot.q5Reset), (snapshot.q7, snapshot.q7Reset)]
            .contains { used, reset in
                guard let used, let reset else { return false }
                return used >= 100.0 && reset > nowEpoch
            }
    }

    private static func resetReached(_ snapshot: Snapshot, nowEpoch: Int) -> Bool {
        [snapshot.q5Reset, snapshot.q7Reset, snapshot.qfReset]
            .compactMap { $0 }
            .contains { $0 <= nowEpoch }
    }

    private static func dictionary(from snapshot: Snapshot, nowEpoch: Int) -> [String: Any] {
        var result: [String: Any] = ["q_updated": snapshot.updated]
        if let value = snapshot.q5 { result["q5"] = value }
        if let value = snapshot.q5Reset { result["q5_reset"] = value }
        if let value = snapshot.q7 { result["q7"] = value }
        if let value = snapshot.q7Reset { result["q7_reset"] = value }
        if let value = snapshot.qf { result["qf"] = value }
        if let value = snapshot.qfReset { result["qf_reset"] = value }
        let age = nowEpoch - snapshot.updated
        // 耗尽期间读数是故意放慢刷新的，过期线跟着放宽到两个复查间隔。
        let staleAfter = isExhausted(snapshot, nowEpoch: nowEpoch)
            ? 2 * exhaustedRefreshInterval : staleInterval
        let sourceStale = snapshot.updated <= 0 || age > staleAfter || age < -300
        result["q5_stale"] = snapshot.q5 != nil &&
            (sourceStale || (snapshot.q5Reset.map { $0 <= nowEpoch } ?? false))
        result["q7_stale"] = snapshot.q7 != nil &&
            (sourceStale || (snapshot.q7Reset.map { $0 <= nowEpoch } ?? false))
        result["qf_stale"] = snapshot.qf != nil &&
            (sourceStale || (snapshot.qfReset.map { $0 <= nowEpoch } ?? false))
        return result
    }

    private static func loadState(from url: URL) -> State {
        guard let data = try? Data(contentsOf: url),
              data.count <= maxResponseBytes,
              let state = try? JSONDecoder().decode(State.self, from: data),
              state.version == 1 else { return State() }
        return state
    }

    private static func saveState(_ state: State, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
        } catch {
            return
        }
    }
}
