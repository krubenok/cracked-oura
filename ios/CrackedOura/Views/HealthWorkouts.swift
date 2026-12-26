import HealthKit
import SwiftUI

struct HealthSettings: View {
    @AppStorage("healthWorkouts") private var enabled = false
    @State private var requesting = false
    @State private var failed = false

    var body: some View {
        if HKHealthStore.isHealthDataAvailable() {
            Section("Apple Health") {
                Toggle("Show workouts", isOn: Binding(get: { enabled }, set: { value in
                    failed = false
                    guard value else { enabled = false; return }
                    requesting = true
                    Task {
                        defer { requesting = false }
                        do {
                            try await HKHealthStore().requestAuthorization(toShare: [], read: [HKObjectType.workoutType()])
                            enabled = true
                        } catch { failed = true }
                    }
                }))
                .disabled(requesting)
                if failed { Text("Couldn’t request Health access. Try again.").foregroundStyle(.red) }
                Text("Workouts stay on this iPhone and don’t affect ring totals. Manage read access in Health.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct HealthWorkouts: View {
    let date: Date
    let summary: DaySummary
    @Environment(\.scenePhase) private var phase
    @State private var workouts: [HKWorkout] = []
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Apple Health", systemImage: "heart.fill").foregroundStyle(.pink).font(.headline)
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            ForEach(workouts, id: \.uuid) { workout in
                HStack {
                    VStack(alignment: .leading) {
                        Text(title(workout.workoutActivityType)).font(.subheadline.bold())
                        Text(workout.startDate, style: .time)
                        if overlapsRing(workout) {
                            Text("Overlaps ring activity").foregroundStyle(Theme.emerald)
                        }
                    }
                    Spacer()
                    Text(Duration.seconds(workout.duration).formatted(.time(pattern: .hourMinuteSecond)))
                        .monospacedDigit()
                }.font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding().background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
        .task(id: phase) {
            guard phase == .active, let day = Calendar.current.dateInterval(of: .day, for: date) else { return }
            workouts = []
            message = "Checking workouts…"
            let predicate = HKQuery.predicateForSamples(withStart: day.start, end: day.end, options: .strictStartDate)
            let query = HKSampleQueryDescriptor(predicates: [.workout(predicate)],
                                                sortDescriptors: [SortDescriptor(\.startDate)])
            do {
                let result = try await query.result(for: HKHealthStore())
                guard !Task.isCancelled else { return }
                workouts = result
                message = result.isEmpty ? "No workouts visible. Check workout read access in Health if you expected one." : nil
            } catch {
                if !Task.isCancelled { message = "Couldn’t read workouts. Unlock your phone and try again." }
            }
        }
    }

    private func overlapsRing(_ workout: HKWorkout) -> Bool {
        guard summary.selectedDate == DateFormatter.dayKey.string(from: date) else { return false }
        return summary.activities?.contains { $0.startDate < workout.endDate && $0.endDate > workout.startDate } == true
            || summary.detectedActivities?.contains { $0.startDate < workout.endDate && $0.endDate > workout.startDate } == true
    }

    private func title(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .downhillSkiing: "Downhill skiing"
        case .crossCountrySkiing: "Cross-country skiing"
        case .snowboarding: "Snowboarding"
        case .cycling: "Cycling"
        case .running: "Running"
        case .walking: "Walking"
        case .hiking: "Hiking"
        case .traditionalStrengthTraining, .functionalStrengthTraining: "Strength training"
        case .swimming: "Swimming"
        case .yoga: "Yoga"
        case .highIntensityIntervalTraining: "HIIT"
        default: "Workout"
        }
    }
}
