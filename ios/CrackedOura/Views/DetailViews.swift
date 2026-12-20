import Charts
import SwiftUI

// MARK: - Day Strain Detail View

struct StrainDetailView: View {
    let summary: DaySummary
    var onLogActivity: (() -> Void)? = nil
    var onConfirmDetected: ((DetectedActivityCandidate) -> Void)? = nil
    var onEditActivity: ((ConfirmedActivity) -> Void)? = nil

    private var strain: DayStrainSummary? { summary.dayStrain }
    private var breakdown: DayStrainBreakdown? { strain?.breakdown }

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    heroHeader
                    if let b = breakdown {
                        workoutVsAmbientCard(b)
                        loadContributionCard(b)
                        hrZonesCard(b)
                        effortBoutsCard(b)
                    } else {
                        emptyInfoCard("Sync your ring to see the full cardiovascular and effort breakdown.")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 40)
            }
        }
        .navigationTitle("Day Strain")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onLogActivity {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        onLogActivity()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(Theme.amber)
                    }
                }
            }
        }
    }

    private var heroHeader: some View {
        let score = strain?.score ?? 0
        let progress = min(1.0, max(0.0, score / 21.0))

        return VStack(spacing: 14) {
            ZStack {
                Circle()
                    .stroke(Theme.border, lineWidth: 11)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(
                        LinearGradient(colors: [Theme.amber, Theme.rose], startPoint: .topLeading, endPoint: .bottomTrailing),
                        style: StrokeStyle(lineWidth: 11, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))

                VStack(spacing: 2) {
                    Text(String(format: "%.1f", score))
                        .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                    Text("/ 21.0")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .frame(width: 118, height: 118)

            Text(strain?.level ?? "Restorative")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.amber)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Theme.amberSoft))

            HStack(spacing: 20) {
                miniStat("Active Burn", "\(summary.activeKcal) kcal")
                miniStat("Vigorous", String(format: "%.1f min", Double(summary.highIntensitySeconds) / 60.0))
                miniStat("Peak Effort", String(format: "%.1f MET", summary.peakMet))
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .editorialCard(padding: 20)
    }

    private func workoutVsAmbientCard(_ b: DayStrainBreakdown) -> some View {
        let confirmed = summary.activities ?? []
        let detected = summary.detectedActivities ?? []
        let wStrain = b.workoutStrainScore ?? 0
        let aStrain = b.ambientStrainScore ?? (strain?.score ?? 0)
        let wKcal = b.workoutKcal ?? 0
        let aKcal = b.ambientKcal ?? summary.activeKcal
        let wMin = Int((b.workoutMinutes ?? 0).rounded())

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Workout vs Daily Strain")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let onLogActivity {
                    Button("+ Tag Workout") { onLogActivity() }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.amber)
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("WORKOUT STRAIN")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(Theme.amber)
                    Text(String(format: "%.1f", wStrain))
                        .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                    Text("\(wKcal) kcal · \(wMin)m")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.amberSoft))

                VStack(alignment: .leading, spacing: 4) {
                    Text("DAILY / AMBIENT")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(Theme.textMuted)
                    Text(String(format: "%.1f", aStrain))
                        .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                    Text("\(aKcal) kcal · everyday")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surfaceSubtle))
            }

            if !confirmed.isEmpty {
                Divider().overlay(Theme.border)
                VStack(spacing: 10) {
                    ForEach(confirmed) { act in
                        let opt = ActivityTypeOption.forType(act.activityType)
                        Button {
                            onEditActivity?(act)
                        } label: {
                            HStack(spacing: 10) {
                                Text(opt.emoji).font(.system(size: 18))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(act.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    Text("\(act.startDate.formatted(date: .omitted, time: .shortened)) – \(act.endDate.formatted(date: .omitted, time: .shortened)) · \(Int(act.durationMin.rounded()))m · \(act.activeKcal) kcal")
                                        .font(.system(size: 11.5).monospacedDigit())
                                        .foregroundStyle(Theme.textMuted)
                                }
                                Spacer()
                                Text(String(format: "Strain %.1f", act.strainScore))
                                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                                    .foregroundStyle(Theme.amber)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(Theme.amberSoft))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !detected.isEmpty, let onConfirmDetected {
                Divider().overlay(Theme.border)
                ForEach(detected) { cand in
                    Button {
                        onConfirmDetected(cand)
                    } label: {
                        HStack {
                            Image(systemName: "sparkles").foregroundStyle(Theme.amber)
                            Text("Confirm \(cand.suggestedTitle) (\(cand.startDate.formatted(date: .omitted, time: .shortened)) · \(Int(cand.durationMin.rounded()))m)")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.textFaint)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .editorialCard()
    }

    private func loadContributionCard(_ b: DayStrainBreakdown) -> some View {
        let total = max(1.0, b.rawLoad)
        let items: [(String, Double, String, Color)] = [
            ("Active Burn", b.activeKcalLoad, "\(summary.activeKcal) kcal × 0.45", Theme.amber),
            ("Vigorous Effort", b.vigorousLoad, String(format: "%.1f min × 6.5", Double(summary.highIntensitySeconds) / 60.0), Theme.rose),
            ("Cardio HR Zones", b.cardioLoad, "1-min median Z2–Z5 × 3.0", Theme.blue),
            ("Peak Intensity", b.peakMetLoad, String(format: "(%.1f − 3.0) MET × 6", max(3.0, summary.peakMet)), Theme.emerald),
        ]

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("How Strain Is Calculated")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(String(format: "Load %.0f", b.rawLoad))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.textMuted)
            }

            ForEach(items, id: \.0) { title, val, formula, color in
                let pct = min(1.0, max(0.0, val / total))
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text(String(format: "+%.1f (%d%%)", val, Int((pct * 100).rounded())))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(color)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.surfaceSubtle)
                            Capsule().fill(color)
                                .frame(width: max(4, geo.size.width * pct))
                        }
                    }
                    .frame(height: 6)
                    Text(formula)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textFaint)
                }
            }

            Divider().overlay(Theme.border)
            Text("Logarithmic curve: 21 × ln(1 + load / 45) / ln(46). Early light effort ramps quickly; pushing past 15 requires sustained cardio & vigorous volume.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textMuted)
        }
        .editorialCard()
    }

    private func hrZonesCard(_ b: DayStrainBreakdown) -> some View {
        let z = b.hrZoneMinutes
        let maxHr = Double(b.maxHrEst)
        let totalMin = max(1, z.z1 + z.z2 + z.z3 + z.z4 + z.z5)
        let rows: [(String, String, Int, Color)] = [
            ("Z5 VO2 Max", "\(Int(maxHr * 0.90))+ bpm", z.z5, Theme.rose),
            ("Z4 Threshold", "\(Int(maxHr * 0.80))–\(Int(maxHr * 0.90)) bpm", z.z4, Color(red: 0.96, green: 0.35, blue: 0.25)),
            ("Z3 Tempo", "\(Int(maxHr * 0.70))–\(Int(maxHr * 0.80)) bpm", z.z3, Theme.amber),
            ("Z2 Aerobic", "\(Int(maxHr * 0.60))–\(Int(maxHr * 0.70)) bpm", z.z2, Theme.emerald),
            ("Z1 Recovery", "<\(Int(maxHr * 0.60)) bpm", z.z1, Theme.textFaint),
        ]

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Cardio HR Zones")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text("Est Max \(b.maxHrEst) bpm")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.textMuted)
            }

            ForEach(rows, id: \.0) { name, range, mins, color in
                let pct = Double(mins) / Double(totalMin)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(range)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(Theme.textFaint)
                    }
                    .frame(width: 96, alignment: .leading)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.surfaceSubtle)
                            if mins > 0 {
                                Capsule().fill(color)
                                    .frame(width: max(6, geo.size.width * pct))
                            }
                        }
                    }
                    .frame(height: 8)

                    Text("\(mins)m")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 42, alignment: .trailing)
                }
            }
        }
        .editorialCard()
    }

    private func effortBoutsCard(_ b: DayStrainBreakdown) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Detected Effort & Workout Blocks")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text("\(b.effortBouts.count)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.textMuted)
            }

            if b.effortBouts.isEmpty {
                Text("No sustained effort blocks (≥ 2.5 MET for 1+ min) detected yet for this day.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textMuted)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(b.effortBouts.reversed().enumerated()), id: \.element.id) { idx, bout in
                        if idx > 0 {
                            Divider().overlay(Theme.border).padding(.vertical, 10)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("\(bout.startDate.formatted(date: .omitted, time: .shortened)) – \(bout.endDate.formatted(date: .omitted, time: .shortened))")
                                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Theme.textPrimary)
                                Spacer()
                                Text(String(format: "%.1f min", bout.durationMin))
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(bout.peakMet >= 5.0 ? Theme.amber : Theme.emerald)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(bout.peakMet >= 5.0 ? Theme.amberSoft : Theme.emeraldSoft))
                            }

                            HStack(spacing: 14) {
                                Text(String(format: "Peak %.1f MET", bout.peakMet))
                                Text(String(format: "Avg %.1f MET", bout.avgMet))
                                Text("\(bout.estKcal) kcal")
                                Text("~\(bout.estSteps) steps")
                            }
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                        }
                    }
                }
            }
        }
        .editorialCard()
    }

    private func miniStat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textMuted)
        }
    }

    private func emptyInfoCard(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .editorialCard()
    }
}

