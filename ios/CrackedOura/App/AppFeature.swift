import ComposableArchitecture
import Foundation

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
        public var isLiveActivityActive: Bool = false
        public var showSettings: Bool = false
        public var showCalendarSheet: Bool = false
        public var errorMessage: String?
        public var hasTriggeredInitialSync: Bool = false
        public var lastSyncedRingTs: Int = UserDefaults.standard.integer(forKey: "oura_last_ring_ts")

        // Persisted configuration
        public var workerURL: String = UserDefaults.standard.string(forKey: "cf_worker_url") ?? LocalConfig.workerURL
        public var syncToken: String = UserDefaults.standard.string(forKey: "cf_sync_token") ?? LocalConfig.syncToken
        public var ringAuthKeyHex: String = UserDefaults.standard.string(forKey: "oura_auth_key") ?? LocalConfig.ringAuthKeyHex
        public var lockedRingTag: String = UserDefaults.standard.string(forKey: "oura_ring_tag") ?? LocalConfig.lockedRingTag

        public var selectedDateKey: String {
            DateFormatter.dayKey.string(from: selectedDate)
        }

        public var isViewingToday: Bool {
            selectedDateKey == todayKey
        }

        public var isSyncing: Bool {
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
        case triggerBLESync
        case fetchCloudState(String?)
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
        case saveSettings
        case saveProfile(weightLbs: Double, heightFeet: Int, heightInches: Int)
        case dismissError

        public static func == (lhs: Action, rhs: Action) -> Bool {
            switch (lhs, rhs) {
            case (.binding(let a), .binding(let b)): return a == b
            case (.onAppear, .onAppear),
                 (.pullToRefresh, .pullToRefresh),
                 (.triggerBLESync, .triggerBLESync),
                 (.previousDay, .previousDay),
                 (.nextDay, .nextDay),
                 (.jumpToToday, .jumpToToday),
                 (.toggleLiveActivity, .toggleLiveActivity),
                 (.saveSettings, .saveSettings),
                 (.dismissError, .dismissError):
                return true
            case (.fetchCloudState(let a), .fetchCloudState(let b)): return a == b
            case (.bleEvent(let a), .bleEvent(let b)): return a == b
            case (.selectDate(let a), .selectDate(let b)): return a == b
            case (.liveActivityStateChecked(let a), .liveActivityStateChecked(let b)): return a == b
            case (.setSettingsPresented(let a), .setSettingsPresented(let b)): return a == b
            case (.setCalendarPresented(let a), .setCalendarPresented(let b)): return a == b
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

    private enum CancelID { case bleSync }

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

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

            case .triggerBLESync:
                guard !state.isSyncing else { return .none }
                state.hasTriggeredInitialSync = true
                let authKey = state.ringAuthKeyHex
                let ringTag = state.lockedRingTag
                let lastTs = max(state.lastSyncedRingTs, state.summary.maxRingTs)
                return .run { send in
                    for await event in ble.startSync(authKey, ringTag, lastTs) {
                        await send(.bleEvent(event))
                    }
                }
                .cancellable(id: CancelID.bleSync, cancelInFlight: true)

            case let .fetchCloudState(dateKey):
                state.isLoadingCloud = true
                let url = state.workerURL
                let token = state.syncToken
                return .run { send in
                    await send(.cloudStateResponse(
                        Result { try await api.fetchState(url, token, dateKey) }
                    ))
                }

            case let .cloudStateResponse(.success(resp)):
                state.isLoadingCloud = false
                state.todayKey = resp.today
                state.profile = resp.profile
                state.ring = resp.ring
                state.summary = resp.summary
                state.tags = resp.tags ?? []
                state.errorMessage = nil

                if resp.summary.maxRingTs > state.lastSyncedRingTs {
                    state.lastSyncedRingTs = resp.summary.maxRingTs
                    UserDefaults.standard.set(resp.summary.maxRingTs, forKey: "oura_last_ring_ts")
                }

                let shouldInitialSync = !state.hasTriggeredInitialSync
                let snapshot = makeWidgetSnapshot(from: state)
                let shouldUpdateLA = state.isLiveActivityActive && state.isViewingToday
                let laState = makeLiveActivityState(from: state)
                return .merge(
                    .run { _ in
                        await liveActivity.syncWidgets(snapshot)
                        if shouldUpdateLA {
                            _ = await liveActivity.startOrUpdateLiveActivity(laState)
                        }
                    },
                    shouldInitialSync ? .send(.triggerBLESync) : .none
                )

            case let .cloudStateResponse(.failure(error)):
                state.isLoadingCloud = false
                state.errorMessage = "Cloud sync error: \(error.localizedDescription)"
                return !state.hasTriggeredInitialSync ? .send(.triggerBLESync) : .none

            case let .bleEvent(.statusChanged(status)):
                state.bleStatus = status
                if case .error(let msg) = status {
                    state.errorMessage = msg
                }
                return .none

            case let .bleEvent(.syncCompleted(result)):
                let url = state.workerURL
                let token = state.syncToken
                let ringId = "0x\(state.lockedRingTag)"
                let payload = IngestRequest(ringId: ringId, events: result.events, status: result.status)
                return .run { send in
                    await send(.ingestResponse(
                        Result { try await api.ingest(url, token, payload) }
                    ))
                }

            case let .ingestResponse(.success(resp)):
                if let maxTs = resp.maxRingTs, maxTs > state.lastSyncedRingTs {
                    state.lastSyncedRingTs = maxTs
                    UserDefaults.standard.set(maxTs, forKey: "oura_last_ring_ts")
                }
                let dateKey = state.selectedDateKey
                return .merge(
                    .run { _ in await haptics.success() },
                    .send(.fetchCloudState(dateKey))
                )

            case let .ingestResponse(.failure(error)):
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

            case .saveSettings:
                UserDefaults.standard.set(state.workerURL, forKey: "cf_worker_url")
                UserDefaults.standard.set(state.syncToken, forKey: "cf_sync_token")
                UserDefaults.standard.set(state.ringAuthKeyHex, forKey: "oura_auth_key")
                UserDefaults.standard.set(state.lockedRingTag, forKey: "oura_ring_tag")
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

    private func makeWidgetSnapshot(from state: State) -> WidgetMetricsSnapshot {
        WidgetMetricsSnapshot(
            restingHeartRate: state.summary.heartRate?.resting ?? state.summary.heartRate?.min,
            latestHeartRate: state.summary.heartRate?.latest,
            activeCalories: state.summary.activeKcal,
            totalCalories: state.summary.totalKcal,
            steps: state.summary.totalSteps,
            distanceMiles: state.summary.estDistanceMiles,
            batteryLevel: state.ring?.battery?.level,
            hrvRmssd: state.summary.hrvRmssd,
            skinTempF: state.summary.latestTemp?.maxF,
            updatedAt: Date()
        )
    }

    private func makeLiveActivityState(from state: State) -> OuraLiveActivityAttributes.ContentState {
        OuraLiveActivityAttributes.ContentState(
            restingHeartRate: state.summary.heartRate?.resting ?? state.summary.heartRate?.min,
            latestHeartRate: state.summary.heartRate?.latest,
            activeCalories: state.summary.activeKcal,
            steps: state.summary.totalSteps,
            batteryLevel: state.ring?.battery?.level,
            isSyncing: state.isSyncing,
            lastSyncedAt: Date()
        )
    }
}
