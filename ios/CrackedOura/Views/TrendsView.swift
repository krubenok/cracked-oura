import Charts
import SwiftUI

struct TrendsView: View {
    let base, token, ring: String
    let available: [String]
    @State private var period = 7
    @State private var history: [String: TrendDay] = [:]
    @State private var loading = false
    @State private var failure: String?
    @State private var request = 0
    @State private var progress = 0
    @State private var total = 0

    private let metrics: [(String, String, KeyPath<TrendDay, Int?>, Color)] = [
        ("Readiness", "/ 100", \.readiness, .teal),
        ("Sleep score", "/ 100", \.sleep, .indigo),
        ("Time asleep", "min", \.minutes, .indigo),
        ("Resting heart rate", "bpm", \.resting, .pink),
        ("Heart rate variability", "ms", \.hrv, .purple),
        ("Steps", "steps", \.steps, .orange),
        ("Active energy", "kcal", \.calories, .orange)
    ]

    private var keys: [String] { TrendDay.window(ending: Date(), days: period) }

    private var missing: [String] {
        let days = keys
        let known = Set(available)
        return days.reversed().filter { key in
            known.contains(key) && (history[key]?.timingVersion != 3 || (key != days.last && history[key]?.inProgress == true))
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Picker("Period", selection: $period) {
                    Text("7 days").tag(7)
                    Text("28 days").tag(28)
                    Text("30 days").tag(30)
                }.pickerStyle(.segmented).disabled(loading)
                Text("Daily averages through today, including partial days. Blank days are excluded. Scores are local estimates.")
                    .font(.footnote).foregroundStyle(.secondary)
                if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
                if loading {
                    if total > 0 {
                        ProgressView("Loading history · \(progress) of \(total)", value: Double(progress), total: Double(total))
                    } else {
                        ProgressView("Loading history…")
                    }
                } else if !missing.isEmpty {
                    Button("Load missing or unfinished days (\(missing.count))") { request += 1 }
                        .buttonStyle(.bordered)
                }
                if !history.isEmpty {
                    ShareLink(item: PersonalInsights.report(keys: keys, history: history)) {
                        Label("Share summary", systemImage: "square.and.arrow.up")
                    }
                    .font(.subheadline).disabled(loading)
                }
                Insights(keys: keys, history: history)
                HabitReport(keys: keys, history: history, scope: ExportScope(base, token, ring).key)
                RecoveryView(today: keys.last.flatMap { history[$0] },
                             prior: keys.dropLast().compactMap { history[$0] })
                ForEach(metrics.indices, id: \.self) { index in
                    let metric = metrics[index]
                    plot(metric.0, metric.1, metric.2, metric.3)
                }
            }.padding()
        }
        .background(Theme.canvas)
        .navigationTitle("Trends & reports")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            if let cached = try? await SyncOutbox.shared.trends(base, token, ring) { history = cached }
        }
        .task(id: request) {
            loading = true
            failure = nil
            defer { loading = false }
            do {
                history = try await SyncOutbox.shared.trends(base, token, ring)
                guard request > 0 else { return }
                let days = missing
                total = days.count
                progress = 0
                var updated = history
                defer { if !Task.isCancelled { history = updated } }
                // Keep cold historical reads sequential on the Worker. Render
                // the charts once after the batch, with progress between days.
                for key in days {
                    try Task.checkCancellation()
                    updated[key] = try await CloudflareAPIClient.trendDay(base, token, ring, date: key)
                    progress += 1
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func plot(_ name: String, _ unit: String, _ path: KeyPath<TrendDay, Int?>, _ color: Color) -> some View {
        let days = keys
        let values = days.compactMap { history[$0]?[keyPath: path] }
        return VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.headline)
            if values.isEmpty {
                Text("No readings").foregroundStyle(.secondary)
            } else {
                let average = Double(values.reduce(0, +)) / Double(values.count)
                HStack {
                    Text("\(average, format: .number.precision(.fractionLength(1))) \(unit)").font(.title3.bold())
                    Spacer()
                    Text("\(values.count) of \(period) days").font(.caption).foregroundStyle(.secondary)
                }
                Chart(days, id: \.self) { day in
                    if let value = history[day]?[keyPath: path] {
                        BarMark(x: .value("Day", day), y: .value(name, value))
                            .foregroundStyle(color).cornerRadius(3)
                    }
                }
                .chartXScale(domain: days)
                .chartXAxis {
                    AxisMarks(values: [days[0], days[days.count / 2], days[days.count - 1]]) { tick in
                        AxisValueLabel { Text(String((tick.as(String.self) ?? "").suffix(5))) }
                    }
                }
                .frame(height: 105)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding().background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}
