import SwiftUI

struct ActivityTagSheetView: View {
    let draft: ActivityTagDraft
    let isSaving: Bool
    let onSave: (ActivityUpsertRequest, Int?) -> Void
    let onDelete: ((Int) -> Void)?
    let onCancel: () -> Void

    @State private var selectedType: String
    @State private var title: String
    @State private var startDate: Date
    @State private var endDate: Date
    @State private var intensity: String
    @State private var notes: String

    private let intensities: [(id: String, label: String)] = [
        ("easy", "Easy"),
        ("moderate", "Moderate"),
        ("hard", "Hard"),
        ("all_out", "All Out"),
    ]

    private let typeColumns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
    ]

    init(
        draft: ActivityTagDraft,
        isSaving: Bool,
        onSave: @escaping (ActivityUpsertRequest, Int?) -> Void,
        onDelete: ((Int) -> Void)?,
        onCancel: @escaping () -> Void
    ) {
        self.draft = draft
        self.isSaving = isSaving
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
        _selectedType = State(initialValue: draft.activityType)
        _title = State(initialValue: draft.title)
        _startDate = State(initialValue: draft.startDate)
        _endDate = State(initialValue: draft.endDate)
        _intensity = State(initialValue: draft.intensity)
        _notes = State(initialValue: draft.notes)
    }

    private var durationMinutes: Int {
        Int((endDate.timeIntervalSince(startDate) / 60.0).rounded())
    }

    private var isValidTimeRange: Bool {
        endDate > startDate
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.canvas.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        if draft.isDetected {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .foregroundStyle(Theme.amber)
                                Text("Detected from your Oura Ring telemetry. Confirm or adjust the details below.")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.textMuted)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.amberSoft))
                        }

                        // Activity Type Grid
                        VStack(alignment: .leading, spacing: 10) {
                            sectionHeader("Activity Type")
                            LazyVGrid(columns: typeColumns, spacing: 8) {
                                ForEach(ActivityTypeOption.all) { opt in
                                    let isSel = selectedType == opt.type
                                    Button {
                                        let prevLabel = ActivityTypeOption.forType(selectedType).label
                                        selectedType = opt.type
                                        if title.trimmingCharacters(in: .whitespaces).isEmpty || title == prevLabel || title == draft.title && !draft.isDetected && draft.existingId == nil {
                                            title = opt.label
                                        }
                                        Task { await HapticsClient.liveValue.selectionTick() }
                                    } label: {
                                        VStack(spacing: 4) {
                                            Text(opt.emoji)
                                                .font(.system(size: 20))
                                            Text(opt.label)
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .foregroundStyle(isSel ? Theme.amber : Theme.textPrimary)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.85)
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .padding(.horizontal, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(isSel ? Theme.amberSoft : Theme.surface)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(isSel ? Theme.amber : Theme.border, lineWidth: isSel ? 1.5 : 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        // Title
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader("Title")
                            TextField("e.g. Strength Training, 5K Erg Row", text: $title)
                                .font(.system(size: 15, weight: .medium))
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
                        }

                        // Time Window
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                sectionHeader("Time Window")
                                Spacer()
                                if isValidTimeRange {
                                    let hrs = durationMinutes / 60
                                    let mins = durationMinutes % 60
                                    Text(hrs > 0 ? "\(hrs)h \(mins)m" : "\(durationMinutes) min")
                                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(Theme.amber)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Theme.amberSoft))
                                } else {
                                    Text("End must be after start")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Theme.rose)
                                }
                            }

                            VStack(spacing: 0) {
                                HStack {
                                    Text("Start")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(Theme.textPrimary)
                                    Spacer()
                                    DatePicker("", selection: $startDate, displayedComponents: .hourAndMinute)
                                        .labelsHidden()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)

                                Divider().overlay(Theme.border)

                                HStack {
                                    Text("End")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(Theme.textPrimary)
                                    Spacer()
                                    DatePicker("", selection: $endDate, displayedComponents: .hourAndMinute)
                                        .labelsHidden()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                            }
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
                        }

                        // Intensity
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader("Effort Intensity")
                            HStack(spacing: 8) {
                                ForEach(intensities, id: \.id) { item in
                                    let isSel = intensity == item.id
                                    Button {
                                        intensity = item.id
                                        Task { await HapticsClient.liveValue.selectionTick() }
                                    } label: {
                                        Text(item.label)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(isSel ? .white : Theme.textMuted)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 9)
                                            .background(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(isSel ? Theme.textPrimary : Theme.surface)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .stroke(isSel ? Theme.textPrimary : Theme.border, lineWidth: 1)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        // Notes
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader("Notes (Optional)")
                            TextField("Sets/reps, pace, conditions, how it felt…", text: $notes, axis: .vertical)
                                .lineLimit(2...4)
                                .font(.system(size: 14))
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
                        }

                        if let existingId = draft.existingId, let onDelete {
                            Button(role: .destructive) {
                                onDelete(existingId)
                            } label: {
                                HStack {
                                    Image(systemName: "trash")
                                    Text("Delete Activity")
                                }
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.rose)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.roseSoft))
                            }
                            .disabled(isSaving)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle(draft.existingId != nil ? "Edit Activity" : (draft.isDetected ? "Confirm Activity" : "Log Activity"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let fallback = ActivityTypeOption.forType(selectedType).label
                        let req = ActivityUpsertRequest(
                            dayKey: draft.dayKey,
                            startMs: startDate.timeIntervalSince1970 * 1000.0,
                            endMs: endDate.timeIntervalSince1970 * 1000.0,
                            activityType: selectedType,
                            title: trimmed.isEmpty ? fallback : trimmed,
                            intensity: intensity,
                            status: "confirmed",
                            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : notes.trimmingCharacters(in: .whitespacesAndNewlines),
                            source: "ios"
                        )
                        onSave(req, draft.existingId)
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Save").fontWeight(.semibold)
                        }
                    }
                    .disabled(!isValidTimeRange || isSaving)
                }
            }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .bold))
            .tracking(0.5)
            .foregroundStyle(Theme.textMuted)
    }
}
