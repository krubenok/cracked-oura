import ActivityKit
import Foundation

public struct OuraLiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var restingHeartRate: Int?
        public var latestHeartRate: Int?
        public var activeCalories: Int
        public var steps: Int
        public var batteryLevel: Int?
        public var isSyncing: Bool
        public var lastSyncedAt: Date

        public init(
            restingHeartRate: Int?,
            latestHeartRate: Int?,
            activeCalories: Int,
            steps: Int,
            batteryLevel: Int?,
            isSyncing: Bool,
            lastSyncedAt: Date
        ) {
            self.restingHeartRate = restingHeartRate
            self.latestHeartRate = latestHeartRate
            self.activeCalories = activeCalories
            self.steps = steps
            self.batteryLevel = batteryLevel
            self.isSyncing = isSyncing
            self.lastSyncedAt = lastSyncedAt
        }
    }

    public var ringName: String

    public init(ringName: String = "Oura Ring 4") {
        self.ringName = ringName
    }
}
