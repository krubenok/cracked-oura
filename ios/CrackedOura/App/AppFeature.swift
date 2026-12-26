import ComposableArchitecture
import Foundation
import UIKit

public struct ActivityTagDraft: Equatable, Identifiable, Sendable {
    public let id: String = UUID().uuidString
    public var existingId: Int?
    public var isDetected: Bool
    public var dayKey: String
    public var startDate: Date
    public var endDate: Date
    public var activityType: String
    public var title: String
    public var intensity: String
    public var notes: String

    public init(
        existingId: Int? = nil,
        isDetected: Bool = false,
        dayKey: String,
        startDate: Date,
        endDate: Date,
        activityType: String = "strength_training",
        title: String = "Strength Training",
        intensity: String = "moderate",
        notes: String = ""
    ) {
        self.existingId = existingId
        self.isDetected = isDetected
        self.dayKey = dayKey
        self.startDate = startDate
        self.endDate = endDate
        self.activityType = activityType
        self.title = title
        self.intensity = intensity
        self.notes = notes
    }
}

@Reducer
public struct AppFeature {
    @ObservableState
    public struct State: Equatable {
        public var selectedDate: Date = Date()
        public var todayKey: String = DateFormatter.dayKey.string(from: Date())
        public var summary: DaySummary = .empty
        public var tags: [UserTag] = []
        public var ring: RingInfo?
        public var profile: UserProfile = .default
        public var bleStatus: OuraBLEStatus = .idle
        public var isLoadingCloud: Bool = false
        public var cachedAt: Date?
        var lastLoaded: Date?
        public var isLiveActivityActive: Bool = false
        public var showPulse = false
        public var showSettings: Bool = false
        public var showCalendarSheet: Bool = false
        public var activityDraft: ActivityTagDraft?
        public var isSavingActivity: Bool = false
        public var errorMessage: String?
        public var hasTriggeredInitialSync: Bool = false
        public var lastSyncedRingTs: Int = RingCursor.current

        // Persisted configuration
        public var workerURL: String = DeviceSettings.workerURL
        public var syncToken: String = DeviceSettings.syncToken
        public var ringAuthKeyHex: String = DeviceSettings.ringKey
        public var lockedRingTag: String = UserDefaults.standard.string(forKey: "oura_ring_tag") ?? LocalConfig.lockedRingTag

        // A scheduled upload may have advanced the persisted cursor while
        // the dashboard was suspended or a previous request was in flight.
        mutating func acknowledge(_ tick: Int) {
            RingCursor.accept(tick)
            lastSyncedRingTs = max(lastSyncedRingTs, RingCursor.current)
        }

        public var selectedDateKey: String {
            DateFormatter.dayKey.string(from: selectedDate)
        }

        public var isViewingToday: Bool {
            selectedDateKey == todayKey
        }

        public var backgroundSyncing = false
        public var uploading = false
        public var isSyncing: Bool {
            if backgroundSyncing || uploading { return true }
            switch bleStatus {
            case .scanning, .connecting, .authenticating, .syncing:
                return true
            default:
                return false
            }
        }

        public init() {}
    }

    public enum Action: BindableAction, Equatable {
        case binding(BindingAction<State>)
        case onAppear
        case pullToRefresh
        case backgroundSync(Bool)
        case triggerBLESync
        case queueDrained(Int?)
        case fetchCloudState(String?)
        case restoreSnapshot(OuraStateResponse)
        case cloudStateResponse(Result<OuraStateResponse, Error>)
        case bleEvent(OuraBLEEvent)
        case ingestResponse(Result<IngestResponse, Error>)
        case selectDate(Date)
        case previousDay
        case nextDay
        case jumpToToday
        case toggleLiveActivity
        case liveActivityStateChecked(Bool)
        case setSettingsPresented(Bool)
        case setCalendarPresented(Bool)
        case openLogActivity
        case openConfirmDetected(DetectedActivityCandidate)
        case openEditActivity(ConfirmedActivity)
        case closeActivitySheet
        case saveActivity(ActivityUpsertRequest, existingId: Int?)
        case dismissDetectedActivity(DetectedActivityCandidate)
        case deleteActivity(Int)
        case activityMutationResponse(Result<Bool, Error>)
        case saveSettings(String, String, String, String)
        case saveProfile(weightLbs: Double, heightFeet: Int, heightInches: Int)
        case dismissError

