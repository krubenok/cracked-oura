import BackgroundTasks
import ComposableArchitecture
import SwiftUI

@main
struct CrackedOuraApp: App {
    static let bgRefreshIdentifier = (Bundle.main.bundleIdentifier ?? "com.fullsend.crackedoura") + ".refresh"

    static let store: StoreOf<AppFeature> = {
        DeviceSettings.importIfPresent()
        return Store(initialState: AppFeature.State()) { AppFeature() }
    }()

    @Environment(\.scenePhase) private var scenePhase
    @State private var backgroundedAt: Date?

    var body: some Scene {
        WindowGroup {
            DashboardView(store: Self.store)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                backgroundedAt = Date()
                Self.scheduleBackgroundRefresh()
            } else if phase == .active, let entered = backgroundedAt {
                backgroundedAt = nil
                // iOS can defer App Refresh for hours. Catch up when the user
                // comes back, even if SwiftUI kept the dashboard mounted.
                guard Date().timeIntervalSince(entered) >= 60 else { return }
                if Self.store.isViewingToday && Self.store.todayKey != DateFormatter.dayKey.string(from: Date()) {
                    Self.store.send(.jumpToToday)
                }
                Self.store.send(.fetchCloudState(Self.store.selectedDateKey))
                if !Self.store.isSyncing && !Self.refreshRunning {
                    Self.store.send(.triggerBLESync)
                }
            }
        }
        .backgroundTask(.appRefresh(Self.bgRefreshIdentifier)) {
            await Self.performBackgroundSync()
        }
    }

    private static var refreshRunning = false

    private static func note(_ message: String, schedule: Bool = false) {
        let time = Date().formatted(date: .abbreviated, time: .shortened)
        let key = schedule ? "refreshSchedule" : "refreshOutcome"
        let text = "\(time) · \(message)"
        UserDefaults.standard.set(text, forKey: key)
        #if DEBUG
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(key + ".txt")
        try? text.write(to: file, atomically: true, encoding: .utf8)
        #endif
    }

    private static func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: bgRefreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
            note("Refresh requested", schedule: true)
        } catch {
            note("Request failed (code \((error as NSError).code))", schedule: true)
        }
    }

    private static func performBackgroundSync() async {
        // Schedule the next periodic wake before doing work
        scheduleBackgroundRefresh()
        guard !refreshRunning, !store.isSyncing else {
            note("Another sync is running")
            return
        }
        refreshRunning = true
        defer { refreshRunning = false }
        note("Started")
        let workerURL = DeviceSettings.workerURL
        let syncToken = DeviceSettings.syncToken
        let authKey = DeviceSettings.ringKey
        let ringTag = UserDefaults.standard.string(forKey: "oura_ring_tag") ?? LocalConfig.lockedRingTag
        let lastRingTs = UserDefaults.standard.integer(forKey: "oura_last_ring_ts")

        guard !syncToken.isEmpty else {
            note("Worker token unavailable")
            return
        }

        let ble = OuraBluetoothClient.liveValue
        let api = CloudflareAPIClient.liveValue
        let la = LiveActivityClient.liveValue

        // Run a bounded BLE sync (max 22s so iOS background budget is respected)
        let syncedResult: OuraBLESyncResult? = authKey.isEmpty ? nil : await withTaskGroup(of: OuraBLESyncResult?.self) { group in
            group.addTask {
                for await event in ble.startBackgroundSync(authKey, ringTag, lastRingTs) {
                    if case let .statusChanged(status) = event {
                        switch status {
                        case .scanning: await Self.note("Scanning")
                        case .connecting: await Self.note("Connecting")
                        case .authenticating: await Self.note("Authenticating")
                        case .syncing(let count) where count == 0: await Self.note("Reading history")
                        case .error: await Self.note("Bluetooth error")
                        default: break
                        }
                    }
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
                do { try await Task.sleep(for: .seconds(22)) }
                catch { return nil }
                await ble.stop()
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        if let result = syncedResult {
            let payload = IngestRequest(ringId: "0x\(ringTag)", events: result.events, status: result.status)
            do {
                let reply = try await api.ingest(workerURL, syncToken, payload)
                if let ts = reply.maxRingTs, ts > UserDefaults.standard.integer(forKey: "oura_last_ring_ts") {
                    UserDefaults.standard.set(ts, forKey: "oura_last_ring_ts")
                }
                note(result.partial ? "Partial upload, resuming next time" : "Ring sync complete")
            } catch {
                note(error.localizedDescription)
                return
            }
        } else if authKey.isEmpty {
            note("Cloud only")
        } else {
            let last = UserDefaults.standard.string(forKey: "refreshOutcome")?.components(separatedBy: " · ").last ?? "Started"
            note("Incomplete · " + last)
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
