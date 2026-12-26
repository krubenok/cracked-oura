import CommonCrypto
import ComposableArchitecture
import CoreBluetooth
import Foundation

public enum OuraBLEStatus: Equatable, Sendable {
    case idle
    case scanning
    case connecting
    case authenticating
    case syncing(drainedCount: Int)
    case synced(battery: Int?, drainedCount: Int)
    case error(String)
}

public struct OuraBLESyncResult: Equatable, Sendable {
    public let events: [IngestEventPayload]
    public let status: IngestStatusPayload
    public let maxRingTs: Int
    public let partial: Bool
}

public enum OuraBLEEvent: Equatable, Sendable {
    case statusChanged(OuraBLEStatus)
    case syncCompleted(OuraBLESyncResult)
}

@DependencyClient
public struct OuraBluetoothClient: Sendable {
    public var startSync: @Sendable (_ authKeyHex: String, _ ringTag: String, _ lastRingTs: Int) -> AsyncStream<OuraBLEEvent> = { _, _, _ in .finished }
    public var startBackgroundSync: @Sendable (_ authKeyHex: String, _ ringTag: String, _ lastRingTs: Int) -> AsyncStream<OuraBLEEvent> = { _, _, _ in .finished }
    public var stop: @Sendable () async -> Void
}

extension OuraBluetoothClient: DependencyKey {
    public static let liveValue: OuraBluetoothClient = {
        let controller = OuraBLEController()
        return OuraBluetoothClient(
            startSync: { authKeyHex, ringTag, lastRingTs in
                controller.startSync(authKeyHex: authKeyHex, ringTag: ringTag, lastRingTs: lastRingTs)
            },
            startBackgroundSync: { authKeyHex, ringTag, lastRingTs in
                controller.startSync(authKeyHex: authKeyHex, ringTag: ringTag, lastRingTs: lastRingTs, background: true)
            },
            stop: {
                controller.stop()
            }
        )
    }()

    public static let testValue = OuraBluetoothClient()
}

extension DependencyValues {
    public var ouraBluetooth: OuraBluetoothClient {
        get { self[OuraBluetoothClient.self] }
        set { self[OuraBluetoothClient.self] = newValue }
    }
}

// MARK: - CoreBluetooth Implementation

