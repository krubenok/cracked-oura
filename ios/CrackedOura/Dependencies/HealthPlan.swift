import Foundation

enum ExportMetric: String, CaseIterable, Sendable {
    case pulse, sleep, steps

    var title: String {
        switch self {
        case .pulse: "Heart rate"
        case .sleep: "Estimated sleep stages"
        case .steps: "Estimated steps"
        }
    }
}

struct HealthEntry: Equatable, Sendable {
    let id: String
    let start, end: Date
    let value: Int
    let stage: String?

    // HealthKit sync IDs protect retries, including a crash after a successful
    // save. Also check time coverage for samples from different sources.
    static func uncovered(_ entries: [Self], metric: ExportMetric, existing: [DateInterval]) -> [Self] {
        guard let first = entries.first, let last = entries.last else { return [] }
        if metric == .sleep {
            // Never splice two hypnograms together or revise an exported night.
            return existing.contains { $0.start < last.end && $0.end > first.start } ? [] : entries
        }
        let sorted = existing.sorted { $0.start < $1.start }
        var index = 0
        return entries.filter { entry in
            let lower = entry.start.addingTimeInterval(metric == .pulse ? -150 : 0)
            let upper = entry.end.addingTimeInterval(metric == .pulse ? 150 : 0)
            while index < sorted.count && sorted[index].end <= lower && sorted[index].start < lower { index += 1 }
            return index == sorted.count || sorted[index].start >= upper
        }
    }

    static func readings(_ input: [RingReadings.Reading], metric: ExportMetric, ring: String,
                         day: DateInterval, now: Date) -> [Self] {
        var seen = Set<Int>()
        var result: [Self] = []
        for point in input.sorted(by: { $0.ts < $1.ts }) {
            guard point.tick > 0, point.ts.isFinite, point.value > 0 else { continue }
            let date = Date(timeIntervalSince1970: point.ts / 1000)
            guard date >= day.start, date < day.end, date <= now else { continue }
            let pulse = metric == .pulse
            guard pulse ? (26...229).contains(point.value) : (point.value <= 180 && date > day.start) else { continue }
            guard seen.insert(point.tick).inserted else { continue }
            // Keep one actual pulse reading per five minutes. Motion packets
            // describe the preceding 30 seconds, never a cumulative day total.
            if let previous = result.last, date.timeIntervalSince(previous.end) < (pulse ? 300 : 30) { continue }
            result.append(Self(id: "oura.\(ring).\(metric.rawValue).\(point.tick)",
                               start: pulse ? date : max(day.start, date.addingTimeInterval(-30)), end: date,
                               value: point.value, stage: nil))
        }
        return result
    }

    static func sleep(_ points: [SleepHypnogramPoint], bed: Date, wake: Date, now: Date, ring: String) -> [Self] {
        guard bed < wake, wake.timeIntervalSince(bed) <= 86400,
              now.timeIntervalSince(wake) >= 7200, !points.isEmpty else { return [] }
        let ordered = points.sorted { $0.ts < $1.ts }
        var result: [Self] = []
        for (i, point) in ordered.enumerated() {
            let start = max(bed, point.date)
            let next = i + 1 < ordered.count ? ordered[i + 1].date : wake
            let end = min(next, wake, point.date.addingTimeInterval(300))
            guard start < end, ["deep", "light", "rem", "awake"].contains(point.stage) else { continue }
            let slot = Int(start.timeIntervalSince1970 / 300)
            result.append(Self(id: "oura.\(ring).sleep.\(slot)", start: start, end: end, value: 0, stage: point.stage))
        }
        guard Set(result.map(\.id)).count == result.count, result.contains(where: { $0.stage != "awake" }) else { return [] }
        return result
    }
}

// A wait window gives Health time to receive steps from a watch or phone.
// Re-evaluate coverage when the window expires, never queue a past decision.
extension HealthEntry {
    static func ready(_ candidates: [Self], now: Date, delay: TimeInterval) -> [Self] {
        let cutoff = now.addingTimeInterval(-delay)
        return candidates.filter { $0.end <= cutoff }
    }
}

struct StepConflict: Identifiable, Equatable, Sendable {
    struct External: Sendable {
        let start, end: Date
        let source: String
    }

    let id: String
    let start, end: Date
    let sources: [String]
    let seconds: TimeInterval

    var complete: Bool { seconds >= end.timeIntervalSince(start) }

    // Collect names and the union of shared time. A phone and a watch may
    // overlap the very same seconds of a single 30-second ring sample.
    static func review(_ entries: [HealthEntry], others: [External]) -> [StepConflict] {
        let sorted = others.sorted { $0.start < $1.start }
        var first = 0
        return entries.sorted { $0.start < $1.start }.compactMap { entry in
            while first < sorted.count, sorted[first].end <= entry.start,
                  sorted[first].start < entry.start { first += 1 }
            var sources = Set<String>()
            var seconds: TimeInterval = 0
            var through = entry.start
            for other in sorted[first...] {
                guard other.start < entry.end else { break }
                guard other.end > entry.start || other.start == entry.start else { continue }
                sources.insert(other.source)
                let end = min(entry.end, other.end)
                seconds += max(0, end.timeIntervalSince(max(through, other.start)))
                through = max(through, end)
            }
            guard !sources.isEmpty else { return nil }
            return Self(id: entry.id, start: entry.start, end: entry.end,
                        sources: sources.sorted(), seconds: seconds)
        }
    }
}
