import ActivityKit
import ComposableArchitecture
import Foundation
import WidgetKit

@DependencyClient
public struct LiveActivityClient: Sendable {
    public var syncWidgets: @Sendable (_ snapshot: WidgetMetricsSnapshot) async -> Void
    public var startOrUpdateLiveActivity: @Sendable (_ state: OuraLiveActivityAttributes.ContentState) async -> Bool = { _ in false }
    public var endLiveActivity: @Sendable () async -> Void
    public var isLiveActivityRunning: @Sendable () async -> Bool = { false }
}

extension LiveActivityClient: DependencyKey {
    public static let liveValue = LiveActivityClient(
        syncWidgets: { snapshot in
            if SharedMetricsStore.save(snapshot, for: .current) {
                WidgetCenter.shared.reloadTimelines(ofKind: "OuraMetricsWidget")
            }
        },
        startOrUpdateLiveActivity: { contentState in
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
            let content = ActivityContent(state: contentState, staleDate: contentState.lastSyncedAt.addingTimeInterval(3600))
            if let existing = Activity<OuraLiveActivityAttributes>.activities.first {
                if existing.content.state != contentState { await existing.update(content) }
                return true
            } else {
                do {
                    _ = try Activity.request(
                        attributes: OuraLiveActivityAttributes(ringName: "Oura Ring"),
                        content: content,
                        pushType: nil
                    )
                    return true
                } catch {
                    return false
                }
            }
        },
        endLiveActivity: {
            for activity in Activity<OuraLiveActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        },
        isLiveActivityRunning: {
            !Activity<OuraLiveActivityAttributes>.activities.isEmpty
        }
    )

    public static let testValue = LiveActivityClient()
}

extension DependencyValues {
    public var liveActivity: LiveActivityClient {
        get { self[LiveActivityClient.self] }
        set { self[LiveActivityClient.self] = newValue }
    }
}
