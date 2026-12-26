import SwiftUI

struct JournalDraft: Identifiable {
    let id = UUID()
    let day: String
    let existing: UserTag?
}

private struct JournalRequest: Encodable {
    let dayKey, label, category, notes: String
    let eventTimeMs, tzOffsetMin: Int
    let requestId: UUID
}

struct JournalEditor: View {
    let base, token: String
    let draft: JournalDraft
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var label: String
    @State private var category: String
    @State private var notes: String
    @State private var when: Date
    @State private var saving = false
    @State private var confirmDelete = false
    @State private var failure: String?

    private let suggestions = [
        ("Caffeine", "nutrition"), ("Late meal", "nutrition"), ("Alcohol", "nutrition"),
        ("Skiing", "workout"), ("Strength training", "workout"), ("Sauna", "recovery"),
        ("Rest day", "recovery"), ("Travel", "general"), ("Stress", "stress")
    ]

    init(base: String, token: String, draft: JournalDraft, saved: @escaping () -> Void) {
        self.base = base
        self.token = token
        self.draft = draft
        self.saved = saved
        _label = State(initialValue: draft.existing?.label ?? "")
        _category = State(initialValue: draft.existing?.category ?? "general")
        _notes = State(initialValue: draft.existing?.notes ?? "")
        let day = DateFormatter.dayKey.date(from: draft.day) ?? Date()
        let value = draft.existing?.date ?? Date()
        let calendar = Calendar.current
        let time = calendar.dateComponents([.hour, .minute], from: value)
        let initial = calendar.isDate(day, inSameDayAs: value) ? value :
            calendar.date(bySettingHour: time.hour ?? 12, minute: time.minute ?? 0, second: 0, of: day) ?? day
        _when = State(initialValue: initial)
    }

    private var categories: [String] {
        let standard = ["general", "workout", "nutrition", "recovery", "stress"]
        guard let other = draft.existing?.category, !standard.contains(other) else { return standard }
        return standard + [other]
    }

    private var valid: Bool {
        !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && label.utf16.count <= 80 &&
        notes.utf16.count <= 2000 && DateFormatter.dayKey.string(from: when) == draft.day
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Tag name", text: $label)
                    if label.utf16.count > 80 {
                        Text("Choose a shorter tag, up to 80 characters.").foregroundStyle(.red)
                    }
                    Picker("Category", selection: $category) {
                        ForEach(categories, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    DatePicker(draft.day, selection: $when, displayedComponents: .hourAndMinute)
                }
                if draft.existing == nil {
                    Section("Quick tags") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 108))], alignment: .leading) {
                            ForEach(suggestions, id: \.0) { name, group in
                                Button(name) {
                                    label = name
                                    category = group
                                }
                                .buttonStyle(.bordered).font(.subheadline)
                            }
                        }
                    }
                }
                Section {
                    TextField("Anything to remember?", text: $notes, axis: .vertical).lineLimit(3...9)
                    if notes.utf16.count > 2000 {
                        Text("Shorten the note to 2,000 characters.").foregroundStyle(.red)
                    }
                } header: { Text("Notes") } footer: {
                    Text("Saved to the journal on your Worker. Tags are shared across rings on this account and stay out of Apple Health.")
                }
                if let failure { Text(failure).foregroundStyle(.red) }
                if draft.existing != nil {
                    Button("Delete tag", role: .destructive) { confirmDelete = true }
                        .confirmationDialog("Delete this journal entry?", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("Delete", role: .destructive) { submit(delete: true) }
                        }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .navigationTitle(draft.existing == nil ? "Add tag" : "Edit tag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() }
                    else { Button("Save") { submit(delete: false) }.disabled(!valid) }
                }
            }
        }
    }

    private func submit(delete: Bool) {
        guard !saving, delete ? draft.existing != nil : valid else { return }
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                let path = draft.existing.map { "tags/\($0.id)" } ?? "tags"
                var request = try WorkerRequest.make(base, token, path: path)
                request.timeoutInterval = 15
                request.httpMethod = delete ? "DELETE" : draft.existing == nil ? "POST" : "PUT"
                if !delete {
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONEncoder().encode(JournalRequest(
                        dayKey: draft.day, label: label, category: category, notes: notes,
                        eventTimeMs: Int((when.timeIntervalSince1970 * 1000).rounded()),
                        tzOffsetMin: -TimeZone.current.secondsFromGMT(for: when) / 60,
                        requestId: draft.id))
                }
                let (data, response) = try await URLSession.shared.data(for: request)
                try WorkerFailure.check(response, data)
                saved()
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}
