import BackgroundTasks
import ComposableArchitecture
import SwiftUI

@main
struct CrackedOuraApp: App {
    static let bgRefreshIdentifier = "com.fullsend.crackedoura.refresh"

    static let store = Store(initialState: AppFeature.State()) {
        AppFeature()
    }

    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            DashboardView(store: Self.store)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                Self.scheduleBackgroundRefresh()
            }
        }
        .backgroundTask(.appRefresh(Self.bgRefreshIdentifier)) {
            await Self.performBackgroundSync()
        }
    }

    private static func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: bgRefreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func performBackgroundSync() async {
        // Schedule the next periodic wake before doing work
        scheduleBackgroundRefresh()

        let workerURL = UserDefaults.standard.string(forKey: "cf_worker_url") ?? LocalConfig.workerURL
        let syncToken = UserDefaults.standard.string(forKey: "cf_sync_token") ?? LocalConfig.syncToken
        let authKey = UserDefaults.standard.string(forKey: "oura_auth_key") ?? LocalConfig.ringAuthKeyHex
        let ringTag = UserDefaults.standard.string(forKey: "oura_ring_tag") ?? LocalConfig.lockedRingTag
        let lastRingTs = UserDefaults.standard.integer(forKey: "oura_last_ring_ts")

        guard !authKey.isEmpty, !syncToken.isEmpty else { return }

        let ble = OuraBluetoothClient.liveValue
        let api = CloudflareAPIClient.liveValue
        let la = LiveActivityClient.liveValue

        // Run a bounded BLE sync (max 22s so iOS background budget is respected)
        let syncedResult: OuraBLESyncResult? = await withTaskGroup(of: OuraBLESyncResult?.self) { group in
            group.addTask {
                for await event in ble.startSync(authKey, ringTag, lastRingTs) {
                    if case .syncCompleted(let result) = event {
                        return result
                    }
                    if case .statusChanged(.error) = event {
                        return nil
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(22))
                await ble.stop()
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        if let result = syncedResult {
            let payload = IngestRequest(ringId: "0x\(ringTag)", events: result.events, status: result.status)
            if let ingestResp = try? await api.ingest(workerURL, syncToken, payload),
               let maxTs = ingestResp.maxRingTs, maxTs > lastRingTs {
                UserDefaults.standard.set(maxTs, forKey: "oura_last_ring_ts")
            }
        }

        // Refresh Home/Lock Screen widgets and active Live Activity from latest Cloudflare state
        if let stateResp = try? await api.fetchState(workerURL, syncToken, nil) {
            if stateResp.summary.maxRingTs > UserDefaults.standard.integer(forKey: "oura_last_ring_ts") {
                UserDefaults.standard.set(stateResp.summary.maxRingTs, forKey: "oura_last_ring_ts")
            }
            let snapshot = WidgetMetricsSnapshot(
                restingHeartRate: stateResp.summary.heartRate?.resting,
                latestHeartRate: stateResp.summary.heartRate?.latest,
                activeCalories: stateResp.summary.activeKcal,
                totalCalories: stateResp.summary.totalKcal,
                steps: stateResp.summary.totalSteps,
                distanceMiles: stateResp.summary.estDistanceMiles,
                batteryLevel: stateResp.ring.battery?.level,
                hrvRmssd: stateResp.summary.hrvRmssd,
                skinTempF: stateResp.summary.latestTemp?.maxF
            )
            await la.syncWidgets(snapshot)
            if await la.isLiveActivityRunning() {
                let laState = OuraLiveActivityAttributes.ContentState(
                    restingHeartRate: stateResp.summary.heartRate?.resting,
                    latestHeartRate: stateResp.summary.heartRate?.latest,
                    activeCalories: stateResp.summary.activeKcal,
                    steps: stateResp.summary.totalSteps,
                    batteryLevel: stateResp.ring.battery?.level,
                    isSyncing: false,
                    lastSyncedAt: Date()
                )
                _ = await la.startOrUpdateLiveActivity(laState)
            }
        }
    }
}
