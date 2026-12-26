import BackgroundTasks
import ComposableArchitecture
import SwiftUI

@main
struct CrackedOuraApp: App {
    static let bgRefreshIdentifier = (Bundle.main.bundleIdentifier ?? "com.fullsend.crackedoura") + ".refresh"

    static let store: StoreOf<AppFeature> = {
        DeviceSettings.importIfPresent()
        UserDefaults.standard.register(defaults: ["ringReconnect": true])
        return Store(initialState: AppFeature.State()) { AppFeature() }
    }()

    @Environment(\.scenePhase) private var scenePhase
    @State private var backgroundedAt: Date?

    var body: some Scene {
        WindowGroup {
            DashboardView(store: Self.store)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                    guard UIApplication.shared.applicationState == .active else { return }
                    if Self.store.isViewingToday { Self.store.send(.jumpToToday) }
                    else { Self.store.send(.fetchCloudState(Self.store.selectedDateKey)) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                backgroundedAt = Date()
                Task { await Self.scheduleBackgroundRefresh() }
            } else if phase == .active, let entered = backgroundedAt {
                backgroundedAt = nil
                // iOS can defer App Refresh for hours. Catch up when the user
                // comes back, even if SwiftUI kept the dashboard mounted.
                let rolled = Self.store.todayKey != DateFormatter.dayKey.string(from: Date())
                let freshSync = rolled || Date().timeIntervalSince(entered) >= 60
                let retry = UserDefaults.standard.bool(forKey: ExportScope.current.key + "retry")
                guard freshSync || retry else { return }
                if Self.store.isViewingToday && rolled {
                    Self.store.send(.jumpToToday)
                } else {
                    Self.store.send(.fetchCloudState(Self.store.selectedDateKey))
                }
                if freshSync && !Self.store.isSyncing {
                    Self.store.send(.triggerBLESync)
                }
            }
        }
        .backgroundTask(.appRefresh(Self.bgRefreshIdentifier)) {
            await Self.performBackgroundSync()
        }
    }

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

    private static func scheduleBackgroundRefresh() async {
        // Submitting again replaces the pending request, postponing it on every lock.
        let pending = await BGTaskScheduler.shared.pendingTaskRequests()
        guard !pending.contains(where: { $0.identifier == bgRefreshIdentifier }) else { return }
        let request = BGAppRefreshTaskRequest(identifier: bgRefreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
            note("Refresh requested", schedule: true)
        } catch {
            note("Request failed (code \((error as NSError).code))", schedule: true)
        }
    }

    static func ringReturned() async {
        guard !store.isSyncing, !store.showPulse, !DeviceSettings.ringKey.isEmpty else { return }
        SyncLog.record("Ring back in range")
        if UIApplication.shared.applicationState == .active { store.send(.triggerBLESync) }
        else { await performBackgroundSync() }
    }

    private static func performBackgroundSync() async {
        // Schedule the next periodic wake before doing work
        await scheduleBackgroundRefresh()
        guard !store.showPulse, !store.isSyncing else {
            note("Another sync is running")
            return
        }
        store.send(.backgroundSync(true))
        defer { store.send(.backgroundSync(false)) }
        note("Started")
        defer { SyncLog.record("Background · " + (UserDefaults.standard.string(forKey: "refreshOutcome") ?? "")) }
        let workerURL = DeviceSettings.workerURL
        let syncToken = DeviceSettings.syncToken
        let authKey = DeviceSettings.ringKey
        let ringTag = UserDefaults.standard.string(forKey: "oura_ring_tag") ?? LocalConfig.lockedRingTag
        let lastRingTs = RingCursor.current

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
                // Cancelling the stream ends only this session via onTermination.
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        if Task.isCancelled && syncedResult == nil {
            note("Refresh interrupted by iOS")
            return
        }
        if let result = syncedResult {
            let payload = IngestRequest(ringId: "0x\(ringTag)", events: result.events, status: result.status)
            do {
                let reply = try await api.ingest(workerURL, syncToken, payload)
                if let ts = reply.maxRingTs { RingCursor.accept(ts) }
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
        do {
            let stateResp = try await api.fetchState(workerURL, syncToken, nil)
            if UIApplication.shared.applicationState == .active, store.isViewingToday,
               store.selectedDateKey == stateResp.summary.selectedDate {
                store.send(.cloudStateResponse(.success(stateResp)))
                return
            }
            RingCursor.accept(stateResp.summary.maxRingTs)
            let snapshot = WidgetMetricsSnapshot.make(stateResp.summary, stateResp.ring)
            await la.syncWidgets(snapshot)
            if await la.isLiveActivityRunning() {
                let laState = OuraLiveActivityAttributes.ContentState(
                    restingHeartRate: stateResp.summary.heartRate?.resting,
                    latestHeartRate: stateResp.summary.heartRate?.latest,
                    activeCalories: stateResp.summary.activeKcal,
                    steps: stateResp.summary.totalSteps,
                    batteryLevel: stateResp.ring.battery?.level,
                    isSyncing: false,
                    lastSyncedAt: snapshot.syncDate ?? .distantPast
                )
                _ = await la.startOrUpdateLiveActivity(laState)
            }
        } catch {
            note(syncedResult == nil ? "Cloud refresh failed: \(error.localizedDescription)" :
                 "Ring uploaded, dashboard refresh failed: \(error.localizedDescription)")
        }
    }
}

// Import the former unscoped cursor exactly once, for the paired ring.
enum RingCursor {
    private static var key: String { "oura_last_ring_ts." + DeviceSettings.ringTag.lowercased() }

    static var current: Int {
        let defaults = UserDefaults.standard
        if let legacy = defaults.object(forKey: "oura_last_ring_ts") as? Int {
            if defaults.object(forKey: key) == nil { defaults.set(legacy, forKey: key) }
            defaults.removeObject(forKey: "oura_last_ring_ts")
        }
        return defaults.integer(forKey: key)
    }

    static func accept(_ timestamp: Int) {
        if timestamp > current { UserDefaults.standard.set(timestamp, forKey: key) }
    }
}
