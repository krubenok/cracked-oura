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

let today = DaySummary.empty.selectedDate
let day = TrendDay(.empty, today: today, now: 100)
precondition(day.steps == nil && day.calories == nil && day.readiness == nil)
let window = TrendDay.window(ending: DateFormatter.dayKey.date(from: "2024-03-11")!, days: 28)
precondition(window.count == 28 && Set(window).count == 28 && window.contains("2024-02-29"))
precondition(window.last == "2024-03-11")
_ = try await restoredBox.trends(scope, "token", ringID, adding: day)
let freshBox = SyncOutbox(root: testRoot)
let older = TrendDay(.empty, today: today, now: 50)
let days = try await freshBox.trends(scope, "token", ringID, adding: older)
precondition(days == [today: day])
let isolated = try await freshBox.trends(scope, "other-token", ringID)
precondition(isolated.isEmpty)
print("Trend window, missing metrics, restart, stale response and isolation passed")
precondition(SleepTiming.median([60, 62, 64, 66]) == nil)
precondition(SleepTiming.median([55, 54, 95, 53, 52]) == 54)
let routine = SleepTiming.routine([1430, 1420, 0, 10, 20])
precondition(routine?.minute == 0 && routine?.spread == 12)
precondition(SleepTiming.bedtime(wake: 420, goal: 480, latency: 15) == 1365)
print("Recovery threshold, median, midnight consistency and bedtime passed")
precondition(PersonalInsights.readiness(hrv: 60, usualHRV: 60, low: 55, usualLow: 55, minutes: 480, goal: 480) == 80)
precondition(PersonalInsights.readiness(hrv: 40, usualHRV: 60, low: 65, usualLow: 55, minutes: 340, goal: 480)! < 80)
precondition(PersonalInsights.correlation([(1,1),(2,2),(3,3),(4,4),(5,5)]) == 1)
precondition(PersonalInsights.correlation(Array(repeating: (1,1), count: 7)) == nil)
print("Readiness and activity correlations passed")

let backlog = IngestRequest(ringId: ringID, tzOffsetMin: 420, events: (1...700).reversed().map(reading), status: nil)
do {
    _ = try await freshBox.sync(scope, "token", ringID, adding: backlog) { page in
        if page.events.first?.ringTs == 321 { throw URLError(.notConnectedToInternet) }
        precondition(page.events.map(\.ringTs) == Array(1...320))
        return IngestResponse(ok: true, inserted: 320, totalEvents: 320, maxRingTs: 320)
    }
    fatalError("Expected interrupted upload")
} catch {
    precondition(error.localizedDescription.contains("380 records"))
}
let restarted = SyncOutbox(root: testRoot)
let pendingCount = try await restarted.pendingCount(scope, "token", ringID)
precondition(pendingCount == 380)
let finished = try await restarted.sync(scope, "token", ringID) { page in
    precondition(page.events.first!.ringTs > 320)
    return IngestResponse(ok: true, inserted: page.events.count, totalEvents: nil, maxRingTs: page.events.last!.ringTs)
}
precondition(finished?.inserted == 380 && finished?.maxRingTs == 700)
print("Restart after a partial upload resumes at the first unacknowledged page")

let bins = [
    ChartInterval(ts: 0, sum: 180, count: 3, low: 55, high: 64, steps: 20, vigorous: 0, gait: false),
    ChartInterval(ts: 300000, sum: 82, count: 1, low: 82, high: 82, steps: 31, vigorous: 5, gait: true),
    ChartInterval(ts: 1800000, sum: 60, count: 1, low: 60, high: 60)
]
let merged = ChartInterval.combine(bins, minutes: 10)
precondition(merged.count == 2 && merged[0].sum == 262 && merged[0].count == 4)
precondition(merged[0].low == 55 && merged[0].high == 82 && merged[0].steps == 51)
precondition(merged[0].vigorous == 5 && merged[0].gait == true && merged[1] == bins.last)
precondition(ChartInterval.combine(bins, minutes: 5) == bins)
print("Chart weights, gaps, extremes and movement totals passed")

let fixtureRing = RingInfo(id: ringID, name: "Fixture", status: "ok", authenticated: true, syncing: false,
    rssi: nil, lastSyncAt: 12345, advFlags: nil, battery: nil, version: nil)