        public static func == (lhs: Action, rhs: Action) -> Bool {
            switch (lhs, rhs) {
            case (.queueDrained(let a), .queueDrained(let b)): return a == b
            case (.backgroundSync(let a), .backgroundSync(let b)): return a == b
            case (.binding(let a), .binding(let b)): return a == b
            case let (.restoreSnapshot(a), .restoreSnapshot(b)): return a == b
            case (.onAppear, .onAppear),
                 (.pullToRefresh, .pullToRefresh),
                 (.triggerBLESync, .triggerBLESync),
                 (.previousDay, .previousDay),
                 (.nextDay, .nextDay),
                 (.jumpToToday, .jumpToToday),
                 (.toggleLiveActivity, .toggleLiveActivity),
                 (.openLogActivity, .openLogActivity),
                 (.closeActivitySheet, .closeActivitySheet),
                 (.dismissError, .dismissError):
                return true
            case (.openConfirmDetected(let a), .openConfirmDetected(let b)): return a == b
            case (.openEditActivity(let a), .openEditActivity(let b)): return a == b
            case (.dismissDetectedActivity(let a), .dismissDetectedActivity(let b)): return a == b
            case (.deleteActivity(let a), .deleteActivity(let b)): return a == b
            case (.saveActivity(let r1, let id1), .saveActivity(let r2, let id2)): return r1 == r2 && id1 == id2
            case (.activityMutationResponse(.success(let a)), .activityMutationResponse(.success(let b))): return a == b
            case (.fetchCloudState(let a), .fetchCloudState(let b)): return a == b
            case (.bleEvent(let a), .bleEvent(let b)): return a == b
            case (.selectDate(let a), .selectDate(let b)): return a == b
            case (.liveActivityStateChecked(let a), .liveActivityStateChecked(let b)): return a == b
            case (.setSettingsPresented(let a), .setSettingsPresented(let b)): return a == b
            case (.setCalendarPresented(let a), .setCalendarPresented(let b)): return a == b
            case (.saveSettings(let a, let b, let c, let d), .saveSettings(let e, let f, let g, let h)):
                return (a,b,c,d) == (e,f,g,h)
            case (.saveProfile(let w1, let f1, let i1), .saveProfile(let w2, let f2, let i2)):
                return w1 == w2 && f1 == f2 && i1 == i2
            case (.cloudStateResponse(.success(let a)), .cloudStateResponse(.success(let b))): return a == b
            case (.ingestResponse(.success(let a)), .ingestResponse(.success(let b))): return a == b
            default:
                return false
            }
        }
    }

    @Dependency(\.cloudflareAPI) var api
    @Dependency(\.ouraBluetooth) var ble
    @Dependency(\.haptics) var haptics
    @Dependency(\.liveActivity) var liveActivity

    private enum CancelID { case bleSync, cloud }

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case let .restoreSnapshot(snapshot):
                guard state.isLoadingCloud, state.selectedDateKey == snapshot.summary.selectedDate,
                      snapshot.ring.id?.lowercased() == "0x" + state.lockedRingTag.lowercased() else { return .none }
                state.cachedAt = Date(timeIntervalSince1970: snapshot.now / 1000)
                if state.ring == nil {
                    state.profile = snapshot.profile
                    state.ring = snapshot.ring
                }
                state.summary = snapshot.summary
                state.tags = snapshot.tags ?? []
                // A scoped snapshot gives us a safe starting point even while
                // the Worker request is waiting for connectivity.
                return state.hasTriggeredInitialSync ? .none : .send(.triggerBLESync)

            case .onAppear:
                return .merge(
                    .send(.fetchCloudState(state.selectedDateKey)),
                    .run { send in
                        let running = await liveActivity.isLiveActivityRunning()
                        await send(.liveActivityStateChecked(running))
                    }
                )

            case .pullToRefresh:
                return .merge(
                    .run { _ in await haptics.mediumTap() },
                    .send(.fetchCloudState(state.selectedDateKey)),
                    .send(.triggerBLESync)
                )

            case let .backgroundSync(running):
                state.backgroundSyncing = running
                if running { state.bleStatus = .idle }
                return .none

            case .triggerBLESync:
                guard !state.showPulse, !state.isSyncing else { return .none }
                state.hasTriggeredInitialSync = true
                guard !state.ringAuthKeyHex.isEmpty else { return .none }
                let authKey = state.ringAuthKeyHex
                let ringTag = state.lockedRingTag
                state.bleStatus = .scanning
                let lastTs = max(state.lastSyncedRingTs, state.summary.maxRingTs,
                                 RingCursor.current)
                let url = state.workerURL, token = state.syncToken
                return .run { send in
                    let window = await SyncWindow()
                    var payload: IngestRequest?
                    for await event in ble.startSync(authKey, ringTag, lastTs) {
                        if case let .syncCompleted(result) = event {
                            payload = IngestRequest(ringId: "0x\(ringTag)", events: result.events, status: result.status)
                        }
                        await send(.bleEvent(event))
                    }
                    if let payload {
                        await send(.ingestResponse(Result { try await api.ingest(url, token, payload) }))
                    }
                    await window.end()
                }
                .cancellable(id: CancelID.bleSync, cancelInFlight: true)

