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
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            return try JSONDecoder().decode(OuraStateResponse.self, from: data)
        },
        ingest: { baseURL, token, payload in
            let url = URL(string: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/ingest")!
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("CrackedOura-iOS/1.0", forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONEncoder().encode(payload)

            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            return try JSONDecoder().decode(IngestResponse.self, from: data)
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
            let (_, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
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
            let (_, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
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
            let (_, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
        }
    )

    public static let testValue = CloudflareAPIClient()
}

extension DependencyValues {
    public var cloudflareAPI: CloudflareAPIClient {
        get { self[CloudflareAPIClient.self] }
        set { self[CloudflareAPIClient.self] = newValue }
    }
}
