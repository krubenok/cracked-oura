import CryptoKit
import HealthKit
import SwiftUI

extension ExportMetric {
    var sampleType: HKSampleType {
        switch self {
        case .pulse: HKQuantityType(.heartRate)
        case .steps: HKQuantityType(.stepCount)
        case .sleep: HKCategoryType(.sleepAnalysis)
        }
    }

    func sample(_ entry: HealthEntry) -> HKSample {
        // First write wins. A later imperfect estimate must never overwrite
        // a previously exported sample just because it was fetched again.
        let metadata: [String: Any] = [HKMetadataKeySyncIdentifier: entry.id, HKMetadataKeySyncVersion: 1]
        if self == .sleep {
            let stage: HKCategoryValueSleepAnalysis
            switch entry.stage {
            case "deep": stage = .asleepDeep
            case "light": stage = .asleepCore
            case "rem": stage = .asleepREM
            default: stage = .awake
            }
            return HKCategorySample(type: HKCategoryType(.sleepAnalysis), value: stage.rawValue,
                                    start: entry.start, end: entry.end, metadata: metadata)
        }
        let type = HKQuantityType(self == .pulse ? .heartRate : .stepCount)
        let unit: HKUnit = self == .pulse ? .count().unitDivided(by: .minute()) : .count()
        return HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: Double(entry.value)),
                                start: entry.start, end: entry.end, metadata: metadata)
    }
}

struct ExportScope: Equatable, Sendable {
    let key: String
    let ring: String

    init(_ base: String, _ token: String, _ ring: String) {
        self.ring = ring.lowercased()
        let identity = [base, token, self.ring].joined(separator: "\u{0}")
        key = "health." + Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
    }

    static var current: Self {
        Self(DeviceSettings.workerURL, DeviceSettings.syncToken,
             "0x" + (UserDefaults.standard.string(forKey: "oura_ring_tag") ?? LocalConfig.lockedRingTag))
    }

    func enabled(_ metric: ExportMetric) -> Bool {
        UserDefaults.standard.bool(forKey: key + metric.rawValue)
    }

    var active: Bool { ExportMetric.allCases.contains(where: enabled) }

    var stepDelay: Int {
        let saved = UserDefaults.standard.object(forKey: key + "stepDelay") as? Int
        return saved.flatMap { [0, 2, 6].contains($0) ? $0 : nil } ?? 2
    }
}

