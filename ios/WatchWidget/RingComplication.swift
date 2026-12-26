import WidgetKit
import SwiftUI

struct RingEntry: TimelineEntry {
    let date = Date()
    let day: WristSummary?
}
struct RingProvider: TimelineProvider {
    func placeholder(in context: Context) -> RingEntry { RingEntry(day: nil) }
    func getSnapshot(in context: Context, completion: @escaping (RingEntry) -> Void) {
        completion(RingEntry(day: WristSummary.load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<RingEntry>) -> Void) {
        completion(Timeline(entries: [RingEntry(day: WristSummary.load())], policy: .after(Date().addingTimeInterval(1800))))
    }
}
struct RingFace: View {
    @Environment(\.widgetFamily) var family
    let entry: RingEntry
    var body: some View {
        let fresh = entry.day?.synced.map { entry.date.timeIntervalSince($0) < 21600 && Calendar.current.isDate($0, inSameDayAs: entry.date) } ?? false
        VStack(alignment: .leading) {
            if family == .accessoryCircular {
                Gauge(value: Double(entry.day?.battery ?? 0), in: 0...100) {
                    Image(systemName: "battery.75percent")
                } currentValueLabel: { Text(entry.day?.battery.map(String.init) ?? "—") }
                .gaugeStyle(.accessoryCircular)
            } else if fresh, let day = entry.day {
                Text("Readiness \(day.readiness.map(String.init) ?? "—")").font(.headline)
                Text("Sleep \(day.sleep.map(String.init) ?? "—") · \(day.steps) steps").font(.caption)
            } else { Text("Sync Oura Local") }
        }.privacySensitive().containerBackground(.clear, for: .widget)
    }
}
@main
struct RingComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RingDay", provider: RingProvider()) { RingFace(entry: $0) }
            .configurationDisplayName("Oura Local")
            .description("Ring charge or daily estimates.")
            .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}
