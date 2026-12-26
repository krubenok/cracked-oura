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
    let segment: Int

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
    let segment: Int

    var midDate: Date { startDate.addingTimeInterval(endDate.timeIntervalSince(startDate) / 2) }
}

// MARK: - Charts Section

struct ChartsSectionView: View {
    let section: DashboardSectionID
    let summary: DaySummary
    @Binding var bucketMinutes: Int
    let showResolutionHeader: Bool
    let onScrubTick: () -> Void

    @State private var selectedHrBucket: HeartRateBucket?
    @State private var selectedMotionBucket: MotionBucket?
    @State private var selectedTempBucket: TempBucket?
    @State private var selectedSleepPoint: SleepHypnogramPoint?

    private var bucketSec: TimeInterval { TimeInterval(bucketMinutes * 60) }

    private var hrBuckets: [HeartRateBucket] {
        // The fallback keeps pre-upgrade offline snapshots readable.
        let series = summary.timeline?.pulse ?? (summary.heartRate?.series ?? []).map { p in
            ChartInterval(ts: p.ts, sum: Double(p.bpm * max(1, p.beats)), count: max(1, p.beats),
                          low: Double(p.min), high: Double(p.max))
        }
        var segment = 0
        var last: TimeInterval?
        return ChartInterval.combine(series, minutes: bucketMinutes).map { block in
            let start = block.ts / 1000
            if let last, start - last > bucketSec { segment += 1 }
            last = start
            return HeartRateBucket(id: start, startDate: Date(timeIntervalSince1970: start),
                                   endDate: Date(timeIntervalSince1970: start + bucketSec),
                                   avgBpm: Int((block.sum / Double(block.count)).rounded()),
                                   minBpm: Int(block.low), maxBpm: Int(block.high),
                                   beats: block.count, segment: segment)
        }
    }

    private var motionBuckets: [MotionBucket] {
        let series = summary.timeline?.motion ?? summary.motionEvents.map { p in
            ChartInterval(ts: p.ts, sum: p.estMet, count: 1, low: p.estMet, high: p.estMet,
                          steps: p.estSteps, vigorous: p.highIntensity, gait: p.rhythmicGait)
        }
        let inset = bucketSec * 0.12
        return ChartInterval.combine(series, minutes: bucketMinutes).map { block in
            let start = block.ts / 1000
            return MotionBucket(id: start, startDate: Date(timeIntervalSince1970: start),
                                endDate: Date(timeIntervalSince1970: start + bucketSec),
                                insetStart: Date(timeIntervalSince1970: start + inset),
                                insetEnd: Date(timeIntervalSince1970: start + bucketSec - inset),
                                avgMet: block.sum / Double(block.count), peakMet: block.high,
                                estSteps: block.steps ?? 0, highIntensitySec: block.vigorous ?? 0,
                                hasGait: block.gait ?? false)
        }
    }

    private var tempBuckets: [TempBucket] {
        let series = summary.timeline?.temperature ?? summary.tempSeries.map { p in
            ChartInterval(ts: p.ts, sum: p.maxF, count: 1, low: p.maxF, high: p.maxF)
        }
        var segment = 0
        var last: TimeInterval?
        return ChartInterval.combine(series, minutes: bucketMinutes).map { block in
            let start = block.ts / 1000
            if let last, start - last > bucketSec { segment += 1 }
            last = start
            return TempBucket(id: start, startDate: Date(timeIntervalSince1970: start),
                              endDate: Date(timeIntervalSince1970: start + bucketSec),
                              avgF: block.sum / Double(block.count), minF: block.low,
                              maxF: block.high, count: block.count, segment: segment)
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            if showResolutionHeader {
                resolutionHeader
            }
            switch section {
            case .heartRateChart:
                heartRateCard
            case .effortChart:
                effortCard
            case .tempChart:
                temperatureCard
            case .sleepAnalysis:
                overnightCard
            default:
                EmptyView()
            }
        }
        .onChange(of: summary.selectedDate) { _, _ in resetSelection() }
        .onChange(of: bucketMinutes) { _, _ in resetSelection() }
    }

