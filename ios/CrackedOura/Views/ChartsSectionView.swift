import Charts
import SwiftUI

// MARK: - Bucketed Chart Models

private struct HeartRateBucket: Identifiable, Equatable {
    let id: TimeInterval
    let startDate: Date
    let endDate: Date
    let avgBpm: Int
    let minBpm: Int
    let maxBpm: Int
    let beats: Int

    var midDate: Date { startDate.addingTimeInterval(endDate.timeIntervalSince(startDate) / 2) }
}

private struct MotionBucket: Identifiable, Equatable {
    let id: TimeInterval
    let startDate: Date
    let endDate: Date
    let insetStart: Date
    let insetEnd: Date
    let avgMet: Double
    let peakMet: Double
    let estSteps: Int
    let highIntensitySec: Int
    let hasGait: Bool

    var midDate: Date { startDate.addingTimeInterval(endDate.timeIntervalSince(startDate) / 2) }

    var isVigorous: Bool { highIntensitySec >= 20 || peakMet >= 5.0 }
    var isWalking: Bool { !isVigorous && (hasGait || avgMet >= 2.2) }

    var tierLabel: String {
        if isVigorous { return "Vigorous" }
        if isWalking { return "Walking" }
        return "Resting"
    }
}

private struct TempBucket: Identifiable, Equatable {
    let id: TimeInterval
    let startDate: Date
    let endDate: Date
    let avgF: Double
    let minF: Double
    let maxF: Double
    let count: Int

    var midDate: Date { startDate.addingTimeInterval(endDate.timeIntervalSince(startDate) / 2) }
}

// MARK: - Charts Section

struct ChartsSectionView: View {
    let summary: DaySummary
    let onScrubTick: () -> Void

    @State private var bucketMinutes: Int = 10
    @State private var selectedHrBucket: HeartRateBucket?
    @State private var selectedMotionBucket: MotionBucket?
    @State private var selectedTempBucket: TempBucket?

    private var bucketSec: TimeInterval { TimeInterval(bucketMinutes * 60) }

    private var hrBuckets: [HeartRateBucket] {
        guard let series = summary.heartRate?.series, !series.isEmpty else { return [] }
        let grouped = Dictionary(grouping: series) { pt -> TimeInterval in
            floor(pt.date.timeIntervalSince1970 / bucketSec) * bucketSec
        }
        return grouped.keys.sorted().compactMap { startTs in
            guard let items = grouped[startTs], !items.isEmpty else { return nil }
            let totalBeats = items.reduce(0) { $0 + max(1, $1.beats) }
            let weighted = items.reduce(0) { $0 + $1.bpm * max(1, $1.beats) }
            let avg = Int((Double(weighted) / Double(max(1, totalBeats))).rounded())
            let minV = items.map(\.min).min() ?? avg
            let maxV = items.map(\.max).max() ?? avg
            return HeartRateBucket(
                id: startTs,
                startDate: Date(timeIntervalSince1970: startTs),
                endDate: Date(timeIntervalSince1970: startTs + bucketSec),
                avgBpm: avg,
                minBpm: minV,
                maxBpm: maxV,
                beats: totalBeats
            )
        }
    }

    private var motionBuckets: [MotionBucket] {
        guard !summary.motionEvents.isEmpty else { return [] }
        let grouped = Dictionary(grouping: summary.motionEvents) { m -> TimeInterval in
            floor(m.date.timeIntervalSince1970 / bucketSec) * bucketSec
        }
        let inset = bucketSec * 0.12
        return grouped.keys.sorted().compactMap { startTs in
            guard let items = grouped[startTs], !items.isEmpty else { return nil }
            let avgMet = items.reduce(0.0) { $0 + $1.estMet } / Double(items.count)
            let peakMet = items.map(\.estMet).max() ?? avgMet
            let steps = items.reduce(0) { $0 + $1.estSteps }
            let highSec = items.reduce(0) { $0 + $1.highIntensity }
            let hasGait = items.contains(where: \.rhythmicGait)
            return MotionBucket(
                id: startTs,
                startDate: Date(timeIntervalSince1970: startTs),
                endDate: Date(timeIntervalSince1970: startTs + bucketSec),
                insetStart: Date(timeIntervalSince1970: startTs + inset),
                insetEnd: Date(timeIntervalSince1970: startTs + bucketSec - inset),
                avgMet: avgMet,
                peakMet: peakMet,
                estSteps: steps,
                highIntensitySec: highSec,
                hasGait: hasGait
            )
        }
    }

