import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

@main
struct ClaudeCLIQuotaBridgeCheck {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-claude-cli-quota-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try testSuccessAndCache(root: root)
        try testResetForcesRefresh(root: root)
        try testExhaustedQuotaSleepsUntilReset(root: root)
        try testFailureKeepsSnapshotAndBacksOff(root: root)
        try testRateLimitHonorsRetryAfter(root: root)
        try testExpiredCredentialIsRejected(root: root)
        try testRenewedCredentialRetriesImmediately(root: root)
        try testUnauthorizedWaitsForRenewedCredential(root: root)
        try testNetworkFailureKeepsBackoff(root: root)
        try testForcedRefresh(root: root)
        try testRequestHeaders()
        try testVersionDetectionAndCandidateSearch(root: root)
        print("claude cli quota bridge checks passed")
    }

    private static func testSuccessAndCache(root: URL) throws {
        let cache = root.appendingPathComponent("success.json")
        let now = 1_800_000_000
        let token = "test-access-token-never-persist"
        let credential = ClaudeCLIQuotaBridge.Credential(
            accessToken: token,
            expiresAtMilliseconds: Int64(now + 3600) * 1000
        )
        var credentialReads = 0
        var requests = 0
        var receivedToken: String?
        let first = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: {
                credentialReads += 1
                return credential
            },
            requester: { tokenValue in
                requests += 1
                receivedToken = tokenValue
                return .success(payload(now: now, q5: 12.5, q7: 34, qf: 56))
            }
        )
        try expect(number(first?["q5"]) == 12.5, "five-hour quota should be parsed")
        try expect(number(first?["q7"]) == 34, "weekly quota should be parsed")
        try expect(number(first?["qf"]) == 56, "Fable quota should be parsed")
        try expect(receivedToken == token, "request must use the access token in memory")

        let second = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 60,
            cacheURL: cache,
            credentialLoader: {
                credentialReads += 1
                return credential
            },
            requester: { _ in
                requests += 1
                return .failure
            }
        )
        try expect(number(second?["q7"]) == 34, "fresh cache should be reused")
        try expect(credentialReads == 1, "fresh cache should avoid another Keychain read")
        try expect(requests == 1, "fresh cache should avoid another network request")

        let cacheText = try String(contentsOf: cache, encoding: .utf8)
        try expect(!cacheText.contains(token), "cache must not contain the access token")
        let mode = try FileManager.default.attributesOfItem(atPath: cache.path)[.posixPermissions]
        try expect((mode as? NSNumber)?.intValue == 0o600, "quota cache must be owner-only")
    }

    private static func testResetForcesRefresh(root: URL) throws {
        let cache = root.appendingPathComponent("reset.json")
        let now = 1_800_100_000
        let credential = validCredential(now: now)
        var requests = 0
        let firstPayload = payload(now: now, q5: 90, q7: 20, qf: nil, resetOffset: 20)
        let secondPayload = payload(now: now, q5: 2, q7: 20, qf: nil, resetOffset: 3600)
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .success(firstPayload)
            }
        )
        let refreshed = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 21,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .success(secondPayload)
            }
        )
        try expect(number(refreshed?["q5"]) == 2, "a reached reset must bypass the TTL")
        try expect(requests == 2, "reset should trigger one immediate refresh")
    }

    private static func testExhaustedQuotaSleepsUntilReset(root: URL) throws {
        let cache = root.appendingPathComponent("exhausted.json")
        let now = 1_800_150_000
        let credential = validCredential(now: now)
        var requests = 0
        let exhaustedPayload = payload(now: now, q5: 100, q7: 50, qf: nil, resetOffset: 3600)
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .success(exhaustedPayload)
            }
        )
        try expect(requests == 1, "initial fetch should make request")

        let sleeping = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 600,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .failure
            }
        )
        try expect(number(sleeping?["q5"]) == 100, "exhausted cache should be reused")
        try expect(sleeping?["q5_stale"] as? Bool == false, "reused exhausted cache must not look stale")
        try expect(requests == 1, "exhausted quota must slow down polling before reset")

        let stillSleeping = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 3000,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .failure
            }
        )
        try expect(requests == 1, "exhausted quota must keep sleeping past the stale interval")
        try expect(stillSleeping?["q5_stale"] as? Bool == false, "sleeping snapshot must not look stale")
        try expect(stillSleeping?["q7_stale"] as? Bool == false, "sleeping snapshot must not look stale")

        let longCache = root.appendingPathComponent("exhausted-long.json")
        let weekPayload = payload(now: now, q5: 40, q7: 100, qf: nil, resetOffset: 86400)
        for (offset, expected) in [(0, 1), (3000, 1), (3700, 2), (7000, 2)] {
            _ = ClaudeCLIQuotaBridge.fetchQuota(
                nowEpoch: now + offset,
                cacheURL: longCache,
                credentialLoader: { validCredential(now: now + offset) },
                requester: { _ in
                    requests += 1
                    return .success(weekPayload)
                }
            )
            try expect(requests - 1 == expected, "exhausted quota must be rechecked hourly")
        }
        requests = 1

        let freshPayload = payload(now: now + 3601, q5: 10, q7: 50, qf: nil, resetOffset: 3600)
        let renewedCredential = validCredential(now: now + 3601)
        let resetRefreshed = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 3601,
            cacheURL: cache,
            credentialLoader: { renewedCredential },
            requester: { _ in
                requests += 1
                return .success(freshPayload)
            }
        )
        try expect(number(resetRefreshed?["q5"]) == 10, "reset should trigger fresh request")
        try expect(requests == 2, "must query once reset is reached")
    }

    private static func testFailureKeepsSnapshotAndBacksOff(root: URL) throws {
        let cache = root.appendingPathComponent("failure.json")
        let now = 1_800_200_000
        let credential = validCredential(now: now)
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in .success(payload(now: now, q5: 7, q7: 19, qf: nil)) }
        )

        var failedRequests = 0
        let fallback = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 301,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                failedRequests += 1
                return .failure
            }
        )
        let backedOff = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 310,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                failedRequests += 1
                return .failure
            }
        )
        try expect(number(fallback?["q7"]) == 19, "a failed request must retain prior quota")
        try expect(number(backedOff?["q7"]) == 19, "backoff must retain prior quota")
        try expect(failedRequests == 1, "failed requests should be backed off for five minutes")
    }

    private static func testRateLimitHonorsRetryAfter(root: URL) throws {
        let cache = root.appendingPathComponent("rate-limit.json")
        let now = 1_800_250_000
        let credential = validCredential(now: now)
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in .success(payload(now: now, q5: 8, q7: 21, qf: nil)) }
        )

        var requests = 0
        let retryAfter = now + 1_200
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 301,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .rateLimited(retryAfter: retryAfter)
            }
        )
        let blocked = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 900,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .failure
            }
        )
        let refreshed = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: retryAfter + 1,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .success(payload(now: now, q5: 3, q7: 9, qf: nil))
            }
        )
        try expect(number(blocked?["q7"]) == 21, "rate limiting must retain prior quota")
        try expect(number(refreshed?["q7"]) == 9, "request should resume after Retry-After")
        try expect(requests == 2, "Retry-After should suppress intermediate requests")
    }

    private static func testExpiredCredentialIsRejected(root: URL) throws {
        let cache = root.appendingPathComponent("expired.json")
        let now = 1_800_300_000
        var requests = 0
        let result = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: {
                ClaudeCLIQuotaBridge.Credential(
                    accessToken: "expired",
                    expiresAtMilliseconds: Int64(now - 1) * 1000
                )
            },
            requester: { _ in
                requests += 1
                return .success(payload(now: now, q5: 1, q7: 1, qf: nil))
            }
        )
        try expect(result == nil, "expired credentials should not produce quota")
        try expect(requests == 0, "expired credentials should not reach the network")
    }

    private static func testRenewedCredentialRetriesImmediately(root: URL) throws {
        let cache = root.appendingPathComponent("renewed.json")
        let now = 1_800_400_000
        let expired = ClaudeCLIQuotaBridge.Credential(
            accessToken: "expired", expiresAtMilliseconds: Int64(now - 60) * 1000
        )
        var requests = 0
        var reads = 0
        let succeed: (String) -> ClaudeCLIQuotaBridge.RequestResult = { _ in
            requests += 1
            return .success(payload(now: now, q5: 4, q7: 0, qf: nil))
        }
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now, cacheURL: cache,
            credentialLoader: { reads += 1; return expired }, requester: succeed
        )
        try expect(ClaudeCLIQuotaBridge.isWaitingForClaudeCodeLogin(cacheURL: cache),
                   "an expired token should be reported as waiting for Claude Code")
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 60, cacheURL: cache,
            credentialLoader: { reads += 1; return expired }, requester: succeed
        )
        try expect(reads == 2, "auth failures should keep checking for a renewed token")
        try expect(requests == 0, "the same expired token must not reach the network")

        let renewed = validCredential(now: now + 120)
        let result = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 120, cacheURL: cache,
            credentialLoader: { renewed }, requester: succeed
        )
        try expect(requests == 1, "a renewed token should be used inside the failure backoff")
        try expect(number(result?["q7"]) == 0, "the renewed reading should be returned")
        try expect(!ClaudeCLIQuotaBridge.isWaitingForClaudeCodeLogin(cacheURL: cache),
                   "a successful read should clear the login wait")
    }

    private static func testUnauthorizedWaitsForRenewedCredential(root: URL) throws {
        let cache = root.appendingPathComponent("unauthorized.json")
        let now = 1_800_500_000
        let revoked = validCredential(now: now)
        var requests = 0
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now, cacheURL: cache,
            credentialLoader: { revoked },
            requester: { _ in requests += 1; return .unauthorized }
        )
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 60, cacheURL: cache,
            credentialLoader: { revoked },
            requester: { _ in requests += 1; return .unauthorized }
        )
        try expect(requests == 1, "a rejected token must not be retried before backoff")
        let renewed = ClaudeCLIQuotaBridge.Credential(
            accessToken: "renewed", expiresAtMilliseconds: Int64(now + 7200) * 1000
        )
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 90, cacheURL: cache,
            credentialLoader: { renewed },
            requester: { _ in requests += 1; return .success(payload(now: now, q5: 1, q7: 1, qf: nil)) }
        )
        try expect(requests == 2, "a renewed token should retry after a 401 immediately")
    }

    private static func testNetworkFailureKeepsBackoff(root: URL) throws {
        let cache = root.appendingPathComponent("network.json")
        let now = 1_800_600_000
        var reads = 0
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now, cacheURL: cache,
            credentialLoader: { reads += 1; return validCredential(now: now) },
            requester: { _ in .failure }
        )
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 60, cacheURL: cache,
            credentialLoader: { reads += 1; return validCredential(now: now + 60) },
            requester: { _ in .failure }
        )
        try expect(reads == 1, "network failures should not re-read the Keychain during backoff")
        try expect(!ClaudeCLIQuotaBridge.isWaitingForClaudeCodeLogin(cacheURL: cache),
                   "network failures are not login problems")
    }

    private static func testForcedRefresh(root: URL) throws {
        let cache = root.appendingPathComponent("forced.json")
        let now = 1_800_700_000
        let credential = validCredential(now: now)
        var requests = 0
        let request: (Double) -> (String) -> ClaudeCLIQuotaBridge.RequestResult = { q7 in
            { _ in requests += 1; return .success(payload(now: now, q5: 1, q7: q7, qf: nil)) }
        }
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now, cacheURL: cache,
            credentialLoader: { credential }, requester: request(97)
        )
        let upgraded = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 60, cacheURL: cache, force: true,
            credentialLoader: { credential }, requester: request(0)
        )
        try expect(requests == 2, "a forced refresh should skip the fresh cache")
        try expect(number(upgraded?["q7"]) == 0, "a forced refresh should return the new reading")
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 70, cacheURL: cache, force: true,
            credentialLoader: { credential }, requester: request(0)
        )
        try expect(requests == 2, "forced refreshes should be spaced out")

        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 400, cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in requests += 1; return .rateLimited(retryAfter: now + 3000) }
        )
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 500, cacheURL: cache, force: true,
            credentialLoader: { credential }, requester: request(0)
        )
        try expect(requests == 3, "a forced refresh must still honour Retry-After")
    }

    private static func testRequestHeaders() throws {
        let request = ClaudeCLIQuotaBridge.makeRequest(
            accessToken: "header-test-token",
            claudeVersion: "2.1.258 (Claude Code)"
        )
        try expect(
            request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20",
            "OAuth usage request must include the current beta header"
        )
        try expect(
            request.value(forHTTPHeaderField: "User-Agent") == "claude-code/2.1.258",
            "OAuth usage request should identify the installed Claude Code version"
        )
        let fallback = ClaudeCLIQuotaBridge.makeRequest(
            accessToken: "header-test-token",
            claudeVersion: "invalid version"
        )
        try expect(
            fallback.value(forHTTPHeaderField: "User-Agent") == "claude-code/2.1.0",
            "invalid or missing versions should use the conservative fallback"
        )
        try expect(
            ClaudeCLIQuotaBridge.retryAfterEpoch("120", nowEpoch: 1_800_000_000) == 1_800_000_120,
            "Retry-After seconds should be parsed"
        )
    }

    private static func testVersionDetectionAndCandidateSearch(root: URL) throws {
        // 1. Discover candidates across PATH and JS/version manager paths, preferring newest nvm version
        let fakeHome = root.appendingPathComponent("home-candidates")
        let voltaClaude = fakeHome.appendingPathComponent(".volta/bin/claude")
        let bunClaude = fakeHome.appendingPathComponent(".bun/bin/claude")
        let npmClaude = fakeHome.appendingPathComponent(".npm-global/bin/claude")
        let nvmOld = fakeHome.appendingPathComponent(".nvm/versions/node/v20.5.0/bin/claude")
        let nvmNew = fakeHome.appendingPathComponent(".nvm/versions/node/v22.10.0/bin/claude")
        let fnmCurrent = fakeHome.appendingPathComponent(".fnm/current/bin/claude")
        let fnmVersioned = fakeHome.appendingPathComponent(".fnm/node-versions/v22.4.0/installation/bin/claude")
        let pathDir = root.appendingPathComponent("custom path; echo safe")
        let pathClaude = pathDir.appendingPathComponent("claude")
        let dirNamedClaude = root.appendingPathComponent("dir-bin/claude")

        for url in [voltaClaude, bunClaude, npmClaude, nvmOld, nvmNew, fnmCurrent, fnmVersioned, pathClaude] {
            try makeExecutableScript(at: url, body: "#!/bin/sh\necho '2.3.4 (Claude Code)'\n")
        }
        try FileManager.default.createDirectory(at: dirNamedClaude, withIntermediateDirectories: true)

        let pathEnv = ".:relative/bin:\(dirNamedClaude.deletingLastPathComponent().path):\(pathDir.path)"
        let candidates = ClaudeCLIQuotaBridge.claudeExecutableCandidates(
            home: fakeHome.path,
            pathEnv: pathEnv
        )
        try expect(candidates.contains(pathClaude.standardizedFileURL.path), "PATH executable should be discovered")
        try expect(!candidates.contains(dirNamedClaude.standardizedFileURL.path), "directories named claude must be ignored")
        try expect(candidates.contains(voltaClaude.standardizedFileURL.path), "volta claude should be discovered")
        try expect(candidates.contains(bunClaude.standardizedFileURL.path), "bun claude should be discovered")
        try expect(candidates.contains(npmClaude.standardizedFileURL.path), "npm-global claude should be discovered")
        try expect(candidates.contains(fnmCurrent.standardizedFileURL.path), "fnm current claude should be discovered")
        try expect(candidates.contains(fnmVersioned.standardizedFileURL.path), "fnm node-versions claude should be discovered")
        if let newIndex = candidates.firstIndex(of: nvmNew.standardizedFileURL.path),
           let oldIndex = candidates.firstIndex(of: nvmOld.standardizedFileURL.path) {
            try expect(newIndex < oldIndex, "newer nvm node version should be tried before older version")
        } else {
            throw TestFailure.assertion("nvm claude candidates should both be discovered")
        }

        // 2. Version detection via PATH with spaces/shell metacharacters
        let pathOnlyHome = root.appendingPathComponent("home-path-only")
        try FileManager.default.createDirectory(at: pathOnlyHome, withIntermediateDirectories: true)
        let pathVersion = ClaudeCLIQuotaBridge.detectClaudeCodeVersion(
            home: pathOnlyHome.path,
            pathEnv: pathDir.path,
            timeoutSeconds: 2
        )
        try expect(pathVersion == "2.3.4", "PATH claude with special chars should detect version safely")

        // 3. Version detection via nvm chooses newest version
        let nvmHome = root.appendingPathComponent("home-nvm-only")
        try makeExecutableScript(
            at: nvmHome.appendingPathComponent(".nvm/versions/node/v20.1.0/bin/claude"),
            body: "#!/bin/sh\necho '2.1.10 (Claude Code)'\n"
        )
        try makeExecutableScript(
            at: nvmHome.appendingPathComponent(".nvm/versions/node/v22.12.0/bin/claude"),
            body: "#!/bin/sh\necho '2.5.0 (Claude Code)'\n"
        )
        let nvmVersion = ClaudeCLIQuotaBridge.detectClaudeCodeVersion(
            home: nvmHome.path,
            pathEnv: "",
            timeoutSeconds: 2
        )
        try expect(nvmVersion == "2.5.0", "nvm detection should return newest node version's claude version")

        // 4. Version detection via volta
        let voltaHome = root.appendingPathComponent("home-volta-only")
        try makeExecutableScript(
            at: voltaHome.appendingPathComponent(".volta/bin/claude"),
            body: "#!/bin/sh\necho '2.6.1'\n"
        )
        let voltaVersion = ClaudeCLIQuotaBridge.detectClaudeCodeVersion(
            home: voltaHome.path,
            pathEnv: "",
            timeoutSeconds: 2
        )
        try expect(voltaVersion == "2.6.1", "volta claude version should be detected")

        // 5. Timeout enforcement
        let slowHome = root.appendingPathComponent("home-slow")
        try makeExecutableScript(
            at: slowHome.appendingPathComponent(".bun/bin/claude"),
            body: "#!/bin/sh\nsleep 5\necho '2.9.9'\n"
        )
        let start = Date()
        let slowVersion = ClaudeCLIQuotaBridge.detectClaudeCodeVersion(
            home: slowHome.path,
            pathEnv: "",
            timeoutSeconds: 0.25
        )
        let elapsed = Date().timeIntervalSince(start)
        try expect(slowVersion == nil, "hanging claude executable must return nil on timeout")
        try expect(elapsed < 1.5, "timeout should abort promptly (took \(elapsed)s)")
    }

    private static func makeExecutableScript(at url: URL, body: String) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(body.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private static func validCredential(now: Int) -> ClaudeCLIQuotaBridge.Credential {
        ClaudeCLIQuotaBridge.Credential(
            accessToken: "valid-test-token",
            expiresAtMilliseconds: Int64(now + 3600) * 1000
        )
    }

    private static func payload(
        now: Int,
        q5: Double,
        q7: Double,
        qf: Double?,
        resetOffset: Int = 3600
    ) -> [String: Any] {
        let reset = ISO8601DateFormatter().string(
            from: Date(timeIntervalSince1970: TimeInterval(now + resetOffset))
        )
        var limits: [[String: Any]] = []
        if let qf {
            limits.append([
                "kind": "weekly_scoped",
                "percent": qf,
                "resets_at": reset,
                "scope": ["model": ["display_name": "Fable"]],
            ])
        }
        return [
            "five_hour": ["utilization": q5, "resets_at": reset],
            "seven_day": ["utilization": q7, "resets_at": reset],
            "limits": limits,
        ]
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private static func expect(
        _ condition: @autoclosure () throws -> Bool,
        _ message: String
    ) throws {
        if try !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