            case let .fetchCloudState(dateKey):
                let key = dateKey ?? state.selectedDateKey
                guard key == state.selectedDateKey else { return .none }
                let needsCache = state.ring == nil || state.summary.selectedDate != key
                if needsCache { state.cachedAt = nil; state.lastLoaded = nil }
                state.isLoadingCloud = true
                let url = state.workerURL, token = state.syncToken, ring = "0x" + state.lockedRingTag
                return .run { send in
                    if needsCache, let saved = await SyncOutbox.shared.dashboard(url, token, ring, day: key),
                       !Task.isCancelled {
                        await send(.restoreSnapshot(saved))
                    }
                    let response = await Result { try await api.fetchState(url, token, key) }
                    guard !Task.isCancelled else { return }
                    await send(.cloudStateResponse(response))
                }
                .cancellable(id: CancelID.cloud, cancelInFlight: true)

            case let .cloudStateResponse(.success(resp)):
                guard state.selectedDateKey == resp.summary.selectedDate,
                      resp.ring.id?.lowercased() == "0x" + state.lockedRingTag.lowercased() else { return .none }
                state.cachedAt = nil
                state.lastLoaded = Date(timeIntervalSince1970: resp.now / 1000)
                state.isLoadingCloud = false
                state.todayKey = resp.today
                state.profile = resp.profile
                state.ring = resp.ring
                state.summary = resp.summary
                state.tags = resp.tags ?? []
                state.errorMessage = nil

                state.acknowledge(resp.summary.maxRingTs)

                let shouldInitialSync = !state.hasTriggeredInitialSync
                let snapshot = makeWidgetSnapshot(from: state)
                let today = resp.today == resp.summary.selectedDate
                let shouldUpdateLA = state.isLiveActivityActive && today
                let laState = makeLiveActivityState(from: state)
                return .merge(
                    .run { _ in
                        if today { await liveActivity.syncWidgets(snapshot) }
                        if shouldUpdateLA {
                            _ = await liveActivity.startOrUpdateLiveActivity(laState)
                        }
                    },
                    shouldInitialSync ? .send(.triggerBLESync) : .none
                )

            case let .cloudStateResponse(.failure(error)):
                state.isLoadingCloud = false
                state.cachedAt = state.cachedAt ?? state.lastLoaded
                state.errorMessage = "Cloud sync error: \(error.localizedDescription)"
                return !state.hasTriggeredInitialSync ? .send(.triggerBLESync) : .none

            case let .bleEvent(.statusChanged(status)):
                state.bleStatus = status
                if case .error(let msg) = status {
                    SyncLog.record("Bluetooth sync interrupted")
                    state.errorMessage = msg
                }
                return .none

            case .bleEvent(.syncCompleted):
                state.uploading = true
                return .none

            case let .queueDrained(tick):
                if let tick { state.acknowledge(tick) }
                guard !state.uploading else { return .none }
                return refreshAfterUpload(state)

            case let .ingestResponse(.success(resp)):
                state.uploading = false
                SyncLog.record("Uploaded · \(resp.inserted ?? 0) new records")
                if let maxTs = resp.maxRingTs { state.acknowledge(maxTs) }
                return .merge(
                    .run { _ in await haptics.success() },
                    refreshAfterUpload(state)
                )

            case let .ingestResponse(.failure(error)):
                state.uploading = false
                SyncLog.record("Upload pending")
                state.errorMessage = "Upload failed: \(error.localizedDescription)"
                return .run { _ in await haptics.error() }

            case let .selectDate(date):
                state.selectedDate = date
                state.showCalendarSheet = false
                let key = state.selectedDateKey
                return .merge(
                    .run { _ in await haptics.selectionTick() },
                    .send(.fetchCloudState(key))
                )

            case .previousDay:
                if let prev = Calendar.current.date(byAdding: .day, value: -1, to: state.selectedDate) {
                    return .send(.selectDate(prev))
                }
                return .none

            case .nextDay:
                guard !state.isViewingToday,
                      let next = Calendar.current.date(byAdding: .day, value: 1, to: state.selectedDate)
                else { return .none }
                return .send(.selectDate(next))

