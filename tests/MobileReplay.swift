import Foundation

// Read one set of legacy, phone, trends and widget responses at a time.
// Print counts only. The planner does not import HealthKit or save samples.
@main
struct MobileReplay {
    enum Failure: String, Error {
        case incomplete, missingDay, replay, changedDuringTest, phone, history, widget, totals, empty
    }

    static func plan(_ state: OuraStateResponse, now: Date) throws -> [[HealthEntry]] {
        let summary = state.summary
        guard let data = summary.health, let ring = state.ring.id,
              let date = DateFormatter.dayKey.date(from: summary.selectedDate),
              let day = Calendar.current.dateInterval(of: .day, for: date) else { throw Failure.missingDay }
        let pulse = HealthEntry.readings(data.pulse, metric: .pulse, ring: ring, day: day, now: now)
        let steps = HealthEntry.readings(data.steps, metric: .steps, ring: ring, day: day, now: now)
        var stages: [HealthEntry] = []
        if let night = summary.sleep, let bed = night.bedtimeDate, let wake = night.wakeDate,
           wake >= day.start, wake < day.end {
            stages = HealthEntry.sleep(night.hypnogram ?? [], bed: bed, wake: wake, now: now, ring: ring)
        }
        for (entries, metric) in [(pulse, ExportMetric.pulse), (steps, .steps), (stages, .sleep)] {
            let intervals = entries.map { DateInterval(start: $0.start, end: $0.end) }
            guard Set(entries.map(\.id)).count == entries.count,
                  HealthEntry.uncovered(entries, metric: metric, existing: intervals).isEmpty else {
                throw Failure.replay
            }
        }
        return [pulse, steps, stages]
    }

    static func check() throws {
        let decoder = JSONDecoder()
        var days = 0, samples = 0, bytes = 0, compact = 0
        var unique = Set<String>()
        while let legacy = readLine() {
            guard let phone = readLine(), let history = readLine(), let widget = readLine() else { throw Failure.incomplete }
            let base = try decoder.decode(OuraStateResponse.self, from: Data(legacy.utf8))
            let main = try decoder.decode(OuraStateResponse.self, from: Data(phone.utf8))
            let trend = try decoder.decode(OuraStateResponse.self, from: Data(history.utf8))
            let small = try decoder.decode(WidgetMetricsSnapshot.self, from: Data(widget.utf8))
            guard base.ring.lastSyncAt == main.ring.lastSyncAt,
                  base.ring.lastSyncAt == trend.ring.lastSyncAt else { throw Failure.changedDuringTest }
            let now = Date(timeIntervalSince1970: base.now / 1000)
            let original = try plan(base, now: now)
            guard try plan(main, now: now) == original else { throw Failure.phone }
            guard try plan(trend, now: now) == original else { throw Failure.history }
            guard base.summary.selectedDate == small.day, small == .make(main.summary, main.ring) else { throw Failure.widget }
            guard let timeline = main.summary.timeline,
                  timeline.motion.reduce(0, { $0 + ($1.steps ?? 0) }) == main.summary.totalSteps,
                  main.summary.totalSteps == base.summary.totalSteps,
                  main.summary.activeKcal == base.summary.activeKcal,
                  main.summary.sleep?.score == base.summary.sleep?.score,
                  main.summary.readiness?.score == base.summary.readiness?.score,
                  trend.summary.readiness?.score == base.summary.readiness?.score else { throw Failure.totals }
            for entry in original.joined() {
                guard unique.insert(entry.id).inserted else { throw Failure.replay }
                samples += 1
            }
            days += 1
            bytes += legacy.utf8.count
            compact += phone.utf8.count
        }
        guard days > 0, samples > 0 else { throw Failure.empty }
        print("Swift verified \(days) days, \(samples) unique sample IDs, zero replay additions, matching charts and widgets")
        print("Legacy Health \(bytes) bytes, phone with Health \(compact) bytes")
    }

    static func main() {
        do { try check() }
        catch let failure as Failure {
            print("Mobile response verification failed at \(failure.rawValue)")
            exit(1)
        } catch {
            print("Could not decode a mobile response")
            exit(1)
        }
    }
}