// MARK: - Readiness Detail View

struct ReadinessDetailView: View {
    let summary: DaySummary

    private var readiness: ReadinessSummary? { summary.readiness }

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    heroHeader
                    factorsCard
                    if let sleep = summary.sleep {
                        overnightRecoveryCard(sleep)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 40)
            }
        }
        .navigationTitle("Readiness")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var heroHeader: some View {
        let isCalibrating = readiness?.isCurrentlyCalibrating ?? false
        let calNights = readiness?.baselineDaysAvailable ?? 0
        let remaining = readiness?.daysUntilCalibrated ?? max(0, 7 - calNights)
        let score = readiness?.score ?? 0
        let progress = isCalibrating
            ? min(1.0, max(0.06, Double(calNights) / 7.0))
            : min(1.0, max(0.0, Double(score) / 100.0))

        return VStack(spacing: 14) {
            ZStack {
                Circle()
                    .stroke(Theme.border, lineWidth: 11)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(
                        LinearGradient(
                            colors: isCalibrating ? [Theme.textMuted, Theme.blue.opacity(0.7)] : [Theme.emerald, Theme.blue],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        style: StrokeStyle(lineWidth: 11, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))

                VStack(spacing: 2) {
                    Text(isCalibrating ? "\(calNights)/7" : "\(score)")
                        .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                    Text(isCalibrating ? "sleep nights" : "/ 100")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .frame(width: 118, height: 118)

            Text(isCalibrating ? "Calibrating" : (readiness?.status ?? "Baseline"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isCalibrating ? Theme.textMuted : Theme.emerald)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(isCalibrating ? Theme.surfaceSubtle : Theme.emeraldSoft))

            if isCalibrating {
                Text("Building your personal 7-night sleep HRV, resting HR & skin temperature baselines (\(remaining) more \(remaining == 1 ? "night" : "nights") to go)\(readiness?.provisionalScore.map { " · Provisional \($0)" } ?? "").")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textMuted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .editorialCard(padding: 20)
    }

    private var factorsCard: some View {
        let f = readiness?.factors
        let isCalibrating = readiness?.isCurrentlyCalibrating ?? false
        return VStack(alignment: .leading, spacing: 12) {
            Text(isCalibrating ? "Provisional Factors" : "Score Breakdown")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)

            factorRow(
                title: "Baseline",
                detail: "Starting readiness anchor",
                impact: f?.baseScore ?? 80,
                isBase: true
            )
            Divider().overlay(Theme.border)
            factorRow(
                title: "HRV (RMSSD)",
                detail: summary.hrvRmssd.map { "\($0) ms beat-to-beat variability" } ?? "Awaiting HRV",
                impact: f?.hrvImpact ?? 0
            )
            Divider().overlay(Theme.border)
            factorRow(
                title: "Resting Heart Rate",
                detail: summary.heartRate?.resting.map { "\($0) bpm resting" } ?? "Awaiting HR",
                impact: f?.rhrImpact ?? 0
            )
            Divider().overlay(Theme.border)
            factorRow(
                title: "Skin Temperature",
                detail: summary.latestTemp.map { String(format: "%.1f°F (%.1f°C)", $0.maxF, $0.maxC) } ?? "Awaiting temp",
                impact: f?.tempImpact ?? 0
            )
            Divider().overlay(Theme.border)
            factorRow(
                title: "Sleep Duration",
                detail: summary.sleep.map { "\($0.durationMin / 60)h \($0.durationMin % 60)m tracked" } ?? "No sleep logged yet",
                impact: f?.sleepImpact ?? 0
            )
        }
        .editorialCard()
    }

    private func factorRow(title: String, detail: String, impact: Int, isBase: Bool = false) -> some View {
        let label = isBase ? "\(impact)" : (impact > 0 ? "+\(impact)" : "\(impact)")
        let color: Color = isBase ? Theme.textPrimary : (impact > 0 ? Theme.emerald : (impact < 0 ? Theme.rose : Theme.textMuted))
        let bg: Color = isBase ? Theme.surfaceSubtle : (impact > 0 ? Theme.emeraldSoft : (impact < 0 ? Theme.roseSoft : Theme.surfaceSubtle))

        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(detail)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.textMuted)
            }
            Spacer()
            Text(label)
                .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                .foregroundStyle(color)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(bg))
        }
    }

    private func overnightRecoveryCard(_ sleep: SleepSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Overnight Recovery Vitals")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 14) {
                recoveryCell("Lowest HR Nadir", sleep.lowestHrBpm.map { "\($0) bpm" } ?? "—", sleep.lowestHrDate.map { $0.formatted(date: .omitted, time: .shortened) })
                recoveryCell("Overnight HRV", sleep.avgHrvMs.map { "\($0) ms" } ?? "—", sleep.peakHrvMs.map { "Peak \($0) ms" })
                recoveryCell("Sleep Score", sleep.score.map { "\($0) / 100" } ?? "—", sleep.scoreStatus)
                recoveryCell(summary.breathSource == "ibi-estimate" ? "Est. breathing rate" : "Respiratory Rate", summary.breathAvg.map { String(format: "%.1f /min", $0) } ?? "—", sleep.efficiencyPct.map { "\($0)% efficiency" })
            }
        }
        .editorialCard()
    }

    private func recoveryCell(_ title: String, _ value: String, _ sub: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11)).foregroundStyle(Theme.textMuted)
            Text(value).font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(Theme.textPrimary)
            if let sub {
                Text(sub).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.textFaint)
            }
        }
    }
}

