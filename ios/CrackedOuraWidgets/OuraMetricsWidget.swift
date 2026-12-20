import SwiftUI
import UIKit
import WidgetKit

struct OuraMetricsEntry: TimelineEntry {
    let date: Date
    let metrics: WidgetMetricsSnapshot
}

struct OuraMetricsProvider: TimelineProvider {
    func placeholder(in context: Context) -> OuraMetricsEntry {
        OuraMetricsEntry(date: Date(), metrics: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (OuraMetricsEntry) -> Void) {
        if context.isPreview {
            completion(OuraMetricsEntry(date: Date(), metrics: SharedMetricsStore.load()))
            return
        }
        Task {
            let live = await fetchLiveMetrics() ?? SharedMetricsStore.load()
            completion(OuraMetricsEntry(date: Date(), metrics: live))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OuraMetricsEntry>) -> Void) {
        Task {
            let metrics = await fetchLiveMetrics() ?? SharedMetricsStore.load()
            SharedMetricsStore.save(metrics)
            let now = Date()
            let entry = OuraMetricsEntry(date: now, metrics: metrics)
            let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
            completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
        }
    }

    private func fetchLiveMetrics() async -> WidgetMetricsSnapshot? {
        let baseURL = DeviceSettings.workerURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !baseURL.isEmpty else { return nil }
        let tzMinutes = -TimeZone.current.secondsFromGMT() / 60
        guard let url = URL(string: "\(baseURL)/api/state?tz=\(tzMinutes)") else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("CrackedOura-Widget/1.0", forHTTPHeaderField: "User-Agent")
        if !DeviceSettings.syncToken.isEmpty {
            req.setValue("Bearer \(DeviceSettings.syncToken)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(OuraStateResponse.self, from: data)
            let s = decoded.summary
            return WidgetMetricsSnapshot(
                restingHeartRate: s.heartRate?.resting ?? s.heartRate?.min,
                latestHeartRate: s.heartRate?.latest,
                activeCalories: s.activeKcal,
                totalCalories: s.totalKcal,
                steps: s.totalSteps,
                distanceMiles: s.estDistanceMiles,
                batteryLevel: decoded.ring.battery?.level,
                hrvRmssd: s.hrvRmssd,
                skinTempF: s.latestTemp?.maxF,
                updatedAt: Date()
            )
        } catch {
            return nil
        }
    }
}

struct OuraMetricsWidget: Widget {
    let kind: String = "OuraMetricsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OuraMetricsProvider()) { entry in
            OuraMetricsWidgetView(entry: entry)
        }
        .configurationDisplayName("Oura Daily Vitals")
        .description("Resting heart rate, active calories burned, and daily steps from your Oura Ring.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline
        ])
    }
}

struct OuraMetricsWidgetView: View {
    @Environment(\.widgetFamily) var family
    @Environment(\.colorScheme) var colorScheme
    let entry: OuraMetricsEntry

    private var widgetBg: Color {
        colorScheme == .dark
            ? Color(red: 0.075, green: 0.098, blue: 0.145)
            : Color.white
    }

    private var tileBg: Color {
        colorScheme == .dark
            ? Color(red: 0.118, green: 0.149, blue: 0.212)
            : Color(red: 0.965, green: 0.969, blue: 0.976)
    }

    private var rose: Color {
        colorScheme == .dark
            ? Color(red: 0.984, green: 0.443, blue: 0.522)
            : Color(red: 0.882, green: 0.114, blue: 0.282)
    }

    private var amber: Color {
        colorScheme == .dark
            ? Color(red: 0.984, green: 0.749, blue: 0.141)
            : Color(red: 0.851, green: 0.467, blue: 0.024)
    }

    private var emerald: Color {
        colorScheme == .dark
            ? Color(red: 0.204, green: 0.827, blue: 0.600)
            : Color(red: 0.020, green: 0.588, blue: 0.412)
    }

    private var blue: Color {
        colorScheme == .dark
            ? Color(red: 0.220, green: 0.741, blue: 0.973)
            : Color(red: 0.008, green: 0.518, blue: 0.780)
    }

    private var textPrimary: Color {
        colorScheme == .dark
            ? Color(red: 0.945, green: 0.961, blue: 0.976)
            : Color(red: 0.059, green: 0.090, blue: 0.165)
    }

    private var textMuted: Color {
        colorScheme == .dark
            ? Color(red: 0.580, green: 0.639, blue: 0.722)
            : Color(red: 0.392, green: 0.455, blue: 0.545)
    }

    var body: some View {
        switch family {
        case .systemSmall:
            smallView
                .containerBackground(for: .widget) { widgetBg }
        case .systemMedium:
            mediumView
                .containerBackground(for: .widget) { widgetBg }
        case .systemLarge:
            largeView
                .containerBackground(for: .widget) { widgetBg }
        case .accessoryCircular:
            circularLockView
                .containerBackground(for: .widget) { Color.clear }
        case .accessoryRectangular:
            rectangularLockView
                .containerBackground(for: .widget) { Color.clear }
        case .accessoryInline:
            inlineLockView
                .containerBackground(for: .widget) { Color.clear }
        default:
            smallView
                .containerBackground(for: .widget) { widgetBg }
        }
    }

