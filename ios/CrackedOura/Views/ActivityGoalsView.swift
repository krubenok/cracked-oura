import SwiftUI

struct ActivityGoalCard: View {
    let summary: DaySummary
    let today: Bool
    @AppStorage private var data: Data
    @State private var editing = false
    @State private var draft = ActivityGoals.Goal()
    @State private var failure: String?

    init(summary: DaySummary, today: Bool, key: String) {
        self.summary = summary
        self.today = today
        _data = AppStorage(wrappedValue: Data(), key + ".goals")
    }

    var body: some View {
        let goal = ActivityGoals(data: data).goal(on: summary.selectedDate)
        if today || goal != nil {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(goal?.paused == true ? "Rest Mode" : "Activity goal",
                          systemImage: goal?.paused == true ? "leaf" : "target").font(.headline)
                    Spacer()
                    if today {
                        Button(goal == nil ? "Set goal" : "Edit") {
                            draft = goal ?? .init()
                            failure = nil
                            editing = true
                        }.font(.subheadline.weight(.semibold))
                    }
                }
                if let goal {
                    if goal.paused {
                        Text("Progress is paused. Your ring keeps recording activity and sleep.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else if summary.motionCount > 0 {
                        let value = goal.useSteps ? summary.totalSteps : summary.activeKcal
                        let ratio = Double(value) / Double(max(1, goal.target))
                        HStack(alignment: .firstTextBaseline) {
                            Text(value.formatted()).font(.title2.bold().monospacedDigit())
                            Text("of \(goal.target.formatted()) \(goal.unit)").font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(ratio, format: .percent.precision(.fractionLength(0))).font(.subheadline.bold())
                        }
                        ProgressView(value: min(max(0, ratio), 1)).tint(Theme.emerald)
                        if !today, summary.isPartialDay == true {
                            Text("Partial day · excluded from goal history").font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Waiting for movement readings.").font(.subheadline).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Choose steps or active calories. Rest Mode pauses your goal until you resume.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .editorialCard()
            .sheet(isPresented: $editing) { editor }
        }
    }

    private var editor: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Measure", selection: $draft.useSteps) {
                        Text("Steps").tag(true)
                        Text("Active calories").tag(false)
                    }
                    if draft.useSteps {
                        Stepper("\(draft.steps.formatted()) steps", value: $draft.steps, in: 500...50000, step: 500)
                    } else {
                        Stepper("\(draft.calories.formatted()) active kcal", value: $draft.calories, in: 25...2500, step: 25)
                    }
                }
                Section {
                    Toggle("Rest Mode", isOn: $draft.paused)
                } footer: {
                    Text("Changes apply from today on this phone. Rest days don’t count toward goal history. Tracking, scores and Apple Health syncing continue.")
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("Daily activity goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var history = ActivityGoals(data: data)
                        history.set(draft, from: DateFormatter.dayKey.string(from: Date()))
                        do {
                            data = try JSONEncoder().encode(history)
                            editing = false
                        } catch { failure = "Couldn’t save this goal." }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct HabitReport: View {
    let keys: [String]
    let history: [String: TrendDay]
    @AppStorage private var data: Data

    init(keys: [String], history: [String: TrendDay], scope: String) {
        self.keys = keys
        self.history = history
        _data = AppStorage(wrappedValue: Data(), scope + ".goals")
    }

    var body: some View {
        let results = TagComparison.results(keys: keys, history: history)
        let goals = ActivityGoals(data: data).performance(keys: Array(keys.dropLast()), history: history)
        VStack(alignment: .leading, spacing: 12) {
            if !data.isEmpty {
                Label("Activity goals", systemImage: "target").font(.headline)
                LabeledContent("Goal reached", value: "\(goals.reached) of \(goals.checked) days")
                Text("\(goals.rest) rest days. Only completed days with enough ring coverage and a saved goal count.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
            }
            Label("Tags and sleep", systemImage: "tag").font(.headline)
            if results.isEmpty {
                Text("Compare the next night’s sleep after at least three days with a tag and three without it. Add tags in Journal or load more days above.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(results) { result in
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent(result.id.capitalized,
                            value: String(format: "%+d min", result.difference)).font(.subheadline.bold())
                        Text("\(result.minutes) min after \(result.tagged) tagged days · \(result.reference) min after \(result.other) days without this tag")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Average sleep on the following night. A missing tag may mean the day wasn’t logged. These comparisons can’t establish cause.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding().frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}