// MARK: - Sleep Detail View

struct SleepDetailView: View {
    let summary: DaySummary
    let onScrubTick: () -> Void

    @State private var selectedPoint: SleepHypnogramPoint?

    private var sleep: SleepSummary? { summary.sleep }

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    if let sl = sleep {
                        heroHeader(sl)
                        scoreBreakdownCard(sl)
                        if let hypno = sl.hypnogram, hypno.count >= 2 {
                            hypnogramCard(sl, hypno: hypno)
                        }
                        if let vitals = sl.overnightVitals, vitals.count >= 4 {
                            overnightCurvesCard(sl, vitals: vitals)
                        }
                        vitalsGridCard(sl)
                    } else {
                        Text("Wear your ring overnight to unlock Sleep Score, Deep/REM/Light stages, hypnogram, and overnight HRV recovery.")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .editorialCard()
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 40)
            }
        }
        .navigationTitle("Sleep")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func heroHeader(_ sl: SleepSummary) -> some View {
        let score = sl.score ?? 0
        let progress = min(1.0, max(0.0, Double(score) / 100.0))

        return VStack(spacing: 14) {
            ZStack {
                Circle()
                    .stroke(Theme.border, lineWidth: 11)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(
                        LinearGradient(colors: [Theme.blue, Color(red: 0.35, green: 0.45, blue: 0.95)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        style: StrokeStyle(lineWidth: 11, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))

                VStack(spacing: 2) {
                    Text("\(score)")
                        .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                    Text("/ 100")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .frame(width: 118, height: 118)

            Text(sl.scoreStatus ?? "Good")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.blue)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Theme.blueSoft))

            if let bed = sl.bedtimeDate, let wake = sl.wakeDate {
                Text("\(bed.formatted(date: .omitted, time: .shortened)) → \(wake.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textMuted)
            }

            HStack(spacing: 20) {
                miniStat("Total Sleep", formatMin(sl.durationMin))
                miniStat("Efficiency", sl.efficiencyPct.map { "\($0)%" } ?? "—")
                miniStat("Lowest HR", sl.lowestHrBpm.map { "\($0) bpm" } ?? "—")
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .editorialCard(padding: 20)
    }

    private func scoreBreakdownCard(_ sl: SleepSummary) -> some View {
        let dur = max(1, sl.durationMin)
        let eff = sl.efficiencyPct ?? 85
        let rest = sl.restfulnessPct ?? 80
        let lat = sl.latencyMin ?? 10
        let deepPct = Double(sl.phases.deep) / Double(dur)
        let remPct = Double(sl.phases.rem) / Double(dur)

        let durPts = min(1.0, Double(dur) / 450.0) * 35.0
        let effPts = min(1.0, Double(eff) / 92.0) * 20.0
        let deepPts = min(1.0, deepPct / 0.18) * 15.0
        let remPts = min(1.0, remPct / 0.22) * 15.0
        let restPts = (Double(rest) / 100.0) * 10.0
        let latPts: Double = (lat >= 5 && lat <= 25) ? 5.0 : 3.0

        let rows: [(String, String, Double, Double, Color)] = [
            ("Total Sleep", "\(formatMin(sl.durationMin)) (target 7h 30m)", durPts, 35, Theme.blue),
            ("Efficiency", "\(eff)% time asleep in bed", effPts, 20, Theme.emerald),
            ("Deep Sleep", "\(formatMin(sl.phases.deep)) (\(Int((deepPct * 100).rounded()))%)", deepPts, 15, Color(red: 0.12, green: 0.23, blue: 0.54)),
            ("REM Sleep", "\(formatMin(sl.phases.rem)) (\(Int((remPct * 100).rounded()))%)", remPts, 15, Theme.blue),
            ("Restfulness", "\(rest)% calm stillness", restPts, 10, Theme.emerald),
            ("Latency", "\(lat)m to fall asleep", latPts, 5, Theme.amber),
        ]

        return VStack(alignment: .leading, spacing: 12) {
            Text("Score Contributors")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)

            ForEach(rows, id: \.0) { title, detail, earned, maxPts, color in
                let frac = min(1.0, max(0.0, earned / maxPts))
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text(String(format: "%.0f / %.0f", earned, maxPts))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(color)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.surfaceSubtle)
                            Capsule().fill(color).frame(width: max(4, geo.size.width * frac))
                        }
                    }
                    .frame(height: 6)
                    Text(detail)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textFaint)
                }
            }
        }
        .editorialCard()
    }

    private func hypnogramCard(_ sl: SleepSummary, hypno: [SleepHypnogramPoint]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sleep Stages Hypnogram")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let sel = selectedPoint {
                    Text("\(sel.stageLabel) · \(sel.date.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(stageColor(sel.stage))
                } else {
                    Text("5m epochs")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textMuted)
                }
            }

            Chart(hypno) { pt in
                RectangleMark(
                    xStart: .value("Start", pt.date),
                    xEnd: .value("End", pt.date.addingTimeInterval(300)),
                    yStart: .value("Low", Double(pt.stageRank) - 0.34),
                    yEnd: .value("High", Double(pt.stageRank) + 0.34)
                )
                .cornerRadius(3)
                .foregroundStyle(stageColor(pt.stage))

                if let sel = selectedPoint, sel.id == pt.id {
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
                                        if selectedPoint?.id != nearest.id {
                                            selectedPoint = nearest
                                            onScrubTick()
                                        }
                                    }
                                }
                                .onEnded { _ in selectedPoint = nil }
                        )
                }
            }
            .frame(height: 155)

            HStack {
                stagePill("Deep", sl.phases.deep, stageColor("deep"))
                Spacer(minLength: 0)
                stagePill("REM", sl.phases.rem, stageColor("rem"))
                Spacer(minLength: 0)
                stagePill("Light", sl.phases.light, stageColor("light"))
                Spacer(minLength: 0)
                stagePill("Awake", sl.phases.awake, stageColor("awake"))
            }
        }
        .editorialCard()
    }

    private func overnightCurvesCard(_ sl: SleepSummary, vitals: [OvernightVitalPoint]) -> some View {
        let minHr = max(35, (vitals.map(\.bpm).min() ?? 45) - 4)
        let maxHr = (vitals.map(\.bpm).max() ?? 75) + 4
        let minHrv = max(10, (vitals.map(\.hrv).min() ?? 30) - 10)
        let maxHrv = (vitals.map(\.hrv).max() ?? 100) + 10

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Overnight Heart Rate")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    if let low = sl.lowestHrBpm {
                        Text("Nadir \(low) bpm\(sl.lowestHrDate.map { " · \($0.formatted(date: .omitted, time: .shortened))" } ?? "")")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.rose)
                    }
                }
                Chart(vitals) { v in
                    LineMark(x: .value("Time", v.date), y: .value("BPM", v.bpm))
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .foregroundStyle(Theme.rose)
                }
                .chartYScale(domain: minHr...max(minHr + 10, maxHr))
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 3])).foregroundStyle(Theme.border)
                        AxisValueLabel().font(.system(size: 10).monospacedDigit()).foregroundStyle(Theme.textMuted)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisValueLabel(format: .dateTime.hour().minute()).font(.system(size: 10).monospacedDigit()).foregroundStyle(Theme.textMuted)
                    }
                }
                .frame(height: 105)
            }

            Divider().overlay(Theme.border)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Overnight HRV (RMSSD)")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    if let avg = sl.avgHrvMs {
                        Text("Avg \(avg) ms\(sl.peakHrvMs.map { " · Peak \($0) ms" } ?? "")")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.blue)
                    }
                }
                Chart(vitals) { v in
                    AreaMark(
                        x: .value("Time", v.date),
                        yStart: .value("Base", minHrv),
                        yEnd: .value("HRV", v.hrv)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(Theme.blue.opacity(0.14))

                    LineMark(x: .value("Time", v.date), y: .value("HRV", v.hrv))
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .foregroundStyle(Theme.blue)
                }
                .chartYScale(domain: minHrv...max(minHrv + 20, maxHrv))
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 3])).foregroundStyle(Theme.border)
                        AxisValueLabel().font(.system(size: 10).monospacedDigit()).foregroundStyle(Theme.textMuted)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisValueLabel(format: .dateTime.hour().minute()).font(.system(size: 10).monospacedDigit()).foregroundStyle(Theme.textMuted)
                    }
                }
                .frame(height: 105)
            }
        }
        .editorialCard()
    }

    private func vitalsGridCard(_ sl: SleepSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Overnight Vitals")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 14) {
                vitalCell("Time in Bed", sl.timeInBedMin.map { formatMin($0) } ?? "—")
                vitalCell("Sleep Latency", sl.latencyMin.map { "\($0) min" } ?? "—")
                vitalCell("Restfulness", sl.restfulnessPct.map { "\($0)%" } ?? "—")
                vitalCell(summary.breathSource == "ibi-estimate" ? "Est. breathing rate" : "Respiratory Rate", summary.breathAvg.map { String(format: "%.1f /min", $0) } ?? "—")
                vitalCell("Avg Overnight HR", sl.avgHrBpm.map { "\($0) bpm" } ?? "—")
                vitalCell("Blood Oxygen", summary.spo2Avg.map { String(format: "%.1f%%", $0) } ?? "—")
            }
        }
        .editorialCard()
    }

    private func miniStat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textMuted)
        }
    }

    private func vitalCell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11)).foregroundStyle(Theme.textMuted)
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(Theme.textPrimary)
        }
    }

    private func stagePill(_ label: String, _ mins: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.textMuted)
            }
            Text(formatMin(mins))
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
        }
    }

    private func stageColor(_ stage: String) -> Color {
        switch stage {
        case "deep": return Color(red: 0.12, green: 0.23, blue: 0.54)
        case "rem": return Theme.blue
        case "light": return Color(red: 0.38, green: 0.65, blue: 0.98)
        default: return Theme.textFaint
        }
    }

    private func formatMin(_ mins: Int) -> String {
        mins >= 60 ? "\(mins / 60)h \(mins % 60)m" : "\(mins)m"
    }
}

