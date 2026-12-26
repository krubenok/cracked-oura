import CryptoKit
import Foundation

struct WidgetDestination: Equatable, Sendable {
    let base, token, ring: String

    static var current: Self {
        Self(base: DeviceSettings.workerURL, token: DeviceSettings.syncToken,
             ring: "0x" + (DeviceSettings.read("widget_ring_tag") ?? DeviceSettings.ringTag).lowercased())
    }

    var identity: String {
        let parts = [base, token, ring].joined(separator: "\u{0}")
        return Data(SHA256.hash(data: Data(parts.utf8))).base64EncodedString()
    }
}

enum SharedMetricsStore {
    private static let snapshotKey = "oura_widget_snapshot_v2"

    struct Saved: Codable {
        let identity: String
        let metrics: WidgetMetricsSnapshot
        let fetchedAt: Date
    }

    @discardableResult
    static func save(_ snapshot: WidgetMetricsSnapshot, for destination: WidgetDestination) -> Bool {
        guard destination == .current, snapshot.day == DateFormatter.dayKey.string(from: Date()) else { return false }
        let current = load(destination)
        if let current, (current.metrics.lastSyncAt ?? 0) > (snapshot.lastSyncAt ?? 0) { return false }
        let changed = current?.metrics != snapshot
        if !changed, let current, Date().timeIntervalSince(current.fetchedAt) < 300 { return false }
        let saved = Saved(identity: destination.identity, metrics: snapshot, fetchedAt: Date())
        guard let data = try? JSONEncoder().encode(saved),
              DeviceSettings.store(data.base64EncodedString(), snapshotKey) else { return false }
        return changed
    }

    static func load(_ destination: WidgetDestination) -> Saved? {
        guard let encoded = DeviceSettings.read(snapshotKey), let data = Data(base64Encoded: encoded),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.identity == destination.identity,
              saved.metrics.day == DateFormatter.dayKey.string(from: Date()) else { return nil }
        return saved
    }
}