    // MARK: - Home Screen Small (Square · Minimal Emoji Layout)

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            emojiMetricTile(
                emoji: "❤️",
                value: entry.metrics.restingHeartRate.map { "\($0)" } ?? "—",
                unit: "bpm"
            )
            emojiMetricTile(
                emoji: "🔥",
                value: "\(entry.metrics.activeCalories)",
                unit: "kcal"
            )
            emojiMetricTile(
                emoji: "👟",
                value: entry.metrics.steps.formatted(),
                unit: nil
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emojiMetricTile(emoji: String, value: String, unit: String?) -> some View {
        HStack(spacing: 10) {
            Text(emoji)
                .font(.system(size: 18))
                .frame(width: 24, alignment: .center)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 21, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                if let unit, value != "—" {
                    Text(unit)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textMuted)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tileBg)
        )
    }

    // MARK: - Home Screen Medium

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("OURA RING 4")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(textMuted)
                Spacer()
                if let bat = entry.metrics.batteryLevel {
                    Label("\(bat)%", systemImage: "battery.100")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(emerald)
                }
            }

            HStack(spacing: 12) {
                mediumColumn(
                    icon: "heart.fill",
                    color: rose,
                    title: "Resting HR",
                    value: entry.metrics.restingHeartRate.map { "\($0)" } ?? "—",
                    unit: "bpm"
                )
                Divider()
                mediumColumn(
                    icon: "flame.fill",
                    color: amber,
                    title: "Calories",
                    value: "\(entry.metrics.activeCalories)",
                    unit: "kcal"
                )
                Divider()
                mediumColumn(
                    icon: "figure.walk",
                    color: emerald,
                    title: "Steps",
                    value: entry.metrics.steps.formatted(),
                    unit: String(format: "%.2f mi", entry.metrics.distanceMiles)
                )
            }
        }
        .padding(2)
    }

    // MARK: - Home Screen Large

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Oura Ring")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(textPrimary)
                    Text("Updated \(entry.metrics.updatedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(textMuted)
                }
                Spacer()
                if let bat = entry.metrics.batteryLevel {
                    Text("\(bat)%")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(emerald)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(emerald.opacity(0.15)))
                }
            }

            Divider()

            HStack(spacing: 12) {
                largeTile(icon: "heart.fill", color: rose, title: "RESTING HR", value: entry.metrics.restingHeartRate.map { "\($0)" } ?? "—", unit: "bpm")
                largeTile(icon: "flame.fill", color: amber, title: "ACTIVE BURN", value: "\(entry.metrics.activeCalories)", unit: "kcal")
            }

            HStack(spacing: 12) {
                largeTile(icon: "figure.walk", color: emerald, title: "STEPS", value: entry.metrics.steps.formatted(), unit: String(format: "%.2f mi", entry.metrics.distanceMiles))
                largeTile(icon: "waveform.path.ecg", color: blue, title: "HRV", value: entry.metrics.hrvRmssd.map { "\($0)" } ?? "—", unit: "ms")
            }

            Spacer(minLength: 0)

            HStack {
                Text("Total Burn: \(entry.metrics.totalCalories) kcal")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(textMuted)
                Spacer()
                if let t = entry.metrics.skinTempF {
                    Text(String(format: "Skin %.1f°F", t))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(textMuted)
                }
            }
        }
        .padding(4)
    }

    // MARK: - Lock Screen Widgets (Native Vibrancy-Safe Contrast)

    private var circularLockView: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 10))
                    .widgetAccentable()
                Text(entry.metrics.restingHeartRate.map { "\($0)" } ?? "—")
                    .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                Text("RHR")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var rectangularLockView: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: "heart.fill").font(.system(size: 10)).widgetAccentable()
                Text("RHR \(entry.metrics.restingHeartRate.map { "\($0) bpm" } ?? "—")")
                    .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            HStack(spacing: 5) {
                Image(systemName: "flame.fill").font(.system(size: 10)).widgetAccentable()
                Text("\(entry.metrics.activeCalories) active kcal")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            HStack(spacing: 5) {
                Image(systemName: "figure.walk").font(.system(size: 10)).widgetAccentable()
                Text("\(entry.metrics.steps.formatted()) steps")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var inlineLockView: some View {
        let rhr = entry.metrics.restingHeartRate.map { "\($0)" } ?? "—"
        return Text("♥ \(rhr) · \(entry.metrics.activeCalories) kcal · \(entry.metrics.steps.formatted())")
    }

    // MARK: - Subcomponents

    private func metricRow(icon: String, color: Color, value: String, label: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 14)
            Text(value)
                .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(textPrimary)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(textMuted)
        }
    }

    private func mediumColumn(icon: String, color: Color, title: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(textPrimary)
                .minimumScaleFactor(0.75)
                .lineLimit(1)
            Text(unit)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(textMuted)
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func largeTile(icon: String, color: Color, title: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11)).foregroundStyle(color)
                Text(title).font(.system(size: 10, weight: .bold)).tracking(0.5).foregroundStyle(textMuted)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(textPrimary)
                    .minimumScaleFactor(0.75)
                    .lineLimit(1)
                Text(unit)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(textMuted)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(tileBg)
        )
    }
}