    private func resetSelection() {
        selectedHrBucket = nil
        selectedMotionBucket = nil
        selectedTempBucket = nil
        selectedSleepPoint = nil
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
            let single = Set(Dictionary(grouping: buckets, by: \.segment).filter { $0.value.count == 1 }.keys)
            if !buckets.isEmpty {
                let minVal = max(35, ((buckets.map(\.minBpm).min() ?? 50) - 8) / 10 * 10)
                let maxVal = min(210, ((buckets.map(\.maxBpm).max() ?? 120) + 12) / 10 * 10)
                let hrDomainMin = buckets.first?.startDate ?? Date()
                let hrDomainMax = buckets.last?.endDate ?? Date()
                let visibleActivities = (summary.activities ?? []).filter { $0.endDate >= hrDomainMin && $0.startDate <= hrDomainMax }
                let visibleDetected = (summary.detectedActivities ?? []).filter { $0.endDate >= hrDomainMin && $0.startDate <= hrDomainMax }

                Chart {
                    ForEach(visibleDetected) { cand in
                        RectangleMark(
                            xStart: .value("Start", max(hrDomainMin, cand.startDate)),
                            xEnd: .value("End", min(hrDomainMax, cand.endDate))
                        )
                        .foregroundStyle(Theme.amber.opacity(0.10))
                    }

                    ForEach(visibleActivities) { act in
                        let opt = ActivityTypeOption.forType(act.activityType)
                        RectangleMark(
                            xStart: .value("Start", max(hrDomainMin, act.startDate)),
                            xEnd: .value("End", min(hrDomainMax, act.endDate))
                        )
                        .foregroundStyle(Color.indigo.opacity(0.11))
                        .annotation(position: .top, alignment: .center, spacing: 2) {
                            Text("\(opt.emoji) \(act.title)")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.indigo)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.indigo.opacity(0.12)))
                        }
                    }