            case .jumpToToday:
                return .send(.selectDate(Date()))

            case .toggleLiveActivity:
                if state.isLiveActivityActive {
                    state.isLiveActivityActive = false
                    return .merge(
                        .run { _ in await haptics.lightTap() },
                        .run { _ in await liveActivity.endLiveActivity() }
                    )
                } else {
                    guard state.isViewingToday, state.summary.selectedDate == state.todayKey, state.ring?.lastSyncAt != nil else {
                        state.errorMessage = "Open today’s dashboard to pin a Live Activity."
                        return .none
                    }
                    let laState = makeLiveActivityState(from: state)
                    return .run { send in
                        await haptics.mediumTap()
                        let started = await liveActivity.startOrUpdateLiveActivity(laState)
                        await send(.liveActivityStateChecked(started))
                    }
                }

            case let .liveActivityStateChecked(running):
                state.isLiveActivityActive = running
                return .none

            case let .setSettingsPresented(presented):
                state.showSettings = presented
                return .run { _ in await haptics.lightTap() }

            case let .setCalendarPresented(presented):
                state.showCalendarSheet = presented
                return .run { _ in await haptics.lightTap() }

            case .openLogActivity:
                let cal = Calendar.current
                let now = Date()
                let baseDay = state.selectedDate
                let defaultEnd: Date
                if state.isViewingToday {
                    defaultEnd = now
                } else {
                    defaultEnd = cal.date(bySettingHour: 17, minute: 0, second: 0, of: baseDay) ?? baseDay
                }
                let defaultStart = defaultEnd.addingTimeInterval(-45 * 60)
                state.activityDraft = ActivityTagDraft(
                    dayKey: state.selectedDateKey,
                    startDate: defaultStart,
                    endDate: defaultEnd,
                    activityType: "strength_training",
                    title: "Strength Training",
                    intensity: "moderate"
                )
                return .run { _ in await haptics.lightTap() }

            case let .openConfirmDetected(candidate):
                state.activityDraft = ActivityTagDraft(
                    isDetected: true,
                    dayKey: state.selectedDateKey,
                    startDate: candidate.startDate,
                    endDate: candidate.endDate,
                    activityType: candidate.suggestedType,
                    title: candidate.suggestedTitle,
                    intensity: candidate.peakMet >= 6.5 ? "hard" : "moderate"
                )
                return .run { _ in await haptics.mediumTap() }

            case let .openEditActivity(activity):
                state.activityDraft = ActivityTagDraft(
                    existingId: activity.id,
                    isDetected: false,
                    dayKey: activity.dayKey,
                    startDate: activity.startDate,
                    endDate: activity.endDate,
                    activityType: activity.activityType,
                    title: activity.title,
                    intensity: activity.intensity,
                    notes: activity.notes ?? ""
                )
                return .run { _ in await haptics.lightTap() }

            case .closeActivitySheet:
                state.activityDraft = nil
                state.isSavingActivity = false
                return .none

            case let .saveActivity(payload, existingId):
                state.isSavingActivity = true
                let url = state.workerURL
                let token = state.syncToken
                return .run { send in
                    await send(.activityMutationResponse(
                        Result {
                            try await api.saveActivity(url, token, existingId, payload)
                            return true
                        }
                    ))
                }

            case let .dismissDetectedActivity(candidate):
                let url = state.workerURL
                let token = state.syncToken
                let payload = ActivityUpsertRequest(
                    dayKey: state.selectedDateKey,
                    startMs: candidate.startMs,
                    endMs: candidate.endMs,
                    activityType: candidate.suggestedType,
                    title: candidate.suggestedTitle,
                    intensity: "moderate",
                    status: "dismissed",
                    notes: nil,
                    source: "ios"
                )
                return .run { send in
                    await haptics.lightTap()
                    await send(.activityMutationResponse(
                        Result {
                            try await api.saveActivity(url, token, nil, payload)
                            return true
                        }
                    ))
                }

            case let .deleteActivity(id):
                state.isSavingActivity = true
                let url = state.workerURL
                let token = state.syncToken
                return .run { send in
                    await send(.activityMutationResponse(
                        Result {
                            try await api.deleteActivity(url, token, id)
                            return true
                        }
                    ))
                }

            case .activityMutationResponse(.success):
                state.isSavingActivity = false
                state.activityDraft = nil
                let dateKey = state.selectedDateKey
                return .merge(
                    .run { _ in await haptics.success() },
                    .send(.fetchCloudState(dateKey))
                )

