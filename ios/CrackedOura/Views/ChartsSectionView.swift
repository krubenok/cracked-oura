import Charts
import SwiftUI

struct ChartsSectionView: View {
    let summary: DaySummary
    let onScrubTick: () -> Void

    @State private var selectedHrPoint: HeartRatePoint?
    @State private var selectedMotionPoint: MotionPoint?

    var body: some View {
        VStack(spacing: 16) {
            heartRateCard
            effortCard
            temperatureCard
            overnightCard
        }
    }

    // MARK: - 1. Heart Rate Timeline

    private var heartRateCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Heart Rate")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let pt = selectedHrPoint {
                    Text("\(pt.bpm) bpm · \(pt.date.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.rose)
                } else if let hr = summary.heartRate {
                    Text("Avg \(hr.avg) · Peak \(hr.max) bpm")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
            }

            if let hr = summary.heartRate, !hr.series.isEmpty {
                Chart(hr.series) { point in
                    AreaMark(
                        x: .value("Time", point.date),
                        y: .value("BPM", point.bpm)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Theme.rose.opacity(0.18), Theme.rose.opacity(0.0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("Time", point.date),
                        y: .value("BPM", point.bpm)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .foregroundStyle(Theme.rose)

                    if let sel = selectedHrPoint, sel.id == point.id {
                        PointMark(x: .value("Time", point.date), y: .value("BPM", point.bpm))
                            .symbolSize(64)
                            .foregroundStyle(Theme.rose)
                    }
                }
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
                                        let xPos = value.location.x - geo[proxy.plotFrame!].origin.x
                                        if let date: Date = proxy.value(atX: xPos),
                                           let nearest = hr.series.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }) {
                                            if selectedHrPoint?.id != nearest.id {
                                                selectedHrPoint = nearest
                                                onScrubTick()
                                            }
                                        }
                                    }
                                    .onEnded { _ in selectedHrPoint = nil }
                            )
                    }
                }
                .frame(height: 185)
            } else {
                emptyChartPlaceholder("Heart rate readings appear automatically as your ring samples optical PPG.")
            }
        }
        .editorialCard()
    }

    // MARK: - 2. Movement & Effort Intensity (METs)

    private var effortCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Movement & Effort")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let pt = selectedMotionPoint {
                    Text("\(pt.intensityZone) · \(String(format: "%.1f", pt.estMet)) MET · ~\(pt.estSteps) steps")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.amber)
                } else {
                    Text("Peak \(String(format: "%.1f", summary.peakMet)) MET")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
            }

            if !summary.motionEvents.isEmpty {
                Chart(summary.motionEvents) { m in
                    BarMark(
                        x: .value("Time", m.date),
                        y: .value("METs", m.estMet),
                        width: .automatic
                    )
                    .cornerRadius(4)
                    .foregroundStyle(barColor(for: m))
                }
                .chartYAxisLabel("METs", position: .leading)
                .chartYScale(domain: 0...max(8.0, ceil(summary.peakMet / 2.0) * 2.0))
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
                .frame(height: 185)

                HStack(spacing: 14) {
                    legendDot(color: Theme.amber, title: "Vigorous")
                    legendDot(color: Theme.emerald, title: "Walking")
                    legendDot(color: Color(red: 0.80, green: 0.84, blue: 0.88), title: "Resting")
                }
                .padding(.top, 2)
            } else {
                emptyChartPlaceholder("30-second effort intervals will populate as you move.")
            }
        }
        .editorialCard()
    }

    // MARK: - 3. Skin Temperature

    private var temperatureCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Skin Temperature")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let latest = summary.latestTemp {
                    Text(String(format: "%.1f°F · %.1f°C", latest.maxF, latest.maxC))
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
            }

            if !summary.tempSeries.isEmpty {
                let minF = (summary.tempSeries.map(\.maxF).min() ?? 86) - 1.5
                let maxF = (summary.tempSeries.map(\.maxF).max() ?? 95) + 1.5

                Chart(summary.tempSeries) { pt in
                    AreaMark(
                        x: .value("Time", pt.date),
                        yStart: .value("Min", minF),
                        yEnd: .value("Temp", pt.maxF)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Theme.blue.opacity(0.16), Theme.blue.opacity(0.0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("Time", pt.date),
                        y: .value("Temp", pt.maxF)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .foregroundStyle(Theme.blue)
                }
                .chartYScale(domain: minF...maxF)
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

    private func barColor(for m: MotionPoint) -> Color {
        if m.highIntensity >= 15 { return Theme.amber }
        if m.rhythmicGait { return Theme.emerald }
        return Color(red: 0.80, green: 0.84, blue: 0.88)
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