actor HealthExport {
    static let shared = HealthExport()
    private let store = HKHealthStore()
    // Actor methods re-enter during HealthKit queries. Serialize the entire
    // read/check/save transaction, including manual and scheduled requests.
    private var running = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if !running { running = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { running = false }
        else { waiters.removeFirst().resume() }
    }

    private var backfilling = false

    func catchUp(_ state: OuraStateResponse, scope: ExportScope) async {
        guard scope.active, scope == .current, !backfilling,
              await MainActor.run(body: { UIApplication.shared.isProtectedDataAvailable && UIApplication.shared.applicationState == .active })
        else { return }
        backfilling = true
        defer { backfilling = false }
        let defaults = UserDefaults.standard
        let types = ExportMetric.allCases.filter(scope.enabled).map(\.rawValue).joined()
        let marker = scope.key + "checked.v2." + types + ".\(scope.stepDelay)"
        // Counts change when an interrupted sync fills a hole. Revisit the
        // following morning too, since sleep spans the date boundary.
        let revisions = marker + ".counts"
        var counts = defaults.dictionary(forKey: revisions) as? [String: String] ?? [:]
        let calendarDays = TrendDay.window(ending: Date(), days: 8)
        var checked = (defaults.dictionary(forKey: marker) as? [String: Double] ?? [:]).filter { calendarDays.contains($0.key) }
        counts = counts.filter { calendarDays.contains($0.key) }
        for key in calendarDays.dropLast().reversed() where state.summary.availableDates.contains(key) {
            guard !Task.isCancelled, scope.active, scope == .current,
                  await MainActor.run(body: { UIApplication.shared.applicationState == .active }) else { return }
            let previous = DateFormatter.dayKey.date(from: key).flatMap { Calendar.current.date(byAdding: .day, value: -1, to: $0) }
            let prior = previous.flatMap { state.recentCounts?[DateFormatter.dayKey.string(from: $0)] }
            let revision = "\(prior ?? 0)-\(state.recentCounts?[key] ?? 0)"
            if counts[key] == revision, Date().timeIntervalSince1970 - (checked[key] ?? 0) < 86400 { continue }
            do {
                let result = try await CloudflareAPIClient.exportState(key)
                guard result.summary.selectedDate == key, result.ring.id?.lowercased() == scope.ring,
                      scope == .current else { return }
                let day = TrendDay(result)
                _ = try? await SyncOutbox.shared.trends(DeviceSettings.workerURL, DeviceSettings.syncToken, scope.ring, adding: day)
                if await save(result, scope: scope) {
                    checked[key] = Date().timeIntervalSince1970
                    counts[key] = revision
                    defaults.set(counts, forKey: revisions)
                    defaults.set(checked, forKey: marker)
                }
            } catch {
                SyncLog.record("History retry pending for " + key)
                return
            }
        }
    }

    @discardableResult
    func save(_ state: OuraStateResponse, scope: ExportScope) async -> Bool {
        await acquire()
        defer { release() }
        guard scope.active, scope == .current, HKHealthStore.isHealthDataAvailable(),
              state.ring.id?.lowercased() == scope.ring,
              let date = DateFormatter.dayKey.date(from: state.summary.selectedDate),
              let day = Calendar.current.dateInterval(of: .day, for: date) else { return false }
        let summary = state.summary
        var notes: [String] = []
        var complete = true
        var deferred = false
        for metric in ExportMetric.allCases where scope.enabled(metric) {
            guard !Task.isCancelled, scope == .current else { return false }
            let type = metric.sampleType
            guard store.authorizationStatus(for: type) == .sharingAuthorized else {
                complete = false
                notes.append("\(metric.title) needs write access")
                continue
            }
            let entries: [HealthEntry]
            if metric == .sleep {
                guard let night = summary.sleep, let bed = night.bedtimeDate, let wake = night.wakeDate,
                      wake >= day.start, wake < day.end else {
                    notes.append("No sleep interval")
                    continue
                }
                if Date().timeIntervalSince(wake) < 7200 { complete = false }
                entries = HealthEntry.sleep(night.hypnogram ?? [], bed: bed, wake: wake, now: Date(), ring: scope.ring)
            } else {
                guard let data = summary.health else {
                    complete = false
                    notes.append("\(metric.title) needs updated Worker")
                    continue
                }
                entries = HealthEntry.readings(metric == .pulse ? data.pulse : data.steps, metric: metric,
                                               ring: scope.ring, day: day, now: Date())
            }
            guard let first = entries.first, let last = entries.last else {
                notes.append("\(metric.title) pending or unavailable")
                continue
            }
            do {
                let predicate = HKQuery.predicateForSamples(withStart: first.start.addingTimeInterval(-151),
                                                           end: last.end.addingTimeInterval(151))
                let query = HKSampleQueryDescriptor(predicates: [.sample(type: type, predicate: predicate)],
                                                    sortDescriptors: [])
                let existing = try await query.result(for: store)
                let knownIDs = Set(existing.compactMap { $0.metadata?[HKMetadataKeySyncIdentifier] as? String })
                let intervals = existing.map { DateInterval(start: $0.startDate, end: $0.endDate) }
                let uncovered = HealthEntry.uncovered(entries, metric: metric, existing: intervals)
                    .filter { !knownIDs.contains($0.id) }
                let delay = metric == .steps ? TimeInterval(scope.stepDelay * 3600) : 0
                let pending = HealthEntry.ready(uncovered, now: Date(), delay: delay)
                let held = uncovered.count - pending.count
                if held > 0 { complete = false }
                guard !Task.isCancelled, scope == .current, scope.enabled(metric) else { return false }
                if !pending.isEmpty { try await store.save(pending.map(metric.sample)) }
                let after = pending.isEmpty ? existing : try await query.result(for: store)
                let ours = after.filter { $0.sourceRevision.source.bundleIdentifier == Bundle.main.bundleIdentifier }
                let other = after.filter { $0.sourceRevision.source.bundleIdentifier != Bundle.main.bundleIdentifier }
                let ids = ours.compactMap { $0.metadata?[HKMetadataKeySyncIdentifier] as? String }
                let saved = Set(ids)
                let missing = pending.filter { !saved.contains($0.id) }.count
                let repeats = ids.count - saved.count
                let external = other.map { DateInterval(start: $0.startDate, end: $0.endDate) }
                let own = ours.sorted { $0.startDate < $1.startDate }.map {
                    HealthEntry(id: $0.uuid.uuidString, start: $0.startDate, end: $0.endDate, value: 0, stage: nil)
                }
                let conflicts = own.count - HealthEntry.uncovered(own, metric: metric, existing: external).count
                let selfOverlap = zip(own, own.dropFirst()).filter { a, b in
                    metric == .pulse ? a.start == b.start : a.end > b.start
                }.count
                if missing + repeats + selfOverlap > 0 { complete = false }
                let sources = Set(other.map { $0.sourceRevision.source.name }).sorted().joined(separator: ", ")
                var line = "\(metric.title) · \(pending.count - missing) new, \(held) waiting, \(entries.count - uncovered.count) skipped, \(ids.count) verified, \(repeats) duplicate IDs, \(selfOverlap) internal overlaps, \(conflicts) external conflicts, \(missing) unverified"
                if !sources.isEmpty { line += " · Other sources: " + sources }
                notes.append(line)
            } catch {
                complete = false
                deferred = true
                // Never write after a failed overlap query, including while locked.
                notes.append("\(metric.title) deferred. Unlock and retry.")
            }
        }
        let stamp = Date().formatted(date: .abbreviated, time: .shortened)
        let report = ([stamp + " · " + summary.selectedDate] + notes).joined(separator: "\n")
        let defaults = UserDefaults.standard
        if summary.selectedDate == state.today {
            defaults.set(report, forKey: scope.key + "status")
            defaults.set(deferred, forKey: scope.key + "retry")
        }
        let historyKey = scope.key + "audit"
        var history = defaults.stringArray(forKey: historyKey) ?? []
        history.insert(report, at: 0)
        defaults.set(Array(history.prefix(30)), forKey: historyKey)
        #if DEBUG
        // Only transfer counts for local device validation. Exclude source names and values.
        let audit = history.prefix(12).map { text in
            text.components(separatedBy: "\n").map { $0.components(separatedBy: " · Other sources:").first ?? "" }.joined(separator: "\n")
        }.joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("health-check.txt")
        try? Data(audit.utf8).write(to: url, options: [.atomic, .completeFileProtection])
        #endif
        return complete
    }
}