    private var tempBuckets: [TempBucket] {
        guard !summary.tempSeries.isEmpty else { return [] }
        let grouped = Dictionary(grouping: summary.tempSeries) { pt -> TimeInterval in
            floor(pt.date.timeIntervalSince1970 / bucketSec) * bucketSec
        }
        return grouped.keys.sorted().compactMap { startTs in
            guard let items = grouped[startTs], !items.isEmpty else { return nil }
            let avgF = items.reduce(0.0) { $0 + $1.maxF } / Double(items.count)
            let minF = items.map(\.maxF).min() ?? avgF
            let maxF = items.map(\.maxF).max() ?? avgF
            return TempBucket(
                id: startTs,
                startDate: Date(timeIntervalSince1970: startTs),
                endDate: Date(timeIntervalSince1970: startTs + bucketSec),
                avgF: avgF,
                minF: minF,
                maxF: maxF,
                count: items.count
            )
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            resolutionHeader
            heartRateCard
            effortCard
            temperatureCard
            overnightCard
        }
    }

    // MARK: - Resolution Picker (5m / 10m / 15m)

    private var resolutionHeader: some View {
        HStack {
            Text("Timeline Resolution")
                .font(.system(size: 12, weight: .semibold))
                .textCase(.uppercase)
                .tracking(0.5)
                .foregroundStyle(Theme.textMuted)
            Spacer()
            HStack(spacing: 2) {
                ForEach([5, 10, 15], id: \.self) { mins in
                    Button {
                        guard bucketMinutes != mins else { return }
                        withAnimation(.snappy(duration: 0.25)) {
                            bucketMinutes = mins
                            selectedHrBucket = nil
                            selectedMotionBucket = nil
                            selectedTempBucket = nil
                        }
                        onScrubTick()
                    } label: {
                        Text("\(mins)m")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(bucketMinutes == mins ? Theme.surface : Theme.textMuted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(bucketMinutes == mins ? Theme.textPrimary : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(
                Capsule()
                    .fill(Theme.surface)
                    .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
            )
        }
        .padding(.horizontal, 2)
    }

    // MARK: - 1. Heart Rate Timeline (Min-Max Envelope + Smooth Avg)

    private var heartRateCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Heart Rate")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let b = selectedHrBucket {
                    Text("\(b.avgBpm) bpm (\(b.minBpm)–\(b.maxBpm)) · \(b.startDate.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.rose)
                        .lineLimit(1)
                } else if let hr = summary.heartRate {
                    Text("Avg \(hr.avg) · Peak \(hr.max) bpm")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
            }

            let buckets = hrBuckets
            if !buckets.isEmpty {
                let minVal = max(35, ((buckets.map(\.minBpm).min() ?? 50) - 8) / 10 * 10)
                let maxVal = min(210, ((buckets.map(\.maxBpm).max() ?? 120) + 12) / 10 * 10)

                Chart(buckets) { b in
                    AreaMark(
                        x: .value("Time", b.midDate),
                        yStart: .value("Min", b.minBpm),
                        yEnd: .value("Max", b.maxBpm)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(Theme.rose.opacity(0.14))

                    LineMark(
                        x: .value("Time", b.midDate),
                        y: .value("Avg", b.avgBpm)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .foregroundStyle(Theme.rose)

                    if let sel = selectedHrBucket, sel.id == b.id {
                        RuleMark(x: .value("Time", b.midDate))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .foregroundStyle(Theme.rose.opacity(0.5))
                        PointMark(x: .value("Time", b.midDate), y: .value("Avg", b.avgBpm))
                            .symbolSize(64)
                            .foregroundStyle(Theme.rose)
                    }
                }
                .chartYScale(domain: minVal...max(minVal + 20, maxVal))
                .chartYAxisLabel("BPM", position: .leading)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                            .foregroundStyle(Theme.border)
                        AxisValueLabel()
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisValueLabel(format: .dateTime.hour().minute())
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        guard let plotFrame = proxy.plotFrame else { return }
                                        let xPos = value.location.x - geo[plotFrame].origin.x
                                        if let date: Date = proxy.value(atX: xPos),
                                           let nearest = buckets.min(by: { abs($0.midDate.timeIntervalSince(date)) < abs($1.midDate.timeIntervalSince(date)) }) {
                                            if selectedHrBucket?.id != nearest.id {
                                                selectedHrBucket = nearest
                                                onScrubTick()
                                            }
                                        }
                                    }
                                    .onEnded { _ in selectedHrBucket = nil }
                            )
                    }
                }
                .frame(height: 185)

                Text("\(bucketMinutes)-min blocks · shaded min–max range")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            } else {
                emptyChartPlaceholder("Heart rate readings appear automatically as your ring samples optical PPG.")
            }
        }
        .editorialCard()
    }

    // MARK: - 2. Movement & Effort Intensity (Bucketed Peak + Avg METs)

    private var effortCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Movement & Effort")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let b = selectedMotionBucket {
                    Text("\(b.tierLabel) · \(String(format: "%.1f", b.peakMet)) peak · ~\(b.estSteps) steps")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(effortAvgColor(for: b))
                        .lineLimit(1)
                } else {
                    Text("Peak \(String(format: "%.1f", summary.peakMet)) MET")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
            }

