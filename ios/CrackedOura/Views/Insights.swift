import SwiftUI

struct Insights: View {
    let keys: [String]
    let history: [String: TrendDay]
    @AppStorage("sleepGoalMinutes") private var goal = 480
    private var days: [TrendDay] { keys.compactMap { history[$0] } }
    private var previous: [TrendDay] { keys.dropLast().compactMap { history[$0] } }
    private var today: TrendDay? { keys.last.flatMap { history[$0] } }

    private func duration(_ minutes: Int) -> String { "\(minutes / 60)h \(minutes % 60)m" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Daily estimates", systemImage: "sun.max").font(.headline)
            if let hrv = today?.hrv, let low = today?.lowPulse, let minutes = today?.minutes,
               let usualHRV = SleepTiming.median(previous.compactMap(\.hrv)),
               let usualLow = SleepTiming.median(previous.compactMap(\.lowPulse)),
               let score = PersonalInsights.readiness(hrv: hrv, usualHRV: usualHRV, low: low,
                                                      usualLow: usualLow, minutes: minutes, goal: goal) {
                LabeledContent("Personal readiness", value: "\(score) / 100").font(.headline).foregroundStyle(Theme.emerald)
                Text("Starts at 80 and adjusts for sleep vs. your goal, HRV and lowest pulse vs. your usual nights. This experimental score is separate from the dashboard estimate.")
                    .font(.caption).foregroundStyle(.secondary)
            } else { Text("Readiness needs today’s sleep and five prior nights with pulse and HRV.").font(.footnote) }
            if let temp = today?.tempTenths, let usual = SleepTiming.median(previous.compactMap(\.tempTenths)) {
                LabeledContent("Night skin temperature", value: String(format: "%+.1f °F vs usual", Double(temp-usual)/10))
            } else { Text("Temperature baseline needs five prior nights and a reading today.").font(.footnote) }
            if let daytime = today?.daytime {
                let baseline = previous.compactMap { SleepTiming.median($0.daytime?.quietPulse ?? []) }
                if let usual = SleepTiming.median(baseline), !daytime.quietPulse.isEmpty {
                    let high = daytime.quietPulse.filter { $0 >= usual + 12 }.count * 5
                    let low = daytime.quietPulse.filter { $0 <= usual }.count * 5
                    LabeledContent("Possible stress", value: duration(high))
                    LabeledContent("Possible recovery", value: duration(low))
                    Text("Of \(duration(daytime.quietPulse.count * 5)) observed at rest, pulse ≥12 bpm above your usual \(usual) counts as elevated. At or below usual counts as recovery. Pulse alone can’t identify mental stress.")
                        .font(.caption).foregroundStyle(.secondary)
                } else { Text("Daytime estimates need quiet readings today and on five earlier days.").font(.footnote) }
                if daytime.naps.isEmpty { Text("No daytime nap detected").font(.footnote).foregroundStyle(.secondary) }
                ForEach(daytime.naps, id: \.start) { nap in
                    let start = Date(timeIntervalSince1970: nap.start / 1000)
                    Label("Possible nap · \(start, style: .time) · \(nap.minutes) min", systemImage: "moon.zzz")
                }
            }
            Divider()
            report
        }.font(.subheadline).padding().frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder private var report: some View {
        let nights = days.compactMap(\.minutes).filter { $0 > 0 }
        let steps = days.compactMap(\.steps)
        let balance = nights.reduce(0,+) - goal * nights.count
        let pairs: [(Int,Int)] = zip(keys,keys.dropFirst()).compactMap { first, second in
            guard let count = history[first]?.steps, let hrv = history[second]?.hrv else { return nil }
            return (count, hrv)
        }
        Label("\(keys.count)-day report", systemImage: "calendar").font(.headline)
        if !nights.isEmpty {
            LabeledContent("Average sleep", value: duration(nights.reduce(0,+) / nights.count))
            LabeledContent("Sleep debt", value: duration(max(0,-balance)))
            LabeledContent("Sleep balance", value: "\(balance < 0 ? "−" : "+")\(duration(abs(balance)))")
            Text("\(nights.count) nights vs. your goal. Extra sleep offsets short nights in this estimate. Missing nights are excluded.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if !steps.isEmpty { LabeledContent("Daily steps", value: (steps.reduce(0,+)/steps.count).formatted()) }
        if let r = PersonalInsights.correlation(pairs) {
            LabeledContent("Steps vs. next night’s HRV", value: String(format: "r = %+.2f", r))
            Text("\(pairs.count) consecutive day pairs. Positive means higher steps tended to precede higher HRV. Small samples can be misleading.")
                .font(.caption).foregroundStyle(.secondary)
        } else { Text("Correlation needs five consecutive-day pairs with varying steps and overnight HRV.").font(.footnote) }
    }
}
