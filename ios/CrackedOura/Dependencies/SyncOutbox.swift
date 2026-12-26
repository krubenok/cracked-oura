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
        if http.statusCode == 503 && (body.contains("exceeded resource limits") || body.contains("1102")) {
            throw WorkerFailure(message: "The Worker ran out of processing time. Pull to retry when ready.")
        }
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
    private var revised = Set<URL>()
    private var progress: [URL: Int] = [:]
    private var joined: [URL: [CheckedContinuation<IngestResponse?, Error>]] = [:]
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

    private struct Checkpoint: Codable {
        let revision: UUID
        let completedPages: Int
    }

    private func pending(_ url: URL) throws -> Pending? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Pending.self, from: Data(contentsOf: url))
    }

    // A checkpoint belongs only to the exact queue revision it acknowledged.
    // A missing checkpoint replays safely through the Worker's packet identity checks.
    private func remaining(_ job: Pending, _ url: URL) -> [IngestRequest] {
        let marker = url.appendingPathExtension("progress")
        guard let bytes = try? Data(contentsOf: marker),
              let progress = try? JSONDecoder().decode(Checkpoint.self, from: bytes),
              progress.revision == job.revision, (0...job.batches.count).contains(progress.completedPages)
        else { return job.batches }
        return Array(job.batches.dropFirst(progress.completedPages))
    }

    private func pages(_ batch: IngestRequest) -> [IngestRequest] {
        let sorted = batch.events.sorted { $0.ringTs < $1.ringTs }
        return stride(from: 0, to: max(1, sorted.count), by: 320).map {
            IngestRequest(ringId: batch.ringId, tzOffsetMin: batch.tzOffsetMin,
                          events: Array(sorted.dropFirst($0).prefix(320)), status: batch.status)
        }
    }

    func snapshot(_ base: String, _ token: String, _ ring: String, data: Data? = nil) throws -> Data? {
        let url = file(base, token, ring, "today")
        if let data { try write(data, to: url); return nil }
        return try? Data(contentsOf: url)
    }

    // Recent dashboards are keyed by account and calendar day. Health export
    // arrays have no UI purpose and must never be replayed from this cache.
    func cacheDashboard(_ base: String, _ token: String, _ ring: String, state: OuraStateResponse) throws {
        let key = state.summary.selectedDate
        guard state.ring.id?.lowercased() == ring.lowercased(),
              let date = DateFormatter.dayKey.date(from: key),
              DateFormatter.dayKey.string(from: date) == key else { return }
        let prefix = file(base, token, ring, "day").lastPathComponent + "-"
        let url = root.appendingPathComponent(prefix + key)
        var dashboard = state
        dashboard.summary.health = nil
        let data = try JSONEncoder().encode(dashboard)
        let isNew = !FileManager.default.fileExists(atPath: url.path)
        try write(data, to: url)
        if key == state.today { try write(data, to: file(base, token, ring, "today")) }
        if isNew {
            let paths = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(prefix) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for older in paths.dropLast(30) { try? FileManager.default.removeItem(at: older) }
        }
    }

    func dashboard(_ base: String, _ token: String, _ ring: String, day: String) -> OuraStateResponse? {
        guard let date = DateFormatter.dayKey.date(from: day), DateFormatter.dayKey.string(from: date) == day else { return nil }
        let name = file(base, token, ring, "day").lastPathComponent + "-" + day
        let url = root.appendingPathComponent(name)
        let old = file(base, token, ring, "today")
        guard let data = (try? Data(contentsOf: url)) ?? (try? Data(contentsOf: old)),
              var state = try? JSONDecoder().decode(OuraStateResponse.self, from: data),
              state.summary.selectedDate == day, state.ring.id?.lowercased() == ring.lowercased() else { return nil }
        state.summary.health = nil
        return state
    }

    func sendingCount(_ base: String, _ token: String, _ ring: String) -> Int? {
        progress[file(base, token, ring, "pending")]
    }

    func pendingCount(_ base: String, _ token: String, _ ring: String) throws -> Int {
        let url = file(base, token, ring, "pending")
        if let count = progress[url] { return count }
        guard let job = try pending(url) else { return 0 }
        return remaining(job, url).reduce(0) { $0 + $1.events.count }
    }

    typealias Upload = @Sendable (IngestRequest) async throws -> IngestResponse

    func sync(_ base: String, _ token: String, _ ring: String, adding input: IngestRequest? = nil,
              upload: Upload) async throws -> IngestResponse? {
        let url = file(base, token, ring, "pending")
        if input == nil && sending.contains(url) { return nil }
        var job = try pending(url)
        if let input {
            guard input.ringId == ring else { throw WorkerFailure(message: "Ring settings changed. Refresh again.") }
            var batches = job.map { remaining($0, url) } ?? []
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
            let updated = Pending(revision: UUID(), batches: batches.flatMap(pages))
            try write(JSONEncoder().encode(updated), to: url)
            if sending.contains(url) {
                revised.insert(url)
                progress[url] = updated.batches.reduce(0) { $0 + $1.events.count }
            }
            job = updated
        }
        guard let current = job else { return nil }
        guard sending.insert(url).inserted else {
            if input == nil { return nil }
            // A foreground sync can append while a scheduled retry awaits
            // the network. Complete both callers with the single drain.
            return try await withCheckedThrowingContinuation { joined[url, default: []].append($0) }
        }
        defer {
            sending.remove(url)
            revised.remove(url)
            progress[url] = nil
        }
        do {
            let result = try await drain(current, at: url, upload: upload)
            for waiter in joined.removeValue(forKey: url) ?? [] { waiter.resume(returning: result) }
            return result
        } catch {
            for waiter in joined.removeValue(forKey: url) ?? [] { waiter.resume(throwing: error) }
            throw error
        }
    }

    private func drain(_ initial: Pending, at url: URL, upload: Upload) async throws -> IngestResponse? {
        var current = initial
        if current.batches.contains(where: { $0.events.count > 320 }) {
            // Upgrade existing queues in place before creating the first checkpoint.
            current = Pending(revision: UUID(), batches: remaining(current, url).flatMap(pages))
            try write(JSONEncoder().encode(current), to: url)
        }
        let marker = url.appendingPathExtension("progress")
        var reply: IngestResponse?
        var inserted = 0
        do {
            while true {
                let todo = remaining(current, url)
                progress[url] = todo.reduce(0) { $0 + $1.events.count }
                var completed = current.batches.count - todo.count
                for batch in todo {
                    try Task.checkCancellation()
                    reply = try await upload(batch)
                    guard reply?.ok == true else { throw URLError(.badServerResponse) }
                    inserted += reply?.inserted ?? 0
                    // An append copied only the unacknowledged suffix. Switch
                    // revisions now so we replay at most this in-flight page.
                    if revised.remove(url) != nil { break }
                    completed += 1
                    let progress = Checkpoint(revision: current.revision, completedPages: completed)
                    try write(JSONEncoder().encode(progress), to: marker)
                    self.progress[url, default: 0] -= batch.events.count
                }
                guard let newest = try pending(url) else { return reply }
                if newest.revision == current.revision {
                    try FileManager.default.removeItem(at: url)
                    try? FileManager.default.removeItem(at: marker)
                    return IngestResponse(ok: true, inserted: inserted, totalEvents: reply?.totalEvents, maxRingTs: reply?.maxRingTs)
                }
                current = newest
            }
        } catch {
            let count = progress[url] ?? remaining(current, url).reduce(0) { $0 + $1.events.count }
            throw WorkerFailure(message: "\(count) records saved on this phone for retry. \(error.localizedDescription)")
        }
    }
}