let fixtureDates = TrendDay.window(ending: DateFormatter.dayKey.date(from: "2026-12-21")!, days: 34)
func fixture(_ key: String, now: Double = 200) throws -> OuraStateResponse {
    var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(DaySummary.empty)) as! [String: Any]
    fields["selectedDate"] = key
    fields["totalEvents"] = 200
    fields["isPartialDay"] = false
    fields["totalSteps"] = 9010
    fields["activeKcal"] = 240
    fields["motionCount"] = 2
    var summary = try JSONDecoder().decode(DaySummary.self, from: JSONSerialization.data(withJSONObject: fields))
    summary.health = RingReadings(pulse: [.init(tick: 1, ts: 2, value: 65)], steps: [])
    summary.timeline = DayTimeline(pulse: bins, motion: [], temperature: [])
    return OuraStateResponse(mode: "cloudflare", today: "2026-12-25", now: now, profile: .default, ring: fixtureRing,
           summary: summary, tags: nil)
}
for key in fixtureDates.reversed() {
    try await restarted.cacheDashboard(scope, "token", ringID, state: try fixture(key))
}
let recent = await restarted.dashboard(scope, "token", ringID, day: fixtureDates.last!)
let firstMissing = await restarted.dashboard(scope, "token", ringID, day: fixtureDates[3])
let lastKept = await restarted.dashboard(scope, "token", ringID, day: fixtureDates[4])
let wrongRing = await restarted.dashboard(scope, "token", "0xdc", day: fixtureDates.last!)
let wrongToken = await restarted.dashboard(scope, "other", ringID, day: fixtureDates.last!)
let invalid = await restarted.dashboard(scope, "token", ringID, day: "../../2026-12-21")
precondition(recent?.summary.timeline?.pulse == bins && recent?.summary.health == nil)
precondition(firstMissing == nil && lastKept?.summary.selectedDate == fixtureDates[4])
precondition(wrongRing == nil && wrongToken == nil && invalid == nil)
let measured = WidgetMetricsSnapshot.make(recent!.summary, recent!.ring)
precondition(measured.day == fixtureDates.last && measured.lastSyncAt == 12345 && measured.hasData)
precondition(!WidgetMetricsSnapshot.empty.hasData)
print("Scoped 30-day cache, export data exclusion, widget dates and empty states passed")

var logged: [String: TrendDay] = [:]
let week = Array(fixtureDates.prefix(8))
for (i,key) in week.enumerated() {
    let result = try fixture(key)
    let known = TrendDay(result.summary, today: week.last!, now: result.now, labels: i < 3 ? [" Skiing", "SKIING"] : [])
    var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(known)) as! [String: Any]
    fields["minutes"] = (1...3).contains(i) ? 490 : 450
    if i == 6 { fields["partial"] = true }
    logged[key] = try JSONDecoder().decode(TrendDay.self, from: JSONSerialization.data(withJSONObject: fields))
}
let comparisons = TagComparison.results(keys: week, history: logged)
precondition(comparisons == [TagComparison(id: "skiing", tagged: 3, other: 4, minutes: 490, reference: 450)])
precondition(TagComparison.results(keys: week, history: logged.filter { $0.key != week[2] }).isEmpty)
precondition(TagComparison.results(keys: Array(week.prefix(5)), history: logged).isEmpty)
var targets = ActivityGoals(data: Data())
precondition(targets.goal(on: week[0]) == nil)
targets.set(.init(), from: week[1])
targets.set(.init(paused: true), from: week[3])
targets.set(.init(useSteps: false), from: week[5])
let persistedTargets = ActivityGoals(data: try JSONEncoder().encode(targets))
let stats = persistedTargets.performance(keys: week, history: logged)
precondition(stats.checked == 3 && stats.reached == 2 && stats.rest == 2)
precondition(persistedTargets.goal(on: week[0]) == nil && persistedTargets.goal(on: week[2])?.useSteps == true)
print("Journal comparisons, missing dates, changing goals, paused and unfinished days passed")

// Hold the first network call open while appending a second overlapping
// BLE read. Both callers should receive the final acknowledgement.
actor ContendedUpload {
    private var gate: CheckedContinuation<Void, Never>?
    private var ticks = Set<Int>()
    private var requests = 0
    var waiting: Bool { gate != nil }

    func push(_ page: IngestRequest) async -> IngestResponse {
        requests += 1
        if requests == 1 { await withCheckedContinuation { gate = $0 } }
        let count = ticks.count
        ticks.formUnion(page.events.map(\.ringTs))
        return .init(ok: true, inserted: ticks.count - count, totalEvents: ticks.count, maxRingTs: ticks.max())
    }
    func resume() { gate?.resume(); gate = nil }
}
let sink = ContendedUpload()
let parallelUpload: SyncOutbox.Upload = { page in await sink.push(page) }
let active = Task {
    try await freshBox.sync(scope, "token", ringID, adding: first, upload: parallelUpload)
}
for _ in 0..<500 where !(await sink.waiting) { try await Task.sleep(for: .milliseconds(2)) }
let joined = Task {
    try await freshBox.sync(scope, "token", ringID, adding: retry, upload: parallelUpload)
}
for _ in 0..<500 where await freshBox.sendingCount(scope, "token", ringID) != 302 {
    try await Task.sleep(for: .milliseconds(2))
}
let queued = await freshBox.sendingCount(scope, "token", ringID)
precondition(queued == 302)
await sink.resume()
let resultOne = try await active.value
let resultTwo = try await joined.value
precondition(resultOne == resultTwo && resultTwo?.maxRingTs == 302 && resultTwo?.inserted == 302)
let countAfter = try await freshBox.pendingCount(scope, "token", ringID)
precondition(countAfter == 0)
print("Foreground append, overlapping retry, in-flight progress and shared acknowledgement passed")

let shareText = PersonalInsights.report(keys: week, history: logged)
precondition(!shareText.contains("skiing") && !shareText.contains(scope) && !shareText.contains("0xab"))
precondition(shareText.contains("n = 6") && shareText.contains("n = 8"))
print("Share sheet excludes journal text, identifiers and incomplete activity days")
