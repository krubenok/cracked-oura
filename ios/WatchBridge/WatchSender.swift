import WatchConnectivity

@MainActor
final class WatchSender: NSObject, WCSessionDelegate {
    static let shared = WatchSender()
    private var latest: Data?
    func publish(_ state: OuraStateResponse) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        let day = state.summary
        let sample = WristSummary(date: day.selectedDate, synced: state.ring.lastSyncAt.map { Date(timeIntervalSince1970: $0/1000) },
                                  battery: state.ring.battery?.level, readiness: day.readiness?.score,
                                  sleep: day.sleep?.score, pulse: day.heartRate?.latest, steps: day.totalSteps)
        latest = try? JSONEncoder().encode(sample)
        session.delegate = self
        if session.activationState == .notActivated { session.activate() }
        else { send() }
    }
    private func send() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled, let latest else { return }
        try? session.updateApplicationContext(["day":latest])
    }
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.send() }
    }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in self.send() } }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
