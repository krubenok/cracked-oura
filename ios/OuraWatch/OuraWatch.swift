import SwiftUI
import WatchConnectivity
import WidgetKit

final class WatchReceiver: NSObject, WCSessionDelegate, ObservableObject {
    @Published var day = WristSummary.load()
    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }
    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        receive(session.receivedApplicationContext)
    }
    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { receive(context) }
    private func receive(_ context: [String: Any]) {
        guard let data = context["day"] as? Data, let value = try? JSONDecoder().decode(WristSummary.self, from: data) else { return }
        WristSummary.store(data)
        WidgetCenter.shared.reloadAllTimelines()
        DispatchQueue.main.async { self.day = value }
    }
}

@main
struct OuraWatch: App {
    @StateObject private var receiver = WatchReceiver()
    var body: some Scene {
        WindowGroup {
            ScrollView {
                if let day = receiver.day {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(day.date).font(.caption).foregroundStyle(.secondary)
                        LabeledContent("Readiness", value: day.readiness.map(String.init) ?? "—").foregroundStyle(.mint)
                        LabeledContent("Sleep", value: day.sleep.map(String.init) ?? "—").foregroundStyle(.cyan)
                        LabeledContent("Steps", value: day.steps.formatted())
                        if let bpm = day.pulse { LabeledContent("Last pulse", value: "\(bpm) bpm") }
                        if let battery = day.battery { LabeledContent("Ring", value: "\(battery)%") }
                        if let date = day.synced { Text("Synced \(date, style: .relative) ago").font(.caption2) }
                    }.privacySensitive()
                } else { Text("Sync Oura Local on your iPhone to see your day.") }
            }
        }
    }
}
