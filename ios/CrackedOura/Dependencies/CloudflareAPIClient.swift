import ComposableArchitecture
import Foundation
import UIKit

@DependencyClient
public struct CloudflareAPIClient: Sendable {
    public var fetchState: @Sendable (_ baseURL: String, _ token: String, _ date: String?) async throws -> OuraStateResponse
    public var ingest: @Sendable (_ baseURL: String, _ token: String, _ payload: IngestRequest) async throws -> IngestResponse
    public var updateProfile: @Sendable (_ baseURL: String, _ token: String, _ profile: UserProfile) async throws -> UserProfile
    public var saveActivity: @Sendable (_ baseURL: String, _ token: String, _ existingId: Int?, _ payload: ActivityUpsertRequest) async throws -> Void
    public var deleteActivity: @Sendable (_ baseURL: String, _ token: String, _ id: Int) async throws -> Void
}

extension CloudflareAPIClient: DependencyKey {
    public static let liveValue = CloudflareAPIClient(
        fetchState: { baseURL, token, date in
            let ring = "0x" + (UserDefaults.standard.string(forKey: "oura_ring_tag") ?? LocalConfig.lockedRingTag)
            // Do not block dashboard or Health reconciliation behind a multi-day retry.
            Task {
                do {
                    if let reply = try await SyncOutbox.shared.sync(baseURL, token, ring, upload: { page in
                        try await upload(baseURL, token, page)
                    }) {
                        SyncLog.record("Queue drained · \(reply.inserted ?? 0) new records")
                        await MainActor.run {
                            guard baseURL == DeviceSettings.workerURL, token == DeviceSettings.syncToken,
                                  ring == ExportScope.current.ring else { return }
                            if let ts = reply.maxRingTs { RingCursor.accept(ts) }
                            if UIApplication.shared.applicationState == .active {
                                CrackedOuraApp.store.send(.queueDrained(reply.maxRingTs))
                            }
                        }
                    }
                } catch { SyncLog.record("Queued records awaiting retry") }
            }
            let scope = ExportScope(baseURL, token, ring)
            let today = DateFormatter.dayKey.string(from: Date())
            let export = (date == nil || date == today) && scope.active && scope == .current
            var result = try await requestState(baseURL, token, date, ring: ring, health: export)
            try Task.checkCancellation()
            _ = try? await SyncOutbox.shared.trends(baseURL, token, ring, adding: TrendDay(result))
            try? await SyncOutbox.shared.cacheDashboard(baseURL, token, ring, state: result)
            if result.summary.selectedDate == result.today {
                if export {
                    let healthState = result
                    if await MainActor.run(body: { UIApplication.shared.applicationState == .active }) {
                        // Don't make the dashboard wait for HealthKit I/O.
                        Task(priority: .utility) {
                            await HealthExport.shared.save(healthState, scope: scope)
                            await HealthExport.shared.catchUp(healthState, scope: scope)
                        }
                    } else {
                        // Keep scheduled work inside the iOS background budget.
                        await HealthExport.shared.save(healthState, scope: scope)
                    }
                }
                await RingAlerts.refresh(result)
                #if WATCH_COMPANION
                await WatchSender.shared.publish(result)
                #endif
            }
            result.summary.health = nil
            return result
        },
        ingest: { baseURL, token, payload in
            guard let reply = try await SyncOutbox.shared.sync(baseURL, token, payload.ringId, adding: payload, upload: { page in
                try await upload(baseURL, token, page)
            }) else { throw URLError(.badServerResponse) }
            return reply
        },
        updateProfile: { baseURL, token, profile in
            var req = try WorkerRequest.make(baseURL, token, path: "profile")
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = [
                "weightLbs": profile.weightLbs,
                "heightFeet": profile.heightFeet,
                "heightInches": profile.heightInches
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: req)
            try WorkerFailure.check(response, data)
            return profile
        },
        saveActivity: { baseURL, token, existingId, payload in
            let path = existingId.map { "activities/\($0)" } ?? "activities"
            var req = try WorkerRequest.make(baseURL, token, path: path)
            req.httpMethod = existingId != nil ? "PUT" : "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await URLSession.shared.data(for: req)
            try WorkerFailure.check(response, data)
        },
        deleteActivity: { baseURL, token, id in
            var req = try WorkerRequest.make(baseURL, token, path: "activities/\(id)")
            req.httpMethod = "DELETE"
            let (data, response) = try await URLSession.shared.data(for: req)
            try WorkerFailure.check(response, data)
        }
    )

    static func exportState(_ date: String) async throws -> OuraStateResponse {
        try await requestState(DeviceSettings.workerURL, DeviceSettings.syncToken, date,
                               ring: ExportScope.current.ring, health: true, history: true)
    }

    static func trendDay(_ base: String, _ token: String, _ ring: String, date: String) async throws -> TrendDay {
        let response = try await requestState(base, token, date, ring: ring, health: false, history: true)
        try Task.checkCancellation()
        let day = TrendDay(response)
        let saved = try await SyncOutbox.shared.trends(base, token, ring, adding: day)
        return saved[date] ?? day
    }

    private static func requestState(_ baseURL: String, _ token: String, _ date: String?,
                                     ring: String, health: Bool, history: Bool = false) async throws -> OuraStateResponse {
        let selected = date.flatMap(DateFormatter.dayKey.date) ?? Date()
        guard let day = Calendar.current.dateInterval(of: .day, for: selected) else { throw URLError(.badURL) }
        let offset = -TimeZone.current.secondsFromGMT(for: day.start) / 60
        var items = [
            URLQueryItem(name: "tz", value: String(-TimeZone.current.secondsFromGMT() / 60)),
            URLQueryItem(name: "startOffset", value: String(offset)),
            URLQueryItem(name: "dayMinutes", value: String(Int(day.duration / 60))),
            URLQueryItem(name: "view", value: history ? "trends" : "phone"),
            URLQueryItem(name: "ringId", value: ring.lowercased()),
            URLQueryItem(name: "date", value: date ?? DateFormatter.dayKey.string(from: selected))
        ]
        if health { items.append(URLQueryItem(name: "health", value: "1")) }
        var req = try WorkerRequest.make(baseURL, token, path: "state", query: items)
        req.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: req)
        try WorkerFailure.check(response, data)
        try Task.checkCancellation()
        let state = try JSONDecoder().decode(OuraStateResponse.self, from: data)
        guard state.ring.id?.lowercased() == ring.lowercased(),
              date == nil || state.summary.selectedDate == date else {
            throw WorkerFailure(message: "The Worker returned a different ring or date. Check saved settings.")
        }
        return state
    }

    private static func upload(_ baseURL: String, _ token: String, _ payload: IngestRequest) async throws -> IngestResponse {
        var req = try WorkerRequest.make(baseURL, token, path: "ingest")
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // SyncOutbox owns page boundaries and records acknowledgements.
        req.httpBody = try JSONEncoder().encode(payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        try WorkerFailure.check(response, data)
        let reply = try JSONDecoder().decode(IngestResponse.self, from: data)
        guard reply.ok else { throw URLError(.badServerResponse) }
        return reply
    }

    public static let testValue = CloudflareAPIClient()
}

extension DependencyValues {
    public var cloudflareAPI: CloudflareAPIClient {
        get { self[CloudflareAPIClient.self] }
        set { self[CloudflareAPIClient.self] = newValue }
    }
}
