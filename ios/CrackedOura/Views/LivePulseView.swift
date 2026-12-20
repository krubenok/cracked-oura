import CoreBluetooth
import SwiftUI

struct LivePulseView: View {
    let tag: String
    @StateObject private var monitor = PulseMonitor()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 18) {
            Text("Live heart rate").font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
                Text(monitor.bpm.map(String.init) ?? "—")
                    .font(.system(size: 56, weight: .semibold, design: .rounded))
                    .monospacedDigit().contentTransition(.numericText())
                Text("BPM").foregroundStyle(.secondary)
            }
            Text(monitor.message).multilineTextAlignment(.center)
            if monitor.count > 0 {
                Text("\(monitor.count) readings · \(monitor.low)–\(monitor.high) BPM")
                    .font(.subheadline.monospacedDigit())
            }
            Text("Two-minute check. Readings stay on this screen and aren’t saved.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                if monitor.finished {
                    Button("Try again") { monitor.start(tag) }.buttonStyle(.bordered)
                }
                Button("Done") { monitor.stop(); dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .onAppear { monitor.start(tag) }
        .onDisappear { monitor.stop() }
        .onChange(of: phase) { _, value in
            if value == .background { monitor.stop(); dismiss() }
        }
    }
}

// Main-queue delegates only. Never scan for or subscribe to a nearby stranger's device.
private final class PulseMonitor: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published private(set) var bpm: Int?
    @Published private(set) var message = ""
    @Published private(set) var finished = false
    private(set) var count = 0
    private(set) var low = 0
    private(set) var high = 0
    private let service = CBUUID(string: "180D")
    private let measurement = CBUUID(string: "2A37")
    private var central: CBCentralManager?
    private var ring: CBPeripheral?
    private var id: UUID?
    private var deadline: DispatchWorkItem?
    private var stale: DispatchWorkItem?

    func start(_ tag: String) {
        stop()
        count = 0
        guard let saved = UserDefaults.standard.string(forKey: "pairedPeripheral." + tag.lowercased()),
              let savedID = UUID(uuidString: saved) else {
            message = "Sync this ring directly on your phone first."
            return
        }
        id = savedID
        finished = false
        message = "Connecting to your ring…"
        central = CBCentralManager(delegate: self, queue: .main)
        limit(25, "Couldn’t start. Bring the ring close and try again.")
    }

    func stop(_ text: String = "") {
        deadline?.cancel()
        stale?.cancel()
        if let ring {
            ring.delegate = nil
            central?.cancelPeripheralConnection(ring)
        }
        central?.delegate = nil
        central = nil
        ring = nil
        bpm = nil
        message = text
        finished = true
    }

    private func limit(_ seconds: Int, _ text: String) {
        deadline?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stop(self.count > 0 ? "Check complete" : text)
        }
        deadline = task
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds), execute: task)
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard manager === central, manager.state != .unknown, manager.state != .resetting else { return }
        guard manager.state == .poweredOn else { stop("Check Bluetooth power and permission."); return }
        guard ring == nil, let id, let known = manager.retrievePeripherals(withIdentifiers: [id]).first else {
            if ring == nil { stop("Refresh your ring sync first.") }
            return
        }
        ring = known
        known.delegate = self
        manager.connect(known)
    }

    func centralManager(_ manager: CBCentralManager, didConnect p: CBPeripheral) {
        guard manager === central, p === ring else { return }
        p.discoverServices([service])
    }

    func centralManager(_ manager: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        if manager === central { stop("Couldn’t connect to the ring.") }
    }

    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        if manager === central { stop("Ring disconnected.") }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === ring else { return }
        guard error == nil, let found = p.services?.first(where: { $0.uuid == service }) else {
            stop("Heart rate service unavailable.")
            return
        }
        p.discoverCharacteristics([measurement], for: found)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard p === ring else { return }
        guard error == nil, let ch = s.characteristics?.first(where: { $0.uuid == measurement && $0.properties.contains(.notify) }) else {
            stop("Heart rate notifications unavailable.")
            return
        }
        p.setNotifyValue(true, for: ch)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        guard p === ring, ch.uuid == measurement else { return }
        guard error == nil, ch.isNotifying else { stop("Couldn’t start readings."); return }
        message = "Keep your hand still while the ring finds your pulse."
        limit(120, "No readings with confirmed contact. Check the fit and try again.")
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard p === ring, ch.uuid == measurement else { return }
        guard error == nil, let data = ch.value, let reading = ContactPulse(data) else {
            bpm = nil
            message = "Waiting for a valid reading…"
            return
        }
        stale?.cancel()
        guard case let .bpm(value) = reading else {
            bpm = nil
            message = "Waiting for skin contact. Check the fit and hold still."
            return
        }
        count += 1
        low = count == 1 ? value : min(low, value)
        high = max(count == 1 ? value : high, value)
        bpm = value
        message = "Receiving live readings"
        let task = DispatchWorkItem { [weak self] in
            self?.bpm = nil
            self?.message = "Waiting for a fresh reading…"
        }
        stale = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: task)
    }
}