// MARK: - Customize Dashboard Layout Sheet

struct CustomizeLayoutSheet: View {
    @Binding var layout: DashboardLayoutConfig
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(layout.sectionOrder) { section in
                        HStack(spacing: 12) {
                            Image(systemName: section.icon)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Theme.textMuted)
                                .frame(width: 22)
                            Toggle(
                                section.title,
                                isOn: Binding(
                                    get: { !layout.hiddenSections.contains(section) },
                                    set: { isOn in
                                        if isOn { layout.hiddenSections.remove(section) }
                                        else { layout.hiddenSections.insert(section) }
                                        layout.save()
                                    }
                                )
                            )
                            .tint(Theme.emerald)
                        }
                    }
                    .onMove { indices, newOffset in
                        layout.sectionOrder.move(fromOffsets: indices, toOffset: newOffset)
                        layout.save()
                    }
                } header: {
                    Text("Dashboard Sections (Drag to Reorder)")
                }

                Section {
                    ForEach(layout.kpiOrder) { kpi in
                        Toggle(
                            kpi.title,
                            isOn: Binding(
                                get: { !layout.hiddenKPIs.contains(kpi) },
                                set: { isOn in
                                    if isOn { layout.hiddenKPIs.remove(kpi) }
                                    else { layout.hiddenKPIs.insert(kpi) }
                                    layout.save()
                                }
                            )
                        )
                        .tint(Theme.emerald)
                    }
                    .onMove { indices, newOffset in
                        layout.kpiOrder.move(fromOffsets: indices, toOffset: newOffset)
                        layout.save()
                    }
                } header: {
                    Text("Daily Vitals Cards (Drag to Reorder)")
                }

                Section {
                    Button(role: .destructive) {
                        layout = .default
                        layout.save()
                    } label: {
                        Text("Reset to Default Layout")
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Customize Dashboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}
