import ComposableArchitecture
import SwiftUI

struct DashboardView: View {
    @Bindable var store: StoreOf<AppFeature>

    @AppStorage("healthWorkouts") private var healthWorkouts = false
    @State private var layout: DashboardLayoutConfig = DashboardLayoutConfig.load()
    @State private var showCustomizeSheet: Bool = false
    @State private var journalDraft: JournalDraft?
    @State private var bucketMinutes: Int = 10

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    private var firstTimelineChartSection: DashboardSectionID? {
        layout.visibleSections.first { $0 == .heartRateChart || $0 == .effortChart || $0 == .tempChart }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.canvas.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 18) {
                        headerBar
                        dateNavigator
                        NavigationLink {
                            TrendsView(base: store.workerURL, token: store.syncToken,
                                       ring: "0x" + store.lockedRingTag, available: store.summary.availableDates)
                        } label: {
                            Label("Trends & reports", systemImage: "chart.bar.xaxis")
                            Spacer()
                            Text("7 / 28 / 30 days").foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                        if let err = store.errorMessage {
                            errorBanner(err)
                        }
                        if store.ring != nil, store.summary.selectedDate == store.selectedDateKey {
                            if let saved = store.cachedAt {
                                HStack {
                                    Label("Saved \(saved.formatted(date: .abbreviated, time: .shortened))", systemImage: "internaldrive")
                                    Spacer()
                                    if store.isLoadingCloud { ProgressView().controlSize(.small) }
                                }
                                .font(.footnote).foregroundStyle(.secondary)
                            }
                            ForEach(layout.visibleSections) { section in
                                sectionView(for: section)
                            }
                        } else if store.isLoadingCloud {
                            ProgressView("Loading day…").padding(.top, 48)
                        } else {
                            ContentUnavailableView {
                                Label("Day unavailable", systemImage: "wifi.slash")
                            } description: {
                                Text("There’s no saved dashboard for this date.")
                            } actions: {
                                Button("Retry") { store.send(.fetchCloudState(store.selectedDateKey)) }
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
                .refreshable {
                    await store.send(.pullToRefresh).finish()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { dest in
                if dest == "strain" {
                    StrainDetailView(
                        summary: store.summary,
                        onLogActivity: { store.send(.openLogActivity) },
                        onConfirmDetected: { store.send(.openConfirmDetected($0)) },
                        onEditActivity: { store.send(.openEditActivity($0)) }
                    )
                } else if dest == "readiness" {
                    ReadinessDetailView(summary: store.summary)
                } else if dest == "sleep" {
                    SleepDetailView(summary: store.summary) {
                        Task { await HapticsClient.liveValue.selectionTick() }
                    }
                }
            }
        }
        .onAppear {
            store.send(.onAppear)
        }
        .sheet(isPresented: $store.showPulse) {
            LivePulseView(tag: store.lockedRingTag)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $store.showSettings) {
            SettingsSheetView(store: store)
                .presentationDetents([.medium, .large])
                .presentationCornerRadius(24)
        }
        .sheet(isPresented: $store.showCalendarSheet) {
            calendarSheet
                .presentationDetents([.medium])
                .presentationCornerRadius(24)
        }
        .sheet(isPresented: $showCustomizeSheet) {
            CustomizeLayoutSheet(layout: $layout)
                .presentationDetents([.medium, .large])
                .presentationCornerRadius(24)
        }
        .sheet(item: $journalDraft) { draft in
            JournalEditor(base: store.workerURL, token: store.syncToken, draft: draft) {
                store.send(.fetchCloudState(draft.day))
            }
        }
        .sheet(item: $store.activityDraft) { draft in
            ActivityTagSheetView(
                draft: draft,
                isSaving: store.isSavingActivity,
                onSave: { req, existingId in
                    store.send(.saveActivity(req, existingId: existingId))
                },
                onDelete: { id in
                    store.send(.deleteActivity(id))
                },
                onCancel: {
                    store.send(.closeActivitySheet)
                }
            )
            .presentationDetents([.large])
            .presentationCornerRadius(24)
        }
    }

    @ViewBuilder
    private func sectionView(for section: DashboardSectionID) -> some View {
        switch section {
        case .heroRings:
            strainReadinessHero
        case .goal:
            ActivityGoalCard(summary: store.summary, today: store.isViewingToday,
                             key: ExportScope(store.workerURL, store.syncToken, "0x" + store.lockedRingTag).key)
        case .activities:
            activitiesCard
            if healthWorkouts {
                HealthWorkouts(date: store.selectedDate, summary: store.summary)
                    .id(store.selectedDateKey)
            }
        case .kpiGrid:
            if !layout.visibleKPIs.isEmpty {
                kpiGrid
            }
        case .sleepAnalysis:
            NavigationLink(value: "sleep") {
                ChartsSectionView(
                    section: .sleepAnalysis,
                    summary: store.summary,
                    bucketMinutes: $bucketMinutes,
                    showResolutionHeader: false
                ) {
                    Task { await HapticsClient.liveValue.selectionTick() }
                }
            }
            .buttonStyle(.plain)
        case .heartRateChart, .effortChart, .tempChart:
            ChartsSectionView(
                section: section,
                summary: store.summary,
                bucketMinutes: $bucketMinutes,
                showResolutionHeader: section == firstTimelineChartSection
            ) {
                Task { await HapticsClient.liveValue.selectionTick() }
            }
            if section == .heartRateChart && store.isViewingToday && !store.ringAuthKeyHex.isEmpty {
                Button {
                    store.showPulse = true
                } label: {
                    Label("Check live heart rate", systemImage: "heart.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(store.isSyncing)
            }
        case .journal:
            journalCard
        }
    }

    // MARK: - Header with 3D Brushed Titanium Ring + Battery Indicator

    private var headerBar: some View {
        let batteryLevel = store.ring?.battery?.level
        let onCharger = store.ring?.advFlags?.onCharger ?? false

        return HStack(spacing: 12) {
            VStack(spacing: 3) {
                BrushedTitaniumRingView(size: 56)
                    .frame(width: 56, height: 56)

                if let bat = batteryLevel {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(bat <= 20 ? Theme.amber : Theme.emerald)
                            .frame(width: 5, height: 5)
                        Text(onCharger ? "⚡️\(bat)%" : "\(bat)%")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(store.ring?.name ?? "Oura Ring")
                    .font(.system(size: 21, weight: .semibold, design: .default))
                    .tracking(-0.4)
                    .foregroundStyle(Theme.textPrimary)

                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)
                        .opacity(store.isSyncing ? 0.45 : 1.0)
                        .animation(
                            store.isSyncing
                                ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true)
                                : .easeOut(duration: 0.25),
                            value: store.isSyncing
                        )

                    Text(statusSubtitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.numericText(countsDown: false))
                        .animation(.snappy(duration: 0.26, extraBounce: 0), value: statusSubtitle)
                }
                .frame(height: 18, alignment: .leading)
            }

            Spacer()

            // Customize Dashboard Layout
            Button {
                Task { await HapticsClient.liveValue.lightTap() }
                showCustomizeSheet = true
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Theme.surface).overlay(Circle().strokeBorder(Theme.border)))
            }
            .accessibilityLabel("Customize Dashboard")

            // Pin Live Activity to Lock Screen & Dynamic Island
            Button {
                store.send(.toggleLiveActivity)
            } label: {
                Image(systemName: store.isLiveActivityActive ? "waveform.circle.fill" : "waveform.circle")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(store.isLiveActivityActive ? Theme.emerald : Theme.textSecondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Theme.surface).overlay(Circle().strokeBorder(Theme.border)))
            }
            .accessibilityLabel("Toggle Live Activity")

            // Settings
            Button {
                store.send(.setSettingsPresented(true))
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Theme.surface).overlay(Circle().strokeBorder(Theme.border)))
            }
            .accessibilityLabel("Settings")
        }
    }

    // MARK: - Date Navigator

    private var dateNavigator: some View {
        HStack {
            Button {
                store.send(.previousDay)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 34, height: 34)
            }

            Spacer()

            Button {
                store.send(.setCalendarPresented(true))
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                    Text(store.isViewingToday ? "Today · \(DateFormatter.friendlyDay.string(from: store.selectedDate))" : DateFormatter.friendlyDay.string(from: store.selectedDate))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                }
            }

            Spacer()

            if !store.isViewingToday {
                Button {
                    store.send(.jumpToToday)
                } label: {
                    Text("Today")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.emerald)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Theme.emeraldSoft))
                }
                .padding(.trailing, 4)
            }

            Button {
                store.send(.nextDay)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(store.isViewingToday ? Theme.textFaint : Theme.textSecondary)
                    .frame(width: 34, height: 34)
            }
            .disabled(store.isViewingToday)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(Theme.surface)
                .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
                .shadow(color: Color.black.opacity(0.025), radius: 4, y: 1)
        )
    }

    // MARK: - Day Strain & Readiness Hero Rings

    private var strainReadinessHero: some View {
        let strain = store.summary.dayStrain
        let readiness = store.summary.readiness
        let isCalibrating = readiness?.isCurrentlyCalibrating ?? false
        let calNights = readiness?.baselineDaysAvailable ?? 0
        let strainProgress = min(1.0, max(0.0, (strain?.score ?? 0) / 21.0))
        let readinessProgress = isCalibrating
            ? min(1.0, max(0.06, Double(calNights) / 7.0))
            : min(1.0, max(0.0, Double(readiness?.score ?? 0) / 100.0))

        return HStack(spacing: 12) {
            NavigationLink(value: "strain") {
                heroRingCard(
                    title: "DAY STRAIN",
                    value: strain.map { String(format: "%.1f", $0.score) } ?? "0.0",
                    denominator: "/ 21",
                    subtitle: strain?.level ?? "Restorative",
                    progress: strainProgress,
                    accent: Theme.amber,
                    accentSoft: Theme.amberSoft,
                    gradient: [Theme.amber, Theme.rose]
                )
            }
            .buttonStyle(.plain)

            NavigationLink(value: "readiness") {
                heroRingCard(
                    title: "READINESS",
                    value: isCalibrating ? "\(calNights)/7" : (readiness?.score.map { "\($0)" } ?? "—"),
                    denominator: isCalibrating ? "nights" : (readiness?.score != nil ? "/ 100" : ""),
                    subtitle: isCalibrating ? "Calibrating" : (readiness?.status ?? "Baseline"),
                    progress: readinessProgress,
                    accent: isCalibrating ? Theme.textMuted : Theme.emerald,
                    accentSoft: isCalibrating ? Theme.surfaceSubtle : Theme.emeraldSoft,
                    gradient: isCalibrating ? [Theme.textMuted, Theme.blue.opacity(0.6)] : [Theme.emerald, Theme.blue]
                )
            }
            .buttonStyle(.plain)
        }
        .animation(Theme.spring, value: strain?.score ?? 0)
        .animation(Theme.spring, value: readiness?.score ?? 0)
    }

    private func heroRingCard(
        title: String,
        value: String,
        denominator: String,
        subtitle: String,
        progress: Double,
        accent: Color,
        accentSoft: Color,
        gradient: [Color]
    ) -> some View {
        VStack(spacing: 12) {
            HStack {
                Spacer()
                Text(title)
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(Theme.textMuted)
                Spacer()
            }
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Theme.textFaint)
            }

            ZStack {
                Circle()
                    .stroke(Theme.border, lineWidth: 8)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(
                        LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing),
                        style: StrokeStyle(lineWidth: 8, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.spring(response: 0.7, dampingFraction: 0.85), value: progress)

                VStack(spacing: 1) {
                    Text(value)
                        .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                        .contentTransition(.numericText())
                    if !denominator.isEmpty {
                        Text(denominator)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.textFaint)
                    }
                }
            }
            .frame(width: 86, height: 86)

            Text(subtitle)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(accentSoft))
        }
        .frame(maxWidth: .infinity)
        .editorialCard(padding: 16)
    }

    // MARK: - Workouts & Retroactive Activity Tagging

    private var activitiesCard: some View {
        let confirmed = store.summary.activities ?? []
        let detected = store.summary.detectedActivities ?? []
        let bd = store.summary.dayStrain?.breakdown

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Workouts & Activities")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    if let bd, (bd.workoutMinutes ?? 0) > 0 {
                        Text(String(format: "Workout Strain %.1f · Daily %.1f", bd.workoutStrainScore ?? 0, bd.ambientStrainScore ?? 0))
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.amber)
                    } else if !detected.isEmpty {
                        Text("\(detected.count) auto-detected \(detected.count == 1 ? "session" : "sessions") ready to tag")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.amber)
                    } else {
                        Text("Separate workouts from daily office strain")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                Spacer()
                Button {
                    store.send(.openLogActivity)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                        Text("Log")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Theme.textPrimary))
                }
                .buttonStyle(.plain)
            }

            // Pending Auto-Detected Activities
            if !detected.isEmpty {
                VStack(spacing: 10) {
                    ForEach(detected) { cand in
                        let opt = ActivityTypeOption.forType(cand.suggestedType)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.amber)
                                Text("DETECTED ACTIVITY")
                                    .font(.system(size: 10, weight: .bold))
                                    .tracking(0.5)
                                    .foregroundStyle(Theme.amber)
                                Spacer()
                                Text("\(cand.startDate.formatted(date: .omitted, time: .shortened)) – \(cand.endDate.formatted(date: .omitted, time: .shortened))")
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Theme.textMuted)
                            }

                            HStack(spacing: 10) {
                                Text(opt.emoji)
                                    .font(.system(size: 22))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(cand.suggestedTitle) · \(Int(cand.durationMin.rounded()))m")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    Text(String(format: "Est Strain %.1f · %d kcal · %.1f MET peak%@", cand.strainScore, cand.estKcal, cand.peakMet, cand.avgHrBpm.map { " · \($0) bpm" } ?? ""))
                                        .font(.system(size: 11.5).monospacedDigit())
                                        .foregroundStyle(Theme.textMuted)
                                }
                            }

                            HStack(spacing: 8) {
                                Button {
                                    store.send(.openConfirmDetected(cand))
                                } label: {
                                    Text("Confirm & Tag")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.textPrimary))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    store.send(.dismissDetectedActivity(cand))
                                } label: {
                                    Text("Dismiss")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Theme.textMuted)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
                                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.amberSoft))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                .foregroundStyle(Theme.amber.opacity(0.55))
                        )
                    }
                }
            }

            // Confirmed Activities
            if !confirmed.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(confirmed.enumerated()), id: \.element.id) { idx, act in
                        if idx > 0 {
                            Divider().overlay(Theme.border).padding(.vertical, 10)
                        }
                        let opt = ActivityTypeOption.forType(act.activityType)
                        Button {
                            store.send(.openEditActivity(act))
                        } label: {
                            HStack(spacing: 12) {
                                Text(opt.emoji)
                                    .font(.system(size: 20))
                                    .frame(width: 38, height: 38)
                                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.indigo.opacity(0.10)))

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(act.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(Theme.textPrimary)
                                        Text(act.intensity.replacingOccurrences(of: "_", with: " ").capitalized)
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Theme.textMuted)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Theme.surfaceSubtle))
                                    }
                                    Text("\(act.startDate.formatted(date: .omitted, time: .shortened)) – \(act.endDate.formatted(date: .omitted, time: .shortened)) · \(Int(act.durationMin.rounded()))m · \(act.activeKcal) kcal\(act.avgHrBpm.map { " · \($0) bpm" } ?? "")")
                                        .font(.system(size: 11.5).monospacedDigit())
                                        .foregroundStyle(Theme.textMuted)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(String(format: "%.1f", act.strainScore))
                                        .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                                        .foregroundStyle(Theme.amber)
                                    Text("STRAIN")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(Theme.textFaint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if detected.isEmpty {
                Text("No workouts tagged yet. Sync after a session for automatic detection, or tap + Log to retroactively tag any workout.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textMuted)
                    .padding(.top, 2)
            }
        }
        .editorialCard()
    }

    // MARK: - Customizable Editorial KPI Bento Cards

    private var kpiGrid: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(layout.visibleKPIs) { kpi in
                kpiView(for: kpi)
            }
        }
        .animation(Theme.spring, value: store.summary.totalSteps)
        .animation(Theme.spring, value: store.summary.activeKcal)
    }

    @ViewBuilder
    private func kpiView(for kpi: KPICardID) -> some View {
        switch kpi {
        case .sleepScore:
            NavigationLink(value: "sleep") {
                let sl = store.summary.sleep
                kpiCard(
                    label: "SLEEP SCORE",
                    chip: sl?.scoreStatus ?? "Overnight",
                    chipColor: Theme.blue,
                    chipBg: Theme.blueSoft,
                    value: sl?.score.map { "\($0)" } ?? "—",
                    unit: sl?.score != nil ? "/ 100" : "",
                    sub: sl.map { "\($0.durationMin / 60)h \($0.durationMin % 60)m · \($0.efficiencyPct ?? 85)% eff" } ?? "Wear overnight",
                    showChevron: true
                )
            }
            .buttonStyle(.plain)

        case .restingHR:
            kpiCard(
                label: "RESTING HR",
                chip: store.summary.heartRate.map { "\($0.min)–\($0.max)" } ?? "—",
                chipColor: Theme.rose,
                chipBg: Theme.roseSoft,
                value: (store.summary.heartRate?.resting ?? store.summary.heartRate?.min).map { "\($0)" } ?? "—",
                unit: "bpm",
                sub: store.summary.heartRate.map { "Latest \($0.latest) · Avg \($0.avg)" } ?? "Sampling PPG"
            )

        case .hrv:
            kpiCard(
                label: "HRV",
                chip: "Recovery",
                chipColor: Theme.blue,
                chipBg: Theme.blueSoft,
                value: store.summary.hrvRmssd.map { "\($0)" } ?? "—",
                unit: "ms",
                sub: (store.summary.hrvRmssd ?? 0) >= 50 ? "RMSSD · Strong balance" : "RMSSD variability"
            )

        case .steps:
            kpiCard(
                label: "STEPS",
                chip: String(format: "%.2f mi", store.summary.estDistanceMiles),
                chipColor: Theme.emerald,
                chipBg: Theme.emeraldSoft,
                value: store.summary.totalSteps.formatted(),
                unit: "",
                sub: String(format: "%.1f min active", Double(store.summary.activeSeconds) / 60.0)
            )

        case .activeBurn:
            kpiCard(
                label: "ACTIVE BURN",
                chip: String(format: "%.1f MET", store.summary.peakMet),
                chipColor: Theme.amber,
                chipBg: Theme.amberSoft,
                value: "\(store.summary.activeKcal)",
                unit: "kcal",
                sub: "\(store.summary.totalKcal) kcal total"
            )

        case .skinTemp:
            kpiCard(
                label: "SKIN TEMP",
                chip: store.summary.latestTemp.map { String(format: "%.1f°C", $0.maxC) } ?? "—",
                chipColor: Theme.textMuted,
                chipBg: Theme.surfaceSubtle,
                value: store.summary.latestTemp.map { String(format: "%.1f", $0.maxF) } ?? "—",
                unit: "°F",
                sub: "\(store.summary.timeline?.temperature.reduce(0) { $0 + $1.count } ?? store.summary.tempSeries.count) readings"
            )
        }
    }

    private func kpiCard(
        label: String,
        chip: String,
        chipColor: Color,
        chipBg: Color,
        value: String,
        unit: String,
        sub: String,
        showChevron: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(label)
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Theme.textMuted)
                Spacer(minLength: 4)
                Text(chip)
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(chipColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(chipBg))
                if showChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.textFaint)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText())
                if !unit.isEmpty && value != "—" {
                    Text(unit)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                }
            }

            Text(sub)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
        }
        .editorialCard(padding: 15)
    }

    private var batteryCard: some View {
        let level = store.ring?.battery?.level
        let onCharger = store.ring?.advFlags?.onCharger ?? false

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("BATTERY")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Theme.textMuted)
                Spacer()
                Text(onCharger ? "Charging" : "On Finger")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(onCharger ? Theme.emerald : Theme.textMuted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(onCharger ? Theme.emeraldSoft : Theme.surfaceSubtle))
            }

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(level.map { "\($0)" } ?? "—")
                    .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText())
                if level != nil {
                    Text("%")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(red: 0.89, green: 0.91, blue: 0.94))
                    Capsule().fill(Theme.emerald)
                        .frame(width: geo.size.width * CGFloat(level ?? 0) / 100.0)
                        .animation(Theme.spring, value: level)
                }
            }
            .frame(height: 5)
        }
        .editorialCard(padding: 15)
    }

    // MARK: - Journal & Agent Tags Timeline

    private var journalCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Journal & Tags")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Button {
                    journalDraft = JournalDraft(day: store.selectedDateKey, existing: nil)
                } label: {
                    Label("Add tag", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                }
            }
            if store.tags.isEmpty {
                Text("Log a late meal, a ski day or a change in routine. See how sleep compares in Trends.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(store.tags.enumerated()), id: \.element.id) { idx, tag in
                    if idx > 0 {
                        Divider()
                            .overlay(Theme.border)
                            .padding(.vertical, 10)
                    }

                    Button {
                        journalDraft = JournalDraft(day: store.selectedDateKey, existing: tag)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text(tag.date.formatted(date: .omitted, time: .shortened))
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.textMuted)
                                .frame(width: 56, alignment: .leading)
                                .padding(.top, 2)

                            Circle()
                                .fill(tagAccentColor(for: tag.category))
                                .frame(width: 8, height: 8)
                                .padding(.top, 5)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .center, spacing: 6) {
                                    Text(tag.label)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    Spacer(minLength: 4)
                                    Text(tag.category)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(tagAccentColor(for: tag.category))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(tagAccentSoftColor(for: tag.category)))
                                }

                                if let notes = tag.notes, !notes.isEmpty {
                                    Text(notes)
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.textMuted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edit journal tag")
                }
            }
        }
        .editorialCard()
    }

    private func tagAccentColor(for category: String) -> Color {
        switch category.lowercased() {
        case "workout": return Theme.amber
        case "nutrition": return Theme.emerald
        case "recovery": return Theme.blue
        case "stress": return Theme.rose
        default: return Theme.textMuted
        }
    }

    private func tagAccentSoftColor(for category: String) -> Color {
        switch category.lowercased() {
        case "workout": return Theme.amberSoft
        case "nutrition": return Theme.emeraldSoft
        case "recovery": return Theme.blueSoft
        case "stress": return Theme.roseSoft
        default: return Theme.surfaceSubtle
        }
    }

    // MARK: - Helpers

    private var statusDotColor: Color {
        switch store.bleStatus {
        case .synced: return Theme.emerald
        case .scanning, .connecting, .authenticating, .syncing: return Theme.blue
        case .error: return Theme.amber
        case .idle: return store.ring?.lastSyncAt != nil ? Theme.emerald : Theme.textFaint
        }
    }

    private var statusSubtitle: String {
        if store.backgroundSyncing { return "Finishing background sync…" }
        if store.uploading { return "Uploading ring data…" }
        switch store.bleStatus {
        case .scanning, .connecting, .authenticating:
            return "Connecting…"
        case .syncing(let n):
            return n > 0 ? "Syncing · \(n) events" : "Syncing…"
        case .synced(_, let n):
            return n > 0 ? "Read · \(n) records" : "Ring checked"
        case .error:
            return "Bluetooth sync failed"
        case .idle:
            guard let ms = store.ring?.lastSyncAt else { return "Ready" }
            let time = Date(timeIntervalSince1970: ms / 1000)
            return "Cloud · " + time.formatted(.relative(presentation: .numeric))
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.amber)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Button {
                store.send(.dismissError)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.amberSoft)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.amber.opacity(0.3)))
        )
    }

    private var calendarSheet: some View {
        NavigationStack {
            DatePicker(
                "Select Date",
                selection: Binding(
                    get: { store.selectedDate },
                    set: { store.send(.selectDate($0)) }
                ),
                in: ...Date(),
                displayedComponents: .date
            )
            .datePickerStyle(.graphical)
            .tint(Theme.emerald)
            .padding()
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { store.send(.setCalendarPresented(false)) }
                }
            }
        }
    }
}