struct TrendDay: Codable, Equatable {
    let key: String
    let fetchedAt: Double
    let inProgress: Bool
    let readiness, sleep, minutes, resting, hrv, steps, calories: Int?
    let bedtime, wake, lowPulse, latency: Int?
    let timingVersion: Int?
    let tempTenths: Int?
    let daytime: DaytimeSummary?
    let tags: [String]?
    let partial: Bool?

    init(_ state: OuraStateResponse) {
        self.init(state.summary, today: state.today, now: state.now,
                  labels: state.tagLabels ?? state.tags?.map(\.label) ?? [])
    }

    init(_ summary: DaySummary, today: String, now: Double, labels: [String] = []) {
        key = summary.selectedDate
        fetchedAt = now
        inProgress = key == today
        readiness = summary.readiness?.score
        sleep = summary.sleep?.score
        minutes = summary.sleep?.durationMin
        timingVersion = 3
        tags = Array(Set(labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })).sorted()
        partial = summary.isPartialDay
        tempTenths = summary.nightlyMedianTempF.map { Int(($0 * 10).rounded()) }
        daytime = summary.daytime
        lowPulse = summary.sleep?.lowestHrBpm
        latency = summary.sleep?.latencyMin
        if let start = summary.sleep?.bedtimeDate, let end = summary.sleep?.wakeDate,
           start < end, end.timeIntervalSince(start) <= 86400, (minutes ?? 0) > 0 {
            bedtime = SleepTiming.minute(start)
            wake = SleepTiming.minute(end)
        } else {
            bedtime = nil
            wake = nil
        }
        resting = summary.heartRate?.resting
        hrv = summary.hrvRmssd
        steps = summary.totalEvents > 0 ? summary.totalSteps : nil
        calories = summary.totalEvents > 0 ? summary.activeKcal : nil
    }

    static func window(ending date: Date, days: Int) -> [String] {
        (0..<days).reversed().compactMap { offset in
            Calendar.current.date(byAdding: .day, value: -offset, to: date).map(DateFormatter.dayKey.string)
        }
    }
}

