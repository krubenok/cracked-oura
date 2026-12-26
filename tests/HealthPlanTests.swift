let midnight = Date(timeIntervalSince1970: 1_800_000_000)
let interval = DateInterval(start: midnight, duration: 86400)
func sample(_ tick: Int, _ seconds: Int, _ value: Int = 60) -> RingReadings.Reading {
    .init(tick: tick, ts: midnight.addingTimeInterval(Double(seconds)).timeIntervalSince1970 * 1000, value: value)
}
func plan(_ input: [RingReadings.Reading], _ metric: ExportMetric) -> [HealthEntry] {
    HealthEntry.readings(input, metric: metric, ring: "0xab", day: interval, now: interval.end)
}
let pulse = plan([sample(2, 350), sample(1, 50), sample(1, 51), sample(7, 90), sample(4, -5),
                  sample(3, 90000), sample(5, 700, 0), sample(1, 800)], .pulse)
precondition(pulse.count == 2 && Set(pulse.map(\.id)).count == 2)
precondition(plan([sample(1, 55, 61)], .pulse)[0].id == pulse[0].id)
let watch = DateInterval(start: midnight.addingTimeInterval(90), duration: 0)
precondition(HealthEntry.uncovered(pulse, metric: .pulse, existing: [watch]) == [pulse[1]])
let steps = plan([sample(1, 30, 10), sample(1, 30, 10), sample(3, 45, 5), sample(2, 60, 7)], .steps)
precondition(steps.map(\.value) == [10, 7])
precondition(steps[0].id != pulse[0].id)
let partialOverlap = DateInterval(start: midnight.addingTimeInterval(-20), duration: 25)
precondition(HealthEntry.uncovered(steps, metric: .steps, existing: [partialOverlap]) == [steps[1]])
let bed = midnight.addingTimeInterval(-120)
let wake = midnight.addingTimeInterval(420)
let epochs = [SleepHypnogramPoint(ts: bed.timeIntervalSince1970 * 1000, stage: "light"),
              SleepHypnogramPoint(ts: midnight.timeIntervalSince1970 * 1000, stage: "deep"),
              SleepHypnogramPoint(ts: midnight.addingTimeInterval(300).timeIntervalSince1970 * 1000, stage: "rem")]
let night = HealthEntry.sleep(epochs, bed: bed, wake: wake, now: interval.end, ring: "0xab")
precondition(night.count == 3 && night.first?.start == bed && night.last?.end == wake)
precondition(HealthEntry.sleep(epochs, bed: bed, wake: wake, now: wake, ring: "0xab").isEmpty)
precondition(HealthEntry.uncovered(night, metric: .sleep, existing: [partialOverlap]).isEmpty)
for (entries, metric) in [(night, ExportMetric.sleep), (steps, .steps), (pulse, .pulse)] {
    let written = entries.map { DateInterval(start: $0.start, end: $0.end) }
    precondition(HealthEntry.uncovered(entries, metric: metric, existing: []).count == entries.count)
    precondition(HealthEntry.uncovered(entries, metric: metric, existing: written.reversed()).isEmpty)
}
print("Health export retries, ring tick identity, cross-source overlap, day boundaries and sleep clipping passed")

let twoHours = TimeInterval(7200)
let threshold = midnight.addingTimeInterval(twoHours + 30)
precondition(HealthEntry.ready(steps, now: threshold.addingTimeInterval(-1), delay: twoHours).isEmpty)
precondition(HealthEntry.ready(steps, now: threshold, delay: twoHours) == [steps[0]])
precondition(HealthEntry.ready(steps, now: threshold, delay: 0) == steps)
func other(_ start: Int, _ end: Int, _ name: String = "Phone") -> StepConflict.External {
    .init(start: midnight.addingTimeInterval(Double(start)), end: midnight.addingTimeInterval(Double(end)), source: name)
}
let sources = [other(8, 32), other(-9, 10, "Watch"), other(14, 18, "Watch"), other(46, 52)]
let conflicts = StepConflict.review(steps.reversed(), others: sources)
precondition(conflicts.count == 2 && conflicts[0].sources == ["Phone", "Watch"])
precondition(conflicts[0].seconds == 30 && conflicts[0].complete)
precondition(conflicts[1].seconds == 8 && conflicts[1].sources == ["Phone"] && !conflicts[1].complete)
precondition(StepConflict.review(steps, others: [other(-10,0), other(60,70)]).isEmpty)
precondition(StepConflict.review(steps, others: [other(30,30)]).map(\.id) == [steps[1].id])
let afterDelay = HealthEntry.ready(steps, now: interval.end, delay: twoHours)
let lateSource = DateInterval(start: midnight.addingTimeInterval(39), duration: 8)
precondition(HealthEntry.uncovered(afterDelay, metric: .steps, existing: [lateSource]) == [steps[0]])
print("Delay cutoffs, late data, boundary samples and overlap source grouping passed")
