import Foundation

enum ClaudeQuotaSource: String, Sendable {
    case claudeLogin, t3Code

    static let defaultsKey = "claudeQuotaSource"
    static let instanceDefaultsKey = "t3ClaudeQuotaInstance"
    static let sharedHistoryInstanceDefaultsKey = "t3ClaudeSharedHistoryInstance"
}

struct T3ClaudeQuota: Sendable {
    struct Reading: Decodable, Equatable, Sendable {
        let usedPercent: Double
        let resetsAt: Date?

        func isStale(checkedAt: Date, now: Date) -> Bool {
            let age = now.timeIntervalSince(checkedAt)
            return age > 30 * 60 || age < -300 || (resetsAt.map { $0 <= now } ?? false)
        }
    }

    struct Instance: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        var checkedAt: Date?
        var session: Reading?
        var weekly: Reading?
        var fable: Reading?

        var hasReading: Bool { session != nil || weekly != nil || fable != nil }
    }

    private struct Settings: Decodable {
        struct Provider: Decodable {
            struct Config: Decodable { var enabled: Bool? }
            let driver: String
            var displayName: String?
            var enabled: Bool?
            var usageAccess: String?
            var config: Config?
        }
        var providerInstances: [String: Provider]?
    }

    private struct ProviderSnapshot: Decodable {
        struct Limits: Decodable {
            struct Window: Decodable {
                let id: String
                var modelIds: [String]?
                var providerIds: [String]?
                let usedPercent: Double
                var resetsAt: String?

                var reading: Reading? {
                    guard (0...100).contains(usedPercent) else { return nil }
                    let reset = resetsAt.flatMap(T3ClaudeQuota.parseDate)
                    guard resetsAt == nil || reset != nil else { return nil }
                    return Reading(usedPercent: usedPercent, resetsAt: reset)
                }

                var isUnscoped: Bool {
                    (modelIds?.isEmpty ?? true) && (providerIds?.isEmpty ?? true)
                }
            }
            let checkedAt: String
            let windows: [Window]
            var unavailable: [String: String]?
        }
        let instanceId: String
        let driver: String
        var displayName: String?
        let enabled: Bool
        var usageLimits: Limits?
    }

    static var localDirectory: URL {
        if let home = ProcessInfo.processInfo.environment["T3CODE_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: NSString(string: home).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3", isDirectory: true)
    }

    static func read(directory: URL = localDirectory, now: Date = Date()) -> [Instance] {
        let decoder = JSONDecoder()
        let settingsURL = directory.appendingPathComponent("userdata/settings.json")
        let cache = directory.appendingPathComponent("caches", isDirectory: true)
        let settings = read(Settings.self, at: settingsURL, decoder: decoder)
        let defaultID = "claudeAgent"
        var providers = settings?.providerInstances ?? [:]
        if providers[defaultID] == nil {
            let defaultCache = cache.appendingPathComponent(defaultID + ".json")
            // T3 supplies the built-in Claude instance even when it is absent from settings.
            if settings != nil || (!FileManager.default.fileExists(atPath: settingsURL.path) &&
                                   FileManager.default.fileExists(atPath: defaultCache.path)) {
                providers[defaultID] = Settings.Provider(driver: defaultID)
            }
        }
        return providers.compactMap { id, config -> Instance? in
            guard config.driver == defaultID, config.enabled != false, config.config?.enabled != false,
                  id.range(of: "^[a-zA-Z][a-zA-Z0-9_-]{0,63}$", options: .regularExpression) != nil
            else { return nil }

            let snapshot = read(ProviderSnapshot.self, at: cache.appendingPathComponent(id + ".json"),
                                decoder: decoder)
            let matching = snapshot.flatMap { $0.instanceId == id && $0.driver == defaultID ? $0 : nil }
            var instance = Instance(id: id, name: config.displayName ?? matching?.displayName
                                    ?? (id == defaultID ? "Claude Code" : id))
            guard config.usageAccess == nil || config.usageAccess == "allowed",
                  let matching, matching.enabled,
                  let limits = matching.usageLimits, limits.unavailable == nil,
                  let checkedAt = parseDate(limits.checkedAt), checkedAt <= now.addingTimeInterval(300)
            else { return instance }
            instance.checkedAt = checkedAt
            instance.session = limits.windows.first { $0.id == "five_hour" && $0.isUnscoped }?.reading
            instance.weekly = limits.windows.first { $0.id == "seven_day" && $0.isUnscoped }?.reading
            instance.fable = limits.windows.first {
                $0.id == "seven_day_fable" && ($0.providerIds?.isEmpty ?? true)
            }?.reading
            return instance
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private static func read<T: Decodable>(_ type: T.Type, at url: URL, decoder: JSONDecoder) -> T? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // Bound the read. T3 provider snapshots include model metadata alongside the limits.
        let maxBytes = 8 * 1024 * 1024
        guard let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private static func parseDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
}