struct HealthExportSettings: View {
    let date: String
    let scope: ExportScope
    @State private var selected: Set<ExportMetric>
    @State private var busy = false
    @State private var error: String?
    @AppStorage private var status: String
    @AppStorage private var delay: Int

    init(date: String) {
        self.date = date
        let current = ExportScope.current
        scope = current
        _selected = State(initialValue: Set(ExportMetric.allCases.filter(current.enabled)))
        _status = AppStorage(wrappedValue: "", current.key + "status")
        _delay = AppStorage(wrappedValue: 2, current.key + "stepDelay")
    }

    var body: some View {
        if HKHealthStore.isHealthDataAvailable() {
            Section("Write ring data to Apple Health") {
                Text("Allow both read and write for each type. Hidden records and data added later by another app can overlap. Use one exporter per type.")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(ExportMetric.allCases, id: \.self) { metric in
                    Toggle(metric.title, isOn: Binding(get: { selected.contains(metric) }, set: { value in
                        error = nil
                        if !value {
                            selected.remove(metric)
                            UserDefaults.standard.removeObject(forKey: scope.key + metric.rawValue)
                            return
                        }
                        busy = true
                        Task {
                            defer { busy = false }
                            let store = HKHealthStore()
                            do {
                                try await store.requestAuthorization(toShare: [metric.sampleType], read: [metric.sampleType])
                                guard store.authorizationStatus(for: metric.sampleType) == .sharingAuthorized else {
                                    error = "Enable write access in Health."
                                    return
                                }
                                selected.insert(metric)
                                UserDefaults.standard.set(true, forKey: scope.key + metric.rawValue)
                            } catch { self.error = "Couldn’t request Health access." }
                        }
                    }))
                }
                if selected.contains(.steps) {
                    Picker("Wait before writing steps", selection: $delay) {
                        Text("Immediately").tag(0)
                        Text("2 hours").tag(2)
                        Text("6 hours").tag(6)
                    }
                    Text("Waiting gives other devices time to sync. On the next refresh the ring fills only the time intervals that still have no visible steps.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text("These switches take effect immediately. Today exports on refresh. The previous seven days are checked automatically while unlocked. Sleep waits two hours after waking. Turning off exports leaves existing records in Health.")
                    .font(.footnote).foregroundStyle(.secondary)
                if !selected.isEmpty {
                    Button("Export \(date) now") {
                        busy = true
                        error = nil
                        Task {
                            defer { busy = false }
                            do {
                                let response = try await CloudflareAPIClient.exportState(date)
                                guard response.summary.selectedDate == date, response.ring.id?.lowercased() == scope.ring else {
                                    error = "Ring or date mismatch. Check saved settings."
                                    return
                                }
                                await HealthExport.shared.save(response, scope: scope)
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
                NavigationLink("Export history and overlap checks") {
                    let reports = UserDefaults.standard.stringArray(forKey: scope.key + "audit") ?? []
                    List(reports.indices, id: \.self) { index in
                        Text(reports[index]).font(.footnote)
                    }.navigationTitle("Health checks")
                }
                if selected.contains(.steps) || !status.isEmpty {
                    NavigationLink("Review step overlaps") { StepOverlapView(scope: scope) }
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
                if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
            }.disabled(busy)
        }
    }
}

extension HealthExport {
    // On-demand and local to this device. Never persist or send other
    // sources' names, samples or overlap windows to the Worker.
    func stepReview(scope: ExportScope) async throws -> (Int, [StepConflict]) {
        let calendar = Calendar.current
        let now = Date()
        guard let start = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)),
              scope == .current else { throw CancellationError() }
        let range = HKQuery.predicateForSamples(withStart: start, end: now)
        let query = HKSampleQueryDescriptor(predicates: [.quantitySample(type: HKQuantityType(.stepCount), predicate: range)],
                                            sortDescriptors: [])
        let samples = try await query.result(for: store)
        var own: [HealthEntry] = []
        var others: [StepConflict.External] = []
        for sample in samples {
            let source = sample.sourceRevision.source
            let syncID = sample.metadata?[HKMetadataKeySyncIdentifier] as? String
            if source.bundleIdentifier == Bundle.main.bundleIdentifier {
                guard syncID?.hasPrefix("oura.\(scope.ring).steps.") == true else { continue }
                own.append(HealthEntry(id: sample.uuid.uuidString, start: sample.startDate,
                                       end: sample.endDate, value: 0, stage: nil))
            } else {
                others.append(.init(start: sample.startDate, end: sample.endDate, source: source.name))
            }
        }
        return (own.count, StepConflict.review(own, others: others))
    }
}

private struct StepOverlapView: View {
    let scope: ExportScope
    @State private var checked: Int?
    @State private var conflicts: [StepConflict] = []
    @State private var failed = false
    @State private var busy = false

    var body: some View {
        List {
            Section("Today and the previous seven days") {
                if failed {
                    Label("Couldn’t read steps. Unlock the phone and check Apple Health access.", systemImage: "lock")
                } else if let checked {
                    LabeledContent("Ring intervals checked", value: checked.formatted())
                    LabeledContent("Also covered by another source", value: conflicts.count.formatted())
                    if checked == 0 {
                        Text("No step samples from this ring were visible.")
                    } else if conflicts.isEmpty {
                        Label("No overlaps found in visible records", systemImage: "checkmark.circle")
                            .foregroundStyle(Theme.emerald)
                    }
                }
                if busy { ProgressView() }
                Button("Check again") { Task { await check() } }.disabled(busy)
            }
            Section {
                Text("Overlapping times don’t prove steps were counted twice. Health prioritizes sources. Review Health → Steps → Data Sources & Access. A source with read access turned off won’t appear here.")
                Text("This check leaves all samples in place. Increasing the wait in Ring Settings can help if another device syncs late.")
            }.font(.footnote).foregroundStyle(.secondary)
            if !conflicts.isEmpty && !failed {
                Section("Overlapping intervals") {
                    ForEach(conflicts.reversed()) { conflict in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(conflict.sources.joined(separator: " · ")).font(.headline)
                            Text(conflict.start.formatted(date: .abbreviated, time: .standard) + " – " +
                                 conflict.end.formatted(date: .omitted, time: .standard))
                                .font(.caption.monospacedDigit())
                            Text(conflict.complete ? "Entire ring interval" : "\(Int(conflict.seconds.rounded())) seconds shared")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Step overlaps")
        .navigationBarTitleDisplayMode(.inline)
        .task { await check() }
        .refreshable { await check() }
    }

    private func check() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            (checked, conflicts) = try await HealthExport.shared.stepReview(scope: scope)
            failed = false
        } catch { failed = true }
    }
}
