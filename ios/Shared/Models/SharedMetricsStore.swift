import Foundation

public enum SharedMetricsStore {
    private static let snapshotKey = "oura_widget_snapshot_v1"

    public static func save(_ snapshot: WidgetMetricsSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            _ = DeviceSettings.store(data.base64EncodedString(), snapshotKey)
        }
    }

    public static func load() -> WidgetMetricsSnapshot {
        guard let encoded = DeviceSettings.read(snapshotKey), let data = Data(base64Encoded: encoded),
              let decoded = try? JSONDecoder().decode(WidgetMetricsSnapshot.self, from: data)
        else {
            return .placeholder
        }
        return decoded
    }
}
