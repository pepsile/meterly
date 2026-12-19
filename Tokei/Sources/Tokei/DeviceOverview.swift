import Foundation

struct DeviceOverview {
    let name: String
    let platform: String
    let lastSync: Date?
    let version: String?
    let failed: Bool
    let today: TodayUsage?
    let isLocal: Bool
    var outdated = false
    var share = 0.0

    static func ranked(localName: String, local: Usage?, lastSync: Date?,
                       peers: [PeerDevice], now: Date) -> [Self] {
        var rows = [Self(name: localName, platform: "macOS", lastSync: lastSync,
                         version: local?.collectorVersion, failed: local?.collectionFailed == true,
                         today: local.map(TodayUsage.init), isLocal: true)]
        for peer in peers {
            let platform = peer.platform ?? ""
            let labels = ["darwin": "macOS", "win32": "Windows", "linux": "Linux"]
            rows.append(Self(name: peer.deviceId, platform: labels[platform] ?? platform,
                             lastSync: peer.lastSync, version: peer.usage.collectorVersion,
                             failed: peer.usage.collectionFailed,
                             today: TodayUsage(SyncManager.alignedUsage(for: peer, now: now)), isLocal: false))
        }
        let latest = rows.compactMap(\.version).max { $0.compare($1, options: .numeric) == .orderedAscending }
        func score(_ row: Self) -> Int {
            guard let today = row.today, !today.invalid else { return -1 }
            return today.tokens
        }
        let total = rows.reduce(0.0) { $0 + Double(max(0, score($1))) }
        for i in rows.indices {
            if let latest, let version = rows[i].version {
                rows[i].outdated = version.compare(latest, options: .numeric) == .orderedAscending
            }
            if total > 0 { rows[i].share = Double(max(0, score(rows[i]))) / total }
        }
        return rows.sorted { score($0) == score($1) ? $0.name < $1.name : score($0) > score($1) }
    }
}
