import SwiftUI

struct RecoveryView: View {
    let today: TrendDay?
    let prior: [TrendDay]
    @AppStorage("sleepGoalMinutes") private var goal = 480
    @AppStorage("targetWakeMinute") private var wake = 420
    @AppStorage("customWake") private var customWake = false

    private func clock(_ minute: Int) -> Date {
        // Use a fixed winter day for displaying wall times, independent of
        // whether a local daylight-saving transition skips an hour today.
        Calendar.current.date(from: DateComponents(year: 2024, month: 1, day: 15,
                                                  hour: minute / 60, minute: minute % 60)) ?? Date()
    }

    var body: some View {
        let bedtimes = prior.compactMap(\.bedtime)
        let mornings = SleepTiming.routine(prior.compactMap(\.wake))
        let latency = SleepTiming.median(prior.compactMap(\.latency))
        let target = customWake ? wake : mornings?.minute ?? wake
        let bedtime = SleepTiming.bedtime(wake: target, goal: goal, latency: latency ?? 0)
        VStack(alignment: .leading, spacing: 14) {
            Label("Personal recovery", systemImage: "heart.text.square").font(.headline)
            Text("Today vs. your median from prior nights in this period. Each comparison needs five readings.")
                .font(.footnote).foregroundStyle(.secondary)
            comparison("Overnight HRV", "ms", \.hrv)
            comparison("Lowest sleeping pulse", "bpm", \.lowPulse)
            comparison("Sleep", "min", \.minutes)
            Divider()
            Label("Sleep consistency", systemImage: "moon.stars").font(.headline)
            if let evenings = SleepTiming.routine(bedtimes), let mornings {
                routine("Bedtime", evenings)
                routine("Wake time", mornings)
                Text("Average variation from your usual time across \(bedtimes.count) prior nights.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("\(bedtimes.count) of 5 nights with sleep times. Load history above or keep syncing.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Divider()
            Label("Plan tonight", systemImage: "bed.double").font(.headline)
            Stepper("Sleep goal  \(goal / 60)h \(goal % 60)m", value: $goal, in: 240...720, step: 15)
            if mornings != nil {
                Toggle("Set a different wake time", isOn: $customWake)
            }
            if customWake || mornings == nil {
                DatePicker("Wake time", selection: Binding(get: { clock(wake) }, set: {
                    wake = SleepTiming.minute($0)
                    customWake = true
                }), displayedComponents: .hourAndMinute)
            }
            Text("Bedtime \(clock(bedtime), style: .time) · Wake \(clock(target), style: .time)")
                .font(.subheadline.bold()).foregroundStyle(Theme.emerald)
            Text(latency.map { "Includes your usual \($0) minutes to fall asleep." } ??
                 "Uses your sleep goal alone until five nights have sleep latency estimates.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding().background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private func routine(_ title: String, _ timing: (minute: Int, spread: Int)) -> some View {
        LabeledContent(title) {
            Text("\(clock(timing.minute), style: .time) · ±\(timing.spread) min")
        }.font(.subheadline)
    }

    private func comparison(_ title: String, _ unit: String, _ path: KeyPath<TrendDay, Int?>) -> some View {
        let readings = prior.compactMap { $0[keyPath: path] }.filter { $0 > 0 }
        return LabeledContent(title) {
            if let baseline = SleepTiming.median(readings) {
                if let current = today?[keyPath: path], current > 0 {
                    let delta = current - baseline
                    Text("\(current) vs \(baseline) \(unit) (\(delta > 0 ? "+" : "")\(delta))")
                } else {
                    Text("Usual \(baseline) \(unit) · today pending")
                }
            } else {
                Text("\(readings.count) of 5 nights")
            }
        }.font(.subheadline).monospacedDigit()
    }
}