extension SyncOutbox {
    func trends(_ base: String, _ token: String, _ ring: String, adding day: TrendDay? = nil) throws -> [String: TrendDay] {
        let url = file(base, token, ring, "trends")
        var history: [String: TrendDay] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            history = try JSONDecoder().decode([String: TrendDay].self, from: Data(contentsOf: url))
        }
        if let day, day.fetchedAt >= (history[day.key]?.fetchedAt ?? 0) {
            history[day.key] = day
            for key in history.keys.sorted().dropLast(90) { history[key] = nil }
            try write(JSONEncoder().encode(history), to: url)
        }
        return history
    }
}

enum SleepTiming {
    static func minute(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    static func median(_ values: [Int]) -> Int? {
        guard values.count >= 5 else { return nil }
        let sorted = values.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2] + 1) / 2
    }

    // Anchor each clock time near the circular median before taking a
    // conventional median. 23:50 and 00:10 are twenty minutes apart.
    static func routine(_ times: [Int]) -> (minute: Int, spread: Int)? {
        guard times.count >= 5 else { return nil }
        func offset(_ value: Int, from center: Int) -> Int { (value - center + 2160) % 1440 - 720 }
        func distance(_ center: Int) -> Int { times.reduce(0) { $0 + abs(offset($1, from: center)) } }
        guard let anchor = times.min(by: { distance($0) < distance($1) }),
              let shifted = median(times.map { 1440 + offset($0, from: anchor) }) else { return nil }
        let center = (anchor + shifted) % 1440
        return (center, Int((Double(distance(center)) / Double(times.count)).rounded()))
    }

    static func bedtime(wake: Int, goal: Int, latency: Int) -> Int {
        (wake + 1440 - goal - latency) % 1440
    }
}

enum PersonalInsights {
    // Plain text for the system share sheet. No notes, tags, samples,
    // account details, device identifiers or Worker addresses.
    static func report(keys: [String], history: [String: TrendDay]) -> String {
        guard let first = keys.first, let last = keys.last else { return "" }
        let days = keys.compactMap { history[$0] }
        var lines = ["Oura Local · \(first) – \(last)", "\(days.count) of \(keys.count) days available"]
        func average(_ title: String, _ unit: String, _ numbers: [Int]) {
            guard !numbers.isEmpty else { return }
            let result = Int((Double(numbers.reduce(0, +)) / Double(numbers.count)).rounded())
            lines.append("\(title) · \(result.formatted()) \(unit) (n = \(numbers.count))")
        }
        average("Sleep", "min", days.compactMap(\.minutes).filter { $0 > 0 })
        average("Sleep score", "/ 100", days.compactMap(\.sleep))
        average("Readiness", "/ 100", days.compactMap(\.readiness))
        average("Resting heart rate", "bpm", days.compactMap(\.resting))
        average("HRV", "ms", days.compactMap(\.hrv))
        let complete = days.filter { !$0.inProgress && $0.partial == false }
        average("Steps", "per day", complete.compactMap(\.steps))
        average("Active energy", "kcal per day", complete.compactMap(\.calories))
        lines.append("Averages of local ring estimates. Activity excludes incomplete days. Missing readings are excluded.")
        return lines.joined(separator: "\n")
    }

