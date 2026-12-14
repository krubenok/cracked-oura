import Foundation

public enum SharedMetricsStore {
    public static let appGroupID = "group.com.fullsend.crackedoura"
    private static let snapshotKey = "oura_widget_snapshot_v1"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    public static func save(_ snapshot: WidgetMetricsSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: snapshotKey)
        }
    }

    public static func load() -> WidgetMetricsSnapshot {
        guard let data = defaults.data(forKey: snapshotKey),
              let decoded = try? JSONDecoder().decode(WidgetMetricsSnapshot.self, from: data)
        else {
            return .placeholder
        }
        return decoded
    }
}
