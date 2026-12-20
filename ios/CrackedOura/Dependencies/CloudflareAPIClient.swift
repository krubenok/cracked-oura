import ComposableArchitecture
import Foundation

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
            // Retry on a cloud refresh even if Bluetooth is unavailable.
            _ = try await SyncOutbox.shared.sync(baseURL, token, ring, upload: { page in
                try await upload(baseURL, token, page)
            })
            let tzMinutes = -TimeZone.current.secondsFromGMT() / 60
            var comps = URLComponents(string: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/state")!
            var items = [URLQueryItem(name: "tz", value: String(tzMinutes))]
            if let date {
                items.append(URLQueryItem(name: "date", value: date))
            }
            comps.queryItems = items

            var req = URLRequest(url: comps.url!)
            if !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            req.setValue("CrackedOura-iOS/1.0", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: req)
            try WorkerFailure.check(response, data)
            let result = try JSONDecoder().decode(OuraStateResponse.self, from: data)
            if result.summary.selectedDate == result.today {
                _ = try? await SyncOutbox.shared.snapshot(baseURL, token, ring, data: data)
            }
            return result
        },
        ingest: { baseURL, token, payload in
            guard let reply = try await SyncOutbox.shared.sync(baseURL, token, payload.ringId, adding: payload, upload: { page in
                try await upload(baseURL, token, page)
            }) else { throw URLError(.badServerResponse) }
            return reply
        },
        updateProfile: { baseURL, token, profile in
            let url = URL(string: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/profile")!
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("CrackedOura-iOS/1.0", forHTTPHeaderField: "User-Agent")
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
            let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let path = existingId != nil ? "/api/activities/\(existingId!)" : "/api/activities"
            let url = URL(string: base + path)!
            var req = URLRequest(url: url)
            req.httpMethod = existingId != nil ? "PUT" : "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            req.setValue("CrackedOura-iOS/1.0", forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await URLSession.shared.data(for: req)
            try WorkerFailure.check(response, data)
        },
        deleteActivity: { baseURL, token, id in
            let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let url = URL(string: base + "/api/activities/\(id)")!
            var req = URLRequest(url: url)
            req.httpMethod = "DELETE"
            if !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            req.setValue("CrackedOura-iOS/1.0", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: req)
            try WorkerFailure.check(response, data)
        }
    )

    private static func upload(_ baseURL: String, _ token: String, _ payload: IngestRequest) async throws -> IngestResponse {
        let url = URL(string: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/ingest")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("CrackedOura-iOS/1.0", forHTTPHeaderField: "User-Agent")
        // Keep each request under the D1 statement budget. Upload oldest
        // events first so a retry resumes from the last confirmed page.
        let events = payload.events.sorted { $0.ringTs < $1.ringTs }
        var inserted = 0
        var last: IngestResponse?
        for start in stride(from: 0, to: max(events.count, 1), by: 40) {
            let page = IngestRequest(ringId: payload.ringId, tzOffsetMin: payload.tzOffsetMin,
                events: Array(events.dropFirst(start).prefix(40)), status: payload.status)
            req.httpBody = try JSONEncoder().encode(page)
            let (data, response) = try await URLSession.shared.data(for: req)
            try WorkerFailure.check(response, data)
            let reply = try JSONDecoder().decode(IngestResponse.self, from: data)
            guard reply.ok else { throw URLError(.badServerResponse) }
            inserted += reply.inserted ?? 0
            last = reply
        }
        return IngestResponse(ok: true, inserted: inserted, totalEvents: last?.totalEvents, maxRingTs: last?.maxRingTs)
    }

    public static let testValue = CloudflareAPIClient()
}

extension DependencyValues {
    public var cloudflareAPI: CloudflareAPIClient {
        get { self[CloudflareAPIClient.self] }
        set { self[CloudflareAPIClient.self] = newValue }
    }
}