private final class OuraBLEController: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.fullsend.crackedoura.ble")
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?

    private let serviceUUID = CBUUID(string: "98ED0001-A541-11E4-B6A0-0002A5D5C51B")
    private let writeUUID = CBUUID(string: "98ED0002-A541-11E4-B6A0-0002A5D5C51B")
    private let notifyUUID = CBUUID(string: "98ED0003-A541-11E4-B6A0-0002A5D5C51B")

    private var continuation: AsyncStream<OuraBLEEvent>.Continuation?
    private var authKeyHex: String = ""
    private var targetTag: String = "59"
    private var batchStart = 0
    private var cursorRingTs: Int = 0
    private var lastProgress = ContinuousClock.now
    private var collectedRawEvents: [(tag: String, ringTs: Int, hex: String)] = []
    private var batteryLevel: Int?
    private var chargeState: Int?
    private var onCharger: Bool?
    private var isBackground = false
    private var peripheralKey: String { "pairedPeripheral." + targetTag }
    private var catchUpTimeout: DispatchWorkItem?
    private var fullyCharged: Bool = false
    private var lastRssi: Int?
    private var firmware: String?
    private var apiVersion: String?
    private var bootloader: String?
    private var btStack: String?
    private var isActive = false
    private var connectAttempt = 0
    private var connectTimeoutWork: DispatchWorkItem?
    private var sessionTimeout: DispatchWorkItem?
    private var lookingForReturn = false
    private var lastReturn = Date.distantPast
    private var activeSession: UUID?
    private var report: RingFeatureReport?
    private var inspectOnce = ProcessInfo.processInfo.arguments.contains("ReadRingFeatures")
    private var reportTimeout: DispatchWorkItem?

    private func refreshTimeout() {
        sessionTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.isActive else { return }
            self.emit(.statusChanged(.error("Ring sync timed out. Move closer and refresh.")))
        }
        sessionTimeout = timeout
        queue.asyncAfter(deadline: .now() + 90, execute: timeout)
    }

    func startSync(authKeyHex: String, ringTag: String, lastRingTs: Int, background: Bool = false) -> AsyncStream<OuraBLEEvent> {
        let session = UUID()
        return AsyncStream { continuation in
            self.queue.async { [weak self] in
                guard let self else { return }
                self.lookingForReturn = false
                self.endSession()
                self.activeSession = session
                self.continuation = continuation
                self.batteryLevel = nil
                self.isBackground = background
                self.onCharger = nil
                self.fullyCharged = false
                self.lastRssi = nil
                self.apiVersion = nil
                self.firmware = nil
                if background {
                    // Leave time for HTTP. D1 accepts repeated boundary records
                    // and the next sync resumes from the last uploaded tick.
                    let deadline = DispatchWorkItem { [weak self] in
                        guard let self, self.activeSession == session,
                              self.batteryLevel != nil, !self.collectedRawEvents.isEmpty else { return }
                        self.finishSyncAndEmit(partial: true)
                    }
                    self.catchUpTimeout = deadline
                    self.queue.asyncAfter(deadline: .now() + 17, execute: deadline)
                }
                self.chargeState = nil
                self.refreshTimeout()
                self.authKeyHex = authKeyHex
                self.targetTag = ringTag.lowercased()
                self.cursorRingTs = lastRingTs
                self.collectedRawEvents = []
                self.connectAttempt = 0
                self.connectTimeoutWork?.cancel()
                self.isActive = true

                if self.central == nil {
                    self.central = CBCentralManager(
                        delegate: self,
                        queue: self.queue,
                        options: [
                            CBCentralManagerOptionShowPowerAlertKey: true,
                            CBCentralManagerOptionRestoreIdentifierKey: "com.fullsend.crackedoura.central"
                        ]
                    )
                } else if let central = self.central {
                    self.centralManagerDidUpdateState(central)
                }
            }

            continuation.onTermination = { [weak self] _ in
                self?.queue.async { [weak self] in
                    guard self?.activeSession == session else { return }
                    self?.waitForReturn()
                }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in self?.endSession() }
    }

    private func endSession() {
        catchUpTimeout?.cancel()
        reportTimeout?.cancel()
        report = nil
        activeSession = nil
        isActive = false
        sessionTimeout?.cancel()
        connectTimeoutWork?.cancel()
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        continuation?.finish()
        continuation = nil
    }

    // Only listen after a failed connection. A service-filtered scan lets
    // iOS deliver a discovery while suspended without polling or holding a link.
    private func waitForReturn() {
        endSession()
        guard UserDefaults.standard.bool(forKey: "ringReconnect"),
              UserDefaults.standard.string(forKey: peripheralKey) != nil,
              Date().timeIntervalSince(lastReturn) > 60 else { return }
        lookingForReturn = true
        if central?.state == .poweredOn { central?.scanForPeripherals(withServices: [serviceUUID]) }
    }

    private func beginScan() {
        guard let central, central.state == .poweredOn, isActive else { return }
        emit(.statusChanged(.scanning))
        central.scanForPeripherals(
            withServices: [serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    private func connectTo(_ p: CBPeripheral, cached: Bool = false) {
        if !cached { central?.stopScan() }
        connectTimeoutWork?.cancel()
        connectAttempt += 1
        peripheral = p
        p.delegate = self
        emit(.statusChanged(.connecting))
        central?.connect(p, options: nil)

        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, self.peripheral?.identifier == p.identifier, p.state != .connected else { return }
            self.central?.cancelPeripheralConnection(p)
            self.peripheral = nil
            if self.connectAttempt < 3 {
                self.beginScan()
            } else {
                self.emit(.statusChanged(.error("Ring did not respond. Stop other sync clients, place it on the charger and refresh.")))
            }
        }
        connectTimeoutWork = timeout
        queue.asyncAfter(deadline: .now() + (cached ? 12.0 : 8.0), execute: timeout)
    }

    private func emit(_ event: OuraBLEEvent) {
        continuation?.yield(event)
        if case .statusChanged(.error) = event {
            if isActive && peripheral?.state != .connected { waitForReturn() }
            else { endSession() }
        }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        // Only resume a previously authenticated identifier for this tag.
        guard let saved = UserDefaults.standard.string(forKey: peripheralKey),
              let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let known = restored.first(where: { $0.identifier.uuidString == saved }) else { return }
        known.delegate = self
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if lookingForReturn { central.scanForPeripherals(withServices: [serviceUUID]); return }
            guard isActive, peripheral == nil else { return }
            beginScan()
            if let saved = UserDefaults.standard.string(forKey: peripheralKey),
               let id = UUID(uuidString: saved),
               let known = central.retrievePeripherals(withIdentifiers: [id]).first {
                connectTo(known, cached: true)
            }
        case .poweredOff:
            emit(.statusChanged(.error("Bluetooth is turned off")))
        case .unauthorized:
            emit(.statusChanged(.error("Bluetooth permission required")))
        case .unsupported:
            emit(.statusChanged(.error("Bluetooth LE not supported")))
        default:
            break
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        if lookingForReturn {
            guard peripheral.identifier.uuidString == UserDefaults.standard.string(forKey: peripheralKey) else { return }
            central.stopScan()
            lookingForReturn = false
            guard UserDefaults.standard.bool(forKey: "ringReconnect") else { return }
            lastReturn = Date()
            Task { @MainActor in await CrackedOuraApp.ringReturned() }
            return
        }
        guard isActive, self.peripheral == nil || self.peripheral == peripheral else { return }

        guard let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              mfg.count == 6, mfg[0] == 0xb2, mfg[1] == 0x02,
              String(format: "%02x", mfg[4]) == targetTag,
              mfg[3] & 1 == 0 else { return }
        onCharger = mfg[3] & 0x02 != 0
        fullyCharged = mfg[3] & 0x10 == 0 && mfg[3] & 0x04 != 0

        lastRssi = RSSI.intValue
        if self.peripheral == nil { connectTo(peripheral) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard isActive, self.peripheral == peripheral else { return }
        central.stopScan()
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard isActive, self.peripheral == peripheral else { return }
        connectTimeoutWork?.cancel()
        self.peripheral = nil
        if connectAttempt < 3 { beginScan() }
        else { emit(.statusChanged(.error(error?.localizedDescription ?? "Failed to connect"))) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard isActive, self.peripheral == peripheral else { return }
        emit(.statusChanged(.error(error?.localizedDescription ?? "Ring disconnected")))
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard isActive, self.peripheral == peripheral else { return }
        guard error == nil, let svc = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            emit(.statusChanged(.error("Oura service not found")))
            return
        }
        peripheral.discoverCharacteristics([writeUUID, notifyUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard isActive, self.peripheral == peripheral else { return }
        guard error == nil, let chars = service.characteristics else {
            emit(.statusChanged(.error(error?.localizedDescription ?? "Ring characteristics unavailable")))
            return
        }
        for ch in chars {
            if ch.uuid == writeUUID { writeChar = ch }
            if ch.uuid == notifyUUID { notifyChar = ch }
        }
        guard let notifyChar, writeChar != nil else {
            emit(.statusChanged(.error("Ring sync characteristics missing")))
            return
        }
        peripheral.setNotifyValue(true, for: notifyChar)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard isActive, self.peripheral == peripheral, let error else { return }
        if report != nil { finishReport(); return }
        emit(.statusChanged(.error(error.localizedDescription)))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard isActive, self.peripheral == peripheral, characteristic.uuid == notifyUUID else { return }
        guard error == nil, characteristic.isNotifying else {
            emit(.statusChanged(.error(error?.localizedDescription ?? "Notifications unavailable")))
            return
        }
        emit(.statusChanged(.authenticating))
        writeHex("2f012b") // Request 15-byte auth nonce
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard isActive, self.peripheral == peripheral, characteristic.uuid == notifyUUID else { return }
        guard error == nil, let data = characteristic.value, !data.isEmpty else {
            emit(.statusChanged(.error(error?.localizedDescription ?? "Empty ring reply")))
            return
        }
        let bytes = [UInt8](data)
        if report != nil {
            guard report?.receive(bytes) == true else {
                finishReport()
                return
            }
            if let request = report?.next { writeData(request) }
            else { finishReport() }
            return
        }
        let hex = data.map { String(format: "%02x", $0) }.joined()

        // 1. Auth nonce received -> encrypt with AES-128-ECB/PKCS7 and send 2f112d
        if hex.hasPrefix("2f102c"), bytes.count == 18 {
            let nonce = Data(bytes[3..<18])
            guard let keyData = Data(hexString: authKeyHex), keyData.count == 16,
                  let encrypted = aes128ECBEncrypt(plaintext: nonce, key: keyData) else {
                emit(.statusChanged(.error("Invalid 16-byte AES auth key")))
                return
            }
            var reply = Data([0x2f, 0x11, 0x2d])
            reply.append(encrypted)
            writeData(reply)
            return
        }

        // 2. Auth result
        if hex.hasPrefix("2f022f") {
            emit(.statusChanged(.error("Ring requires authentication. Check the pairing in Ring Settings.")))
            return
        }
        if hex == "2f022e00" {
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: peripheralKey)
            emit(.statusChanged(.syncing(drainedCount: 0)))
            writeHex("0803000000") // Version info
            writeHex("0c00")       // Battery level
            requestEvents(fromTs: cursorRingTs, count: 200)
            return
        } else if hex.hasPrefix("2f022e") {
            emit(.statusChanged(.error("Ring rejected AES auth key")))
            return
        }

        // 3. Version info (0x09)
        if bytes[0] == 0x09, bytes.count >= 14 {
            apiVersion = "\(bytes[2]).\(bytes[3]).\(bytes[4])"
            firmware = "\(bytes[5]).\(bytes[6]).\(bytes[7])"
            bootloader = "\(bytes[8]).\(bytes[9]).\(bytes[10])"
            btStack = "\(bytes[11]).\(bytes[12]).\(bytes[13])"
            return
        }

        // 4. Battery level (0x0d)
        if bytes[0] == 0x0d, bytes.count >= 4, bytes[2] <= 100 {
            batteryLevel = Int(bytes[2])
            chargeState = bytes.count == 8 ? nil : Int(bytes[3])
            if bytes.count == 8 { fullyCharged = batteryLevel == 100 }
            return
        }

        // 5. History/Sensor Event (>= 0x40)
        if bytes[0] >= 0x40, bytes.count >= 6, Int(bytes[1]) == bytes.count - 2 {
            let rts = Int(bytes[2]) | (Int(bytes[3]) << 8) | (Int(bytes[4]) << 16) | (Int(bytes[5]) << 24)
            let tagHex = String(format: "0x%02x", bytes[0])
            collectedRawEvents.append((tag: tagHex, ringTs: rts, hex: hex))
            if rts > cursorRingTs { cursorRingTs = rts }
            let now = ContinuousClock.now
            if collectedRawEvents.count == 1 || now - lastProgress >= .milliseconds(200) {
                lastProgress = now
                emit(.statusChanged(.syncing(drainedCount: collectedRawEvents.count)))
            }
            return
        }

        // 6. Batch summary (0x11)
        if bytes[0] == 0x11, bytes.count >= 8 {
            let returned = Int(bytes[2])
            let remaining = Int(bytes[4]) | (Int(bytes[5]) << 8) | (Int(bytes[6]) << 16) | (Int(bytes[7]) << 24)
            if remaining > 0 {
                guard returned > 0, cursorRingTs >= batchStart else {
                    emit(.statusChanged(.error("History cursor stalled with records remaining")))
                    return
                }
                requestEvents(fromTs: cursorRingTs + 1, count: 200)
            } else if !isBackground, (inspectOnce || UserDefaults.standard.bool(forKey: "checkRingFeatures")),
                      apiVersion == "2.1.0", firmware == "2.2.14" {
                inspectOnce = false
                UserDefaults.standard.set(false, forKey: "checkRingFeatures")
                report = RingFeatureReport()
                let timeout = DispatchWorkItem { [weak self] in self?.finishReport() }
                reportTimeout = timeout
                queue.asyncAfter(deadline: .now() + 5, execute: timeout)
                if let request = report?.next { writeData(request) }
            } else {
                finishSyncAndEmit()
            }
        }
    }

    private func finishReport() {
        guard let report else { return }
        reportTimeout?.cancel()
        self.report = nil
        let lines = report.lines
        let result = lines.isEmpty ? "No matching feature reply" : lines.joined(separator: "\n")
        UserDefaults.standard.set(result, forKey: "ringFeatureModes")
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("ReadRingFeatures") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("oura-modes.txt")
            try? result.write(to: url, atomically: true, encoding: .utf8)
        }
        #endif
        finishSyncAndEmit()
    }

    private func finishSyncAndEmit(partial: Bool = false) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let maxTs = cursorRingTs
        var sensorTags: Set<String> = ["0x46", "0x47", "0x4b", "0x4e", "0x50", "0x5a", "0x5d", "0x60",
                                      "0x69", "0x6a", "0x6f", "0x75", "0x76", "0x80", "0x86"]
        if apiVersion == "2.1.0" { sensorTags.insert("0x6b") }
        let payloads: [IngestEventPayload] = collectedRawEvents.filter { sensorTags.contains($0.tag) }.map { item in
            let deltaMs = Int64(max(0, maxTs - item.ringTs)) * 100
            let eventMs = nowMs - deltaMs
            let dayKey = DateFormatter.dayKey.string(from: Date(timeIntervalSince1970: Double(eventMs) / 1000.0))
            return IngestEventPayload(
                tag: item.tag,
                ringTs: item.ringTs,
                eventTimeMs: eventMs,
                dayKey: dayKey,
                hex: item.hex
            )
        }

        let status = IngestStatusPayload(
            name: apiVersion == "2.1.0" ? "Oura Ring 5" : "Oura Ring",
            firmware: firmware,
            api: apiVersion,
            bootloader: bootloader,
            btStack: btStack,
            mac: nil,
            batteryLevel: batteryLevel,
            chargeState: chargeState,
            onCharger: onCharger,
            fullyCharged: fullyCharged,
            rssi: lastRssi
        )

        emit(.syncCompleted(OuraBLESyncResult(events: payloads, status: status, maxRingTs: maxTs, partial: partial)))
        emit(.statusChanged(.synced(battery: batteryLevel, drainedCount: payloads.count)))
        endSession()
    }

    private func requestEvents(fromTs: Int, count: Int) {
        refreshTimeout()
        batchStart = fromTs
        var data = Data(count: 11)
        data[0] = 0x10
        data[1] = 0x09
        var tsLE = UInt32(max(0, fromTs)).littleEndian
        withUnsafeBytes(of: &tsLE) { data.replaceSubrange(2..<6, with: $0) }
        data[6] = UInt8(min(250, max(1, count)))
        data[7] = 0xff; data[8] = 0xff; data[9] = 0xff; data[10] = 0xff
        writeData(data)
    }

    private func writeHex(_ hex: String) {
        guard let data = Data(hexString: hex) else { return }
        writeData(data)
    }

    private func writeData(_ data: Data) {
        guard let peripheral, let writeChar else { return }
        let type: CBCharacteristicWriteType = writeChar.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(data, for: writeChar, type: type)
    }

    private func aes128ECBEncrypt(plaintext: Data, key: Data) -> Data? {
        let bufferSize = plaintext.count + kCCBlockSizeAES128
        var outBytes = [UInt8](repeating: 0, count: bufferSize)
        var numBytesEncrypted: size_t = 0
        let status = key.withUnsafeBytes { keyPtr in
            plaintext.withUnsafeBytes { dataPtr in
                CCCrypt(
                    CCOperation(kCCEncrypt),
                    CCAlgorithm(kCCAlgorithmAES128),
                    CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                    keyPtr.baseAddress, kCCKeySizeAES128,
                    nil,
                    dataPtr.baseAddress, plaintext.count,
                    &outBytes, bufferSize,
                    &numBytesEncrypted
                )
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(bytes: outBytes, count: numBytesEncrypted)
    }
}

private extension Data {
    init?(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count % 2 == 0, !cleaned.isEmpty else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(cleaned.count / 2)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let b = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            bytes.append(b)
            idx = next
        }
        self.init(bytes)
    }
}