            let buckets = motionBuckets
            if !buckets.isEmpty {
                let peak = buckets.map(\.peakMet).max() ?? 1.0
                let yMax = max(8.0, ceil(peak / 2.0) * 2.0)

                Chart(buckets) { b in
                    // Tinted Peak MET bar
                    RectangleMark(
                        xStart: .value("Start", b.insetStart),
                        xEnd: .value("End", b.insetEnd),
                        yStart: .value("Base", 0.0),
                        yEnd: .value("Peak MET", b.peakMet)
                    )
                    .cornerRadius(4)
                    .foregroundStyle(effortPeakColor(for: b).opacity(0.35))

                    // Solid Average MET bar
                    RectangleMark(
                        xStart: .value("Start", b.insetStart),
                        xEnd: .value("End", b.insetEnd),
                        yStart: .value("Base", 0.0),
                        yEnd: .value("Avg MET", b.avgMet)
                    )
                    .cornerRadius(4)
                    .foregroundStyle(effortAvgColor(for: b))

                    if let sel = selectedMotionBucket, sel.id == b.id {
                        RuleMark(x: .value("Time", b.midDate))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .foregroundStyle(Theme.textMuted.opacity(0.5))
                    }
                }
                .chartYAxisLabel("METs", position: .leading)
                .chartYScale(domain: 0...yMax)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                            .foregroundStyle(Theme.border)
                        AxisValueLabel()
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisValueLabel(format: .dateTime.hour().minute())
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        guard let plotFrame = proxy.plotFrame else { return }
                                        let xPos = value.location.x - geo[plotFrame].origin.x
                                        if let date: Date = proxy.value(atX: xPos),
                                           let nearest = buckets.min(by: { abs($0.midDate.timeIntervalSince(date)) < abs($1.midDate.timeIntervalSince(date)) }) {
                                            if selectedMotionBucket?.id != nearest.id {
                                                selectedMotionBucket = nearest
                                                onScrubTick()
                                            }
                                        }
                                    }
                                    .onEnded { _ in selectedMotionBucket = nil }
                            )
                    }
                }
                .frame(height: 185)

                HStack(spacing: 14) {
                    legendDot(color: Theme.amber, title: "Vigorous")
                    legendDot(color: Theme.emerald, title: "Walking")
                    legendDot(color: Theme.textFaint, title: "Resting")
                    Spacer()
                    Text("Solid avg · tinted peak")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textFaint)
                }
                .padding(.top, 2)
            } else {
                emptyChartPlaceholder("Effort blocks will populate as you move.")
            }
        }
        .editorialCard()
    }

    // MARK: - 3. Skin Temperature (Min-Max Envelope + Smooth Avg)

    private var temperatureCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Skin Temperature")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let b = selectedTempBucket {
                    Text(String(format: "%.1f°F · %@", b.avgF, b.startDate.formatted(date: .omitted, time: .shortened)))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.blue)
                } else if let latest = summary.latestTemp {
                    Text(String(format: "%.1f°F · %.1f°C", latest.maxF, latest.maxC))
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
            }

            let buckets = tempBuckets
            if !buckets.isEmpty {
                let minF = floor((buckets.map(\.minF).min() ?? 86) - 1.5)
                let maxF = ceil((buckets.map(\.maxF).max() ?? 95) + 1.5)

                Chart(buckets) { b in
                    AreaMark(
                        x: .value("Time", b.midDate),
                        yStart: .value("Min", b.minF),
                        yEnd: .value("Max", b.maxF)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(Theme.blue.opacity(0.14))

                    LineMark(
                        x: .value("Time", b.midDate),
                        y: .value("Temp", b.avgF)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .foregroundStyle(Theme.blue)

                    if let sel = selectedTempBucket, sel.id == b.id {
                        RuleMark(x: .value("Time", b.midDate))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .foregroundStyle(Theme.blue.opacity(0.5))
                        PointMark(x: .value("Time", b.midDate), y: .value("Temp", b.avgF))
                            .symbolSize(64)
                            .foregroundStyle(Theme.blue)
                    }
                }
                .chartYScale(domain: minF...max(minF + 2, maxF))
                .chartYAxisLabel("°F", position: .leading)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                            .foregroundStyle(Theme.border)
                        AxisValueLabel()
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisValueLabel(format: .dateTime.hour().minute())
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        guard let plotFrame = proxy.plotFrame else { return }
                                        let xPos = value.location.x - geo[plotFrame].origin.x
                                        if let date: Date = proxy.value(atX: xPos),
                                           let nearest = buckets.min(by: { abs($0.midDate.timeIntervalSince(date)) < abs($1.midDate.timeIntervalSince(date)) }) {
                                            if selectedTempBucket?.id != nearest.id {
                                                selectedTempBucket = nearest
                                                onScrubTick()
                                            }
                                        }
                                    }
                                    .onEnded { _ in selectedTempBucket = nil }
                            )
                    }
                }
                .frame(height: 165)
            } else {
                emptyChartPlaceholder("Temperature readings are logged every minute while worn.")
            }
        }
        .editorialCard()
    }

    // MARK: - 4. Overnight & Recovery (Sleep, SpO2, Respiratory Rate)

    private var overnightCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Sleep & Overnight Biometrics")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(summary.sleep != nil ? "Captured" : "Overnight")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(summary.sleep != nil ? Theme.emerald : Theme.textMuted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(summary.sleep != nil ? Theme.emeraldSoft : Theme.surfaceSubtle))
            }

            if let sleep = summary.sleep {
                let total = max(1, Double(sleep.totalEpochs))
                GeometryReader { geo in
                    HStack(spacing: 1) {
                        Rectangle().fill(Color(red: 0.11, green: 0.31, blue: 0.85))
                            .frame(width: geo.size.width * Double(sleep.phases.deep) / total)
                        Rectangle().fill(Theme.blue)
                            .frame(width: geo.size.width * Double(sleep.phases.rem) / total)
                        Rectangle().fill(Color(red: 0.58, green: 0.77, blue: 0.99))
                            .frame(width: geo.size.width * Double(sleep.phases.light) / total)
                        Rectangle().fill(Color(red: 0.89, green: 0.91, blue: 0.94))
                            .frame(width: geo.size.width * Double(sleep.phases.awake) / total)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)
            } else {
                Text("Wear your ring overnight to automatically capture Sleep Stages, Blood Oxygen (SpO2), and Respiratory Rate.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textMuted)
            }

            Divider().overlay(Theme.border)

            HStack {
                overnightMetric("Blood Oxygen", value: summary.spo2Avg.map { String(format: "%.1f%%", $0) } ?? "—")
                Spacer()
                overnightMetric("Respiratory", value: summary.breathAvg.map { String(format: "%.1f/m", $0) } ?? "—")
                Spacer()
                overnightMetric("Sleep", value: summary.sleep.map { "\($0.durationMin / 60)h \($0.durationMin % 60)m" } ?? "—")
            }
        }
        .editorialCard()
    }

    private func effortAvgColor(for b: MotionBucket) -> Color {
        if b.isVigorous { return Theme.amber }
        if b.isWalking { return Theme.emerald }
        return Theme.textFaint
    }

    private func effortPeakColor(for b: MotionBucket) -> Color {
        if b.isVigorous { return Theme.amber }
        if b.isWalking { return Theme.emerald }
        return Theme.textMuted
    }

    private func legendDot(color: Color, title: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2.5).fill(color).frame(width: 9, height: 9)
            Text(title).font(.system(size: 11.5)).foregroundStyle(Theme.textMuted)
        }
    }

    private func overnightMetric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(Theme.textMuted)
            Text(value).font(.system(size: 17, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.textPrimary)
        }
    }

    private func emptyChartPlaceholder(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.textFaint)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
    }
}
