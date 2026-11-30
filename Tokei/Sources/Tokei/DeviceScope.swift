import Foundation

enum DeviceScope: Equatable {
    case all
    case local
    case peer(String)

    static let defaultsKey = "deviceScope"

    var preference: String {
        switch self {
        case .all: return "all"
        case .local: return "local"
        case .peer(let id): return "peer:" + id
        }
    }

    static func load(from defaults: UserDefaults) -> Self {
        guard let saved = defaults.string(forKey: defaultsKey) else {
            let migrated: Self = (defaults.object(forKey: "showAllDevices") as? Bool) == false ? .local : .all
            defaults.set(migrated.preference, forKey: defaultsKey)
            return migrated
        }
        if saved == "local" { return .local }
        if saved.hasPrefix("peer:"), saved.count > 5 { return .peer(String(saved.dropFirst(5))) }
        return .all
    }

    func effective(syncEnabled: Bool, peerIDs: [String]) -> Self {
        guard syncEnabled, !peerIDs.isEmpty else { return .all }
        if case .peer(let id) = self, !peerIDs.contains(id) { return .all }
        return self
    }

    var showsAccountQuotas: Bool { self == .all }
    var includesLocal: Bool {
        if case .peer = self { return false }
        return true
    }

    static let localLedgerKey = "本机" // l10n-ignore: collector's stable device identifier

    var ledgerDeviceKey: String? {
        switch self {
        case .all: return nil
        case .local: return Self.localLedgerKey
        case .peer(let id): return id
        }
    }
}

enum DeviceStatus {
    case online, lagging, offline

    init(lastSync: Date, now: Date = Date()) {
        switch now.timeIntervalSince(lastSync) {
        case ..<3600: self = .online
        case ..<86400: self = .lagging
        default: self = .offline
        }
    }
}