    static func readiness(hrv: Int, usualHRV: Int, low: Int, usualLow: Int, minutes: Int, goal: Int) -> Int? {
        guard min(hrv, usualHRV, low, usualLow, minutes, goal) > 0 else { return nil }
        let variability = max(-20, min(10, 50 * (hrv - usualHRV) / usualHRV))
        let pulse = max(-20, min(10, 2 * (usualLow - low)))
        let sleep = max(-30, min(5, (minutes - goal) / 6))
        return max(0, min(100, 80 + variability + pulse + sleep))
    }

    static func correlation(_ pairs: [(Int, Int)]) -> Double? {
        guard pairs.count >= 5 else { return nil }
        let mx = Double(pairs.reduce(0) { $0 + $1.0 }) / Double(pairs.count)
        let my = Double(pairs.reduce(0) { $0 + $1.1 }) / Double(pairs.count)
        var xx = 0.0, yy = 0.0, xy = 0.0
        for (x, y) in pairs {
            let dx = Double(x) - mx, dy = Double(y) - my
            xx += dx * dx
            yy += dy * dy
            xy += dx * dy
        }
        guard xx > 0 && yy > 0 else { return nil }
        return xy / (xx * yy).squareRoot()
    }
}

// Compare a tag with the next night's sleep only when both consecutive
// calendar keys were actually observed. Multiple occurrences count once.
struct TagComparison: Identifiable, Equatable {
    let id: String
    let tagged, other: Int
    let minutes: Int
    let reference: Int
    var difference: Int { minutes - reference }

    static func results(keys: [String], history: [String: TrendDay]) -> [Self] {
        let pairs: [(tags: Set<String>, minutes: Int)] = zip(keys, keys.dropFirst()).compactMap { first, second in
            guard let tags = history[first]?.tags, let minutes = history[second]?.minutes, minutes > 0 else { return nil }
            return (Set(tags), minutes)
        }
        return Set(pairs.flatMap(\.tags)).sorted().compactMap { name in
            let with = pairs.filter { $0.tags.contains(name) }.map(\.minutes)
            let without = pairs.filter { !$0.tags.contains(name) }.map(\.minutes)
            guard with.count >= 3, without.count >= 3 else { return nil }
            func mean(_ values: [Int]) -> Int { (values.reduce(0, +) + values.count / 2) / values.count }
            return Self(id: name, tagged: with.count, other: without.count, minutes: mean(with), reference: mean(without))
        }
    }
}

struct ActivityGoals: Codable, Equatable {
    struct Goal: Codable, Equatable {
        var useSteps = true
        var steps = 8000
        var calories = 400
        var paused = false
        var target: Int { useSteps ? steps : calories }
        var unit: String { useSteps ? "steps" : "active kcal" }
    }

    // Edits start on their effective date. Rest Mode persists until resumed.
    private var changes: [String: Goal] = [:]

    init(data: Data) {
        if let saved = try? JSONDecoder().decode(Self.self, from: data) { self = saved }
    }

    func goal(on key: String) -> Goal? {
        changes.keys.filter { $0 <= key }.max().flatMap { changes[$0] }
    }

    mutating func set(_ goal: Goal, from key: String) {
        changes[key] = goal
    }

    func performance(keys: [String], history: [String: TrendDay]) -> (reached: Int, checked: Int, rest: Int) {
        var reached = 0, checked = 0, rest = 0
        for key in keys {
            guard let goal = goal(on: key) else { continue }
            if goal.paused { rest += 1; continue }
            guard let day = history[key], !day.inProgress, day.partial == false,
                  let value = goal.useSteps ? day.steps : day.calories else { continue }
            checked += 1
            if value >= goal.target { reached += 1 }
        }
        return (reached, checked, rest)
    }
}