                    ForEach(buckets) { b in
                        AreaMark(
                            x: .value("Time", b.midDate),
                            yStart: .value("Min", b.minBpm),
                            yEnd: .value("Max", b.maxBpm),
                            series: .value("Interval", b.segment)
                        )
                        .interpolationMethod(.linear)
                        .foregroundStyle(Theme.rose.opacity(0.14))

                        LineMark(
                            x: .value("Time", b.midDate),
                            y: .value("Avg", b.avgBpm),
                            series: .value("Interval", b.segment)
                        )
                        .interpolationMethod(.linear)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .foregroundStyle(Theme.rose)

                        if single.contains(b.segment) {
                            PointMark(x: .value("Time", b.midDate), y: .value("Avg", b.avgBpm))
                                .symbolSize(12).foregroundStyle(Theme.rose)
                        }
                        if let sel = selectedHrBucket, sel.id == b.id {
                            RuleMark(x: .value("Time", b.midDate))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .foregroundStyle(Theme.rose.opacity(0.5))
                            PointMark(x: .value("Time", b.midDate), y: .value("Avg", b.avgBpm))
                                .symbolSize(64)
                                .foregroundStyle(Theme.rose)
                        }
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
                let mDomainMin = buckets.first?.startDate ?? Date()
                let mDomainMax = buckets.last?.endDate ?? Date()
                let visibleActivities = (summary.activities ?? []).filter { $0.endDate >= mDomainMin && $0.startDate <= mDomainMax }
                let visibleDetected = (summary.detectedActivities ?? []).filter { $0.endDate >= mDomainMin && $0.startDate <= mDomainMax }

                Chart {
                    ForEach(visibleDetected) { cand in
                        RectangleMark(
                            xStart: .value("Start", max(mDomainMin, cand.startDate)),
                            xEnd: .value("End", min(mDomainMax, cand.endDate))
                        )
                        .foregroundStyle(Theme.amber.opacity(0.10))
                    }

                    ForEach(visibleActivities) { act in
                        let opt = ActivityTypeOption.forType(act.activityType)
                        RectangleMark(
                            xStart: .value("Start", max(mDomainMin, act.startDate)),
                            xEnd: .value("End", min(mDomainMax, act.endDate))
                        )
                        .foregroundStyle(Color.indigo.opacity(0.11))
                        .annotation(position: .top, alignment: .center, spacing: 2) {
                            Text("\(opt.emoji) \(act.title)")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.indigo)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.indigo.opacity(0.12)))
                        }
                    }

                    ForEach(buckets) { b in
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
            let single = Set(Dictionary(grouping: buckets, by: \.segment).filter { $0.value.count == 1 }.keys)
            if !buckets.isEmpty {
                let minF = floor((buckets.map(\.minF).min() ?? 86) - 1.5)
                let maxF = ceil((buckets.map(\.maxF).max() ?? 95) + 1.5)

                Chart(buckets) { b in
                    AreaMark(
                        x: .value("Time", b.midDate),
                        yStart: .value("Min", b.minF),
                        yEnd: .value("Max", b.maxF),
                        series: .value("Interval", b.segment)
                    )
                    .interpolationMethod(.linear)
                    .foregroundStyle(Theme.blue.opacity(0.14))

                    LineMark(
                        x: .value("Time", b.midDate),
                        y: .value("Temp", b.avgF),
                        series: .value("Interval", b.segment)
                    )
                    .interpolationMethod(.linear)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .foregroundStyle(Theme.blue)

                    if single.contains(b.segment) {
                        PointMark(x: .value("Time", b.midDate), y: .value("Temp", b.avgF))
                            .symbolSize(12).foregroundStyle(Theme.blue)
                    }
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

    // MARK: - 4. Sleep Analysis & Overnight Recovery

    private var overnightCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sleep Analysis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)

                    if let sel = selectedSleepPoint {
                        Text("\(sel.stageLabel) · \(sel.date.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(sleepStageColor(sel.stage))
                    } else if let sleep = summary.sleep, let bed = sleep.bedtimeDate, let wake = sleep.wakeDate {
                        Text("\(bed.formatted(date: .omitted, time: .shortened)) → \(wake.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                Spacer()
                if let sleep = summary.sleep, let score = sleep.score {
                    Text("Score \(score) · \(sleep.scoreStatus ?? "Good")")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(score >= 85 ? Theme.emerald : (score >= 70 ? Theme.blue : Theme.amber))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule().fill(score >= 85 ? Theme.emeraldSoft : (score >= 70 ? Theme.blueSoft : Theme.amberSoft))
                        )
                } else {
                    Text("Overnight")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textMuted)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Theme.surfaceSubtle))
                }
            }

            if let sleep = summary.sleep {
                // Stepped Hypnogram Chart (5-min epochs)
                if let hypno = sleep.hypnogram, hypno.count >= 2 {
                    Chart(hypno) { pt in
                        RectangleMark(
                            xStart: .value("Start", pt.date),
                            xEnd: .value("End", pt.date.addingTimeInterval(300)),
                            yStart: .value("Low", Double(pt.stageRank) - 0.34),
                            yEnd: .value("High", Double(pt.stageRank) + 0.34)
                        )
                        .cornerRadius(3)
                        .foregroundStyle(sleepStageColor(pt.stage))

                        if let sel = selectedSleepPoint, sel.id == pt.id {
                            RuleMark(x: .value("Time", pt.date.addingTimeInterval(150)))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .foregroundStyle(Theme.textMuted.opacity(0.6))
                        }
                    }
                    .chartYScale(domain: -0.6...3.6)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: [0, 1, 2, 3]) { val in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [2, 3]))
                                .foregroundStyle(Theme.border)
                            AxisValueLabel {
                                if let idx = val.as(Int.self) {
                                    Text(["Deep", "Light", "REM", "Awake"][max(0, min(3, idx))])
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(Theme.textMuted)
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) {
                            AxisValueLabel(format: .dateTime.hour().minute())
                                .font(.system(size: 10.5).monospacedDigit())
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
                                               let nearest = hypno.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }) {
                                                if selectedSleepPoint?.id != nearest.id {
                                                    selectedSleepPoint = nearest
                                                    onScrubTick()
                                                }
                                            }
                                        }
                                        .onEnded { _ in selectedSleepPoint = nil }
                                )
                        }
                    }
                    .frame(height: 135)
                }

                // Stage Proportion Bar + Durations
                let totalMin = max(1, Double(sleep.phases.deep + sleep.phases.rem + sleep.phases.light + sleep.phases.awake))
                GeometryReader { geo in
                    HStack(spacing: 1.5) {
                        Rectangle().fill(sleepStageColor("deep"))
                            .frame(width: geo.size.width * Double(sleep.phases.deep) / totalMin)
                        Rectangle().fill(sleepStageColor("rem"))
                            .frame(width: geo.size.width * Double(sleep.phases.rem) / totalMin)
                        Rectangle().fill(sleepStageColor("light"))
                            .frame(width: geo.size.width * Double(sleep.phases.light) / totalMin)
                        Rectangle().fill(sleepStageColor("awake"))
                            .frame(width: geo.size.width * Double(sleep.phases.awake) / totalMin)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 9)

                HStack(spacing: 10) {
                    sleepStageLegend(color: sleepStageColor("deep"), label: "Deep", mins: sleep.phases.deep)
                    Spacer(minLength: 0)
                    sleepStageLegend(color: sleepStageColor("rem"), label: "REM", mins: sleep.phases.rem)
                    Spacer(minLength: 0)
                    sleepStageLegend(color: sleepStageColor("light"), label: "Light", mins: sleep.phases.light)
                    Spacer(minLength: 0)
                    sleepStageLegend(color: sleepStageColor("awake"), label: "Awake", mins: sleep.phases.awake)
                }

                // Overnight HR Nadir & HRV Recovery Curve (5-min 0x5d)
                if let vitals = sleep.overnightVitals, vitals.count >= 4 {
                    Divider().overlay(Theme.border)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Overnight HR & HRV")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            if let low = sleep.lowestHrBpm {
                                Text("Nadir \(low) bpm\(sleep.lowestHrDate.map { " · \($0.formatted(date: .omitted, time: .shortened))" } ?? "")")
                                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                                    .foregroundStyle(Theme.textMuted)
                            }
                        }

                        let minHr = max(35, (vitals.map(\.bpm).min() ?? 45) - 4)
                        let maxHr = (vitals.map(\.bpm).max() ?? 75) + 4
                        Chart(vitals) { v in
                            LineMark(
                                x: .value("Time", v.date),
                                y: .value("HR", v.bpm)
                            )
                            .interpolationMethod(.catmullRom)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                            .foregroundStyle(Theme.rose)
                        }
                        .chartYScale(domain: minHr...max(minHr + 10, maxHr))
                        .chartYAxis {
                            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                                AxisValueLabel()
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(Theme.textMuted)
                            }
                        }
                        .chartXAxis {
                            AxisMarks(values: .automatic(desiredCount: 4)) {
                                AxisValueLabel(format: .dateTime.hour().minute())
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(Theme.textMuted)
                            }
                        }
                        .frame(height: 82)
                    }
                }
            } else {
                Text("Wear the ring overnight and sync in the morning. Sleep stages are estimates. Breathing may be estimated from overnight beat intervals. Oxygen requires a ring reading.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textMuted)
            }

            Divider().overlay(Theme.border)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                overnightMetric("Sleep", value: summary.sleep.map { formatSleepMinutes($0.durationMin) } ?? "—")
                overnightMetric("Efficiency", value: summary.sleep?.efficiencyPct.map { "\($0)%" } ?? "—")
                overnightMetric("Overnight HRV", value: summary.sleep?.avgHrvMs.map { "\($0) ms" } ?? "—")
                overnightMetric(summary.breathSource == "ibi-estimate" ? "Est. breathing" : "Respiratory", value: summary.breathAvg.map { String(format: "%.1f/m", $0) } ?? "—")
                overnightMetric("Lowest HR", value: summary.sleep?.lowestHrBpm.map { "\($0) bpm" } ?? "—")
                overnightMetric("Blood Oxygen", value: summary.spo2Avg.map { String(format: "%.1f%%", $0) } ?? "—")
            }
        }
        .editorialCard()
    }

    private func sleepStageColor(_ stage: String) -> Color {
        switch stage {
        case "deep": return Color(red: 0.12, green: 0.23, blue: 0.54)
        case "rem": return Theme.blue
        case "light": return Color(red: 0.38, green: 0.65, blue: 0.98)
        default: return Theme.textFaint
        }
    }

    private func formatSleepMinutes(_ mins: Int) -> String {
        if mins >= 60 { return "\(mins / 60)h \(mins % 60)m" }
        return "\(mins)m"
    }

    private func sleepStageLegend(color: Color, label: String, mins: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.textMuted)
            }
            Text(formatSleepMinutes(mins))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
        }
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