            case let .activityMutationResponse(.failure(error)):
                state.isSavingActivity = false
                state.errorMessage = "Could not save activity: \(error.localizedDescription)"
                return .run { _ in await haptics.error() }

            case let .saveSettings(url, token, key, tag):
                let settings = DeviceSettings(workerURL: url.trimmingCharacters(in: .whitespacesAndNewlines),
                                              syncToken: token.trimmingCharacters(in: .whitespacesAndNewlines),
                                              ringKey: key, ringTag: tag.lowercased())
                let changed = settings.workerURL != state.workerURL || settings.syncToken != state.syncToken ||
                              settings.ringTag != state.lockedRingTag || settings.ringKey != state.ringAuthKeyHex
                guard !changed || !state.isSyncing else {
                    state.errorMessage = "Wait for the current ring sync to finish before switching settings."
                    return .none
                }
                guard !changed || settings.save() else {
                    state.errorMessage = "Check the HTTPS URL, ring settings, and Keychain access."
                    return .none
                }
                if changed {
                    state.workerURL = settings.workerURL
                    state.syncToken = settings.syncToken
                    state.ringAuthKeyHex = settings.ringKey
                    state.lockedRingTag = settings.ringTag
                    state.lastSyncedRingTs = RingCursor.current
                    state.ring = nil
                    state.summary = .empty
                    state.tags = []
                    state.profile = .default
                    state.hasTriggeredInitialSync = false
                    state.bleStatus = .idle
                }
                state.showSettings = false
                return .merge(
                    .run { _ in await haptics.success() },
                    .send(.fetchCloudState(state.selectedDateKey))
                )

            case let .saveProfile(weightLbs, heightFeet, heightInches):
                let totalIn = Double(heightFeet * 12 + heightInches)
                let updated = UserProfile(
                    weightLbs: weightLbs,
                    heightFeet: heightFeet,
                    heightInches: heightInches,
                    weightKg: (weightLbs * 0.45359237 * 100).rounded() / 100,
                    heightCm: (totalIn * 2.54 * 100).rounded() / 100
                )
                state.profile = updated
                let url = state.workerURL
                let token = state.syncToken
                let dateKey = state.selectedDateKey
                return .run { send in
                    _ = try? await api.updateProfile(url, token, updated)
                    await haptics.success()
                    await send(.fetchCloudState(dateKey))
                }

            case .dismissError:
                state.errorMessage = nil
                return .none
            }
        }
    }

    private func refreshAfterUpload(_ state: State) -> Effect<Action> {
        let selected = state.selectedDateKey
        let visible = Effect<Action>.send(.fetchCloudState(selected))
        guard selected != DateFormatter.dayKey.string(from: Date()) else { return visible }
        // Syncing while looking at history must still update today's Health
        // samples, widgets and live status without moving the selected day.
        let url = state.workerURL, token = state.syncToken
        return .merge(visible, .run { _ in
            guard let current = try? await api.fetchState(url, token, nil),
                  url == DeviceSettings.workerURL, token == DeviceSettings.syncToken else { return }
            let metrics = WidgetMetricsSnapshot.make(current.summary, current.ring)
            await liveActivity.syncWidgets(metrics)
            if await liveActivity.isLiveActivityRunning(), let synced = metrics.syncDate {
                _ = await liveActivity.startOrUpdateLiveActivity(.init(
                    restingHeartRate: metrics.restingHeartRate, latestHeartRate: metrics.latestHeartRate,
                    activeCalories: metrics.activeCalories, steps: metrics.steps, batteryLevel: metrics.batteryLevel,
                    isSyncing: false, lastSyncedAt: synced))
            }
        })
    }

    private func makeWidgetSnapshot(from state: State) -> WidgetMetricsSnapshot {
        .make(state.summary, state.ring)
    }

    private func makeLiveActivityState(from state: State) -> OuraLiveActivityAttributes.ContentState {
        OuraLiveActivityAttributes.ContentState(
            restingHeartRate: state.summary.heartRate?.resting ?? state.summary.heartRate?.min,
            latestHeartRate: state.summary.heartRate?.latest,
            activeCalories: state.summary.activeKcal,
            steps: state.summary.totalSteps,
            batteryLevel: state.ring?.battery?.level,
            isSyncing: state.isSyncing,
            lastSyncedAt: makeWidgetSnapshot(from: state).syncDate ?? .distantPast
        )
    }
}

// Request time before the phone locks. Expiration relinquishes the assertion,
// leaving the protected outbox and acknowledged cursor available for retry.
@MainActor
private final class SyncWindow {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "Sync ring") { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
