import CryptoKit
import Foundation

struct WorkerFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if (200..<300).contains(http.statusCode) {
            if http.mimeType == "text/html" {
                throw WorkerFailure(message: "Use the Worker API address in Ring Settings. The website requires browser sign-in.")
            }
            return
        }
        let body = String(decoding: data.prefix(1024), as: UTF8.self)
        if body.contains("D1_DAILY_LIMIT") || (body.contains("D1_ERROR") && body.contains("daily row")) {
            let now = Date()
            let reset = Date(timeIntervalSince1970: (floor(now.timeIntervalSince1970 / 86400) + 1) * 86400)
            throw WorkerFailure(message: "Cloudflare’s daily database limit resets at \(reset.formatted(date: .omitted, time: .shortened)).")
        }
        if [401, 403].contains(http.statusCode) {
            throw WorkerFailure(message: "Check the Worker URL and sync token in Ring Settings (HTTP \(http.statusCode)).")
        }
        throw WorkerFailure(message: "Worker returned HTTP \(http.statusCode).")
    }
}

// Keep a single protected file per destination and ring. A successful response
// acknowledges only the revision that was actually sent, even across awaits.
actor SyncOutbox {
    static let shared = SyncOutbox()
    private let root: URL
    private var sending = Set<URL>()
    private struct Pending: Codable {
        let revision: UUID
        let batches: [IngestRequest]
    }

    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("OuraSync", isDirectory: true)) {
        self.root = root
    }

    private func file(_ base: String, _ token: String, _ ring: String, _ kind: String) -> URL {
        let scope = [base.trimmingCharacters(in: CharacterSet(charactersIn: "/")), token, ring.lowercased()].joined(separator: "\u{0}")
        let id = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(kind + "-" + id)
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var folder = root
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    private func pending(_ url: URL) throws -> Pending? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Pending.self, from: Data(contentsOf: url))
    }

    func snapshot(_ base: String, _ token: String, _ ring: String, data: Data? = nil) throws -> Data? {
        let url = file(base, token, ring, "today")
        if let data { try write(data, to: url); return nil }
        return try? Data(contentsOf: url)
    }

    typealias Upload = @Sendable (IngestRequest) async throws -> IngestResponse

    func sync(_ base: String, _ token: String, _ ring: String, adding input: IngestRequest? = nil,
              upload: Upload) async throws -> IngestResponse? {
        let url = file(base, token, ring, "pending")
        var job = try pending(url)
        if let input {
            guard input.ringId == ring else { throw WorkerFailure(message: "Ring settings changed. Refresh again.") }
            var batches = job?.batches ?? []
            // A second BLE read can repeat the entire unacknowledged interval.
            // Match the database identity and preserve the original observation time.
            var seen = Set(batches.flatMap { $0.events.map { $0.hex } })
            var events = input.events.filter { seen.insert($0.hex).inserted }
            if let prior = batches.last, prior.tzOffsetMin == input.tzOffsetMin {
                batches.removeLast()
                events = prior.events + events
            }
            batches.append(IngestRequest(ringId: ring, tzOffsetMin: input.tzOffsetMin,
                events: events, status: input.status ?? job?.batches.last?.status))
            let updated = Pending(revision: UUID(), batches: batches)
            try write(JSONEncoder().encode(updated), to: url)
            job = updated
        }
        guard var current = job else { return nil }
        guard sending.insert(url).inserted else {
            if input == nil { return nil }
            throw WorkerFailure(message: "Saved on this phone. Another upload is running.")
        }
        defer { sending.remove(url) }
        var reply: IngestResponse?
        do {
            while true {
                for batch in current.batches {
                    reply = try await upload(batch)
                    guard reply?.ok == true else { throw URLError(.badServerResponse) }
                }
                guard let newest = try pending(url) else { return reply }
                if newest.revision == current.revision {
                    try FileManager.default.removeItem(at: url)
                    return reply
                }
                current = newest
            }
        } catch {
            let count = current.batches.reduce(0) { $0 + $1.events.count }
            throw WorkerFailure(message: "\(count) records saved on this phone for retry. \(error.localizedDescription)")
        }
    }
}
