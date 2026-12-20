let testRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: testRoot) }
let scope = "https://ring.example.org"
let ringID = "0xab"
func reading(_ tick: Int) -> IngestEventPayload {
    IngestEventPayload(tag: "0x46", ringTs: tick, eventTimeMs: Int64(tick * 100),
        dayKey: "2026-12-19", hex: "46" + String(tick))
}
let first = IngestRequest(ringId: ringID, tzOffsetMin: 480, events: (1...279).map(reading), status: nil)
let retry = IngestRequest(ringId: ringID, tzOffsetMin: 480, events: (150...302).map(reading), status: nil)
let limited: SyncOutbox.Upload = { _ in
    let response = HTTPURLResponse(url: URL(string: "https://ring.example.org")!, statusCode: 503, httpVersion: nil, headerFields: nil)!
    try WorkerFailure.check(response, Data("D1_DAILY_LIMIT".utf8))
    fatalError("Quota errors must not succeed")
}
for (index, batch) in [first,retry].enumerated() {
    let box = SyncOutbox(root: testRoot)
    do {
        _ = try await box.sync(scope, "token", ringID, adding: batch, upload: limited)
        fatalError("Expected failure")
    } catch {
        precondition(error.localizedDescription.contains(index == 0 ? "279 records" : "302 records"))
        precondition(error.localizedDescription.contains("limit resets"))
    }
}
let restoredBox = SyncOutbox(root: testRoot)
let unexpected: SyncOutbox.Upload = { _ in fatalError("Wrong destination or duplicate upload") }
_ = try await restoredBox.sync(scope, "other", ringID, upload: unexpected)
_ = try await restoredBox.sync(scope, "token", "0xcd", upload: unexpected)
let sent = try await restoredBox.sync(scope, "token", ringID) { request in
    precondition(request.events.map(\.ringTs) == Array(1...302))
    return IngestResponse(ok: true, inserted: 302, totalEvents: 302, maxRingTs: 302)
}
precondition(sent?.maxRingTs == 302)
_ = try await restoredBox.sync(scope, "token", ringID, upload: unexpected)
print("Outbox quota, restart, deduplication, destination isolation and acknowledgement passed")
