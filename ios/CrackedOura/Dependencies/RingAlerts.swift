import SwiftUI
import UserNotifications

enum SyncLog {
    private static let lock = NSLock()
    static func record(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        let store = UserDefaults.standard
        let line = Date().formatted(date: .abbreviated, time: .shortened) + " · " + text
        let previous = store.stringArray(forKey: "syncHistory") ?? []
        store.set([line] + previous.prefix(39), forKey: "syncHistory")
    }
}

enum RingAlerts {
    static let ids = ["ring.stale", "ring.low", "ring.bed"]
    static func refresh(_ state: OuraStateResponse) async {
        let prefs = UserDefaults.standard
        guard prefs.bool(forKey: "ringAlerts") else { return }
        let center = UNUserNotificationCenter.current()
        let now = Date()
        func schedule(_ id: String, _ message: String, _ date: Date) async {
            let content = UNMutableNotificationContent()
            content.title = "Oura Local"
            content.body = message
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(2, date.timeIntervalSinceNow), repeats: false)
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
        if let stamp = state.ring.lastSyncAt, prefs.double(forKey: "lastStaleAlert") != stamp {
            await schedule(ids[0], "No ring sync for six hours. Open Oura Local near your ring.",
                           Date(timeIntervalSince1970: stamp / 1000 + 21600))
            prefs.set(stamp, forKey: "lastStaleAlert")
        }
        guard let level = state.ring.battery?.level, state.ring.advFlags?.onCharger != true, level < 40 else {
            center.removePendingNotificationRequests(withIdentifiers: [ids[1], ids[2]])
            prefs.removeObject(forKey: "lowAlertSent")
            return
        }
        if level <= 20 && !prefs.bool(forKey: "lowAlertSent") {
            await schedule(ids[1], "Your ring battery is low. Charge it when convenient.", now)
            prefs.set(true, forKey: "lowAlertSent")
        }
        let wake = prefs.object(forKey: "targetWakeMinute") as? Int ?? 420
        let goal = prefs.object(forKey: "sleepGoalMinutes") as? Int ?? 480
        let minute = SleepTiming.bedtime(wake: wake, goal: goal, latency: 60)
        if let next = Calendar.current.nextDate(after: now, matching: DateComponents(hour: minute/60, minute: minute%60),
                                                matchingPolicy: .nextTime) {
            await schedule(ids[2], "Check your ring charge before bed.", next)
        }
    }
}

struct SyncSettings: View {
    @AppStorage("ringAlerts") private var enabled = false
    @AppStorage("ringReconnect") private var reconnect = true
    @State private var denied = false
    @State private var count: Int?
    @State private var log: [String] = []
    var body: some View {
        Toggle("Retry when ring returns", isOn: $reconnect)
        Toggle("Sync and charging reminders", isOn: Binding(get: { enabled }, set: { value in
            let center = UNUserNotificationCenter.current()
            if !value {
                enabled = false
                center.removePendingNotificationRequests(withIdentifiers: RingAlerts.ids)
                UserDefaults.standard.removeObject(forKey: "lastStaleAlert")
                UserDefaults.standard.removeObject(forKey: "lowAlertSent")
                return
            }
            Task {
                enabled = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
                denied = !enabled
                if enabled, let data = try? await SyncOutbox.shared.snapshot(DeviceSettings.workerURL,
                      DeviceSettings.syncToken, ExportScope.current.ring),
                   let state = try? JSONDecoder().decode(OuraStateResponse.self, from: data) {
                    await RingAlerts.refresh(state)
                }
            }
        }))
        Text(denied ? "Allow notifications in iPhone Settings." :
             "Reminders after six hours without sync, at 20% battery, and before bed if below 40%.")
            .font(.footnote).foregroundStyle(.secondary)
        LabeledContent("Queued records", value: count.map(String.init) ?? "Checking")
        NavigationLink("Recent syncs") {
            List(log.indices, id: \.self) { Text(log[$0]).font(.footnote) }.navigationTitle("Recent syncs")
        }.task {
            log = UserDefaults.standard.stringArray(forKey: "syncHistory") ?? []
            let base = DeviceSettings.workerURL, token = DeviceSettings.syncToken, ring = ExportScope.current.ring
            count = try? await SyncOutbox.shared.pendingCount(base, token, ring)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                if let sending = await SyncOutbox.shared.sendingCount(base, token, ring) {
                    count = sending
                } else if let updated = UserDefaults.standard.stringArray(forKey: "syncHistory"), log != updated {
                    log = updated
                    count = try? await SyncOutbox.shared.pendingCount(base, token, ring)
                }
            }
        }
    }
}
