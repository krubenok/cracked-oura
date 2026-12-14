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
}

public enum OuraBLEEvent: Equatable, Sendable {
    case statusChanged(OuraBLEStatus)
    case syncCompleted(OuraBLESyncResult)
}

@DependencyClient
public struct OuraBluetoothClient: Sendable {
    public var startSync: @Sendable (_ authKeyHex: String, _ ringTag: String, _ lastRingTs: Int) -> AsyncStream<OuraBLEEvent> = { _, _, _ in .finished }
    public var stop: @Sendable () async -> Void
}

extension OuraBluetoothClient: DependencyKey {
    public static let liveValue: OuraBluetoothClient = {
        let controller = OuraBLEController()
        return OuraBluetoothClient(
            startSync: { authKeyHex, ringTag, lastRingTs in
                controller.startSync(authKeyHex: authKeyHex, ringTag: ringTag, lastRingTs: lastRingTs)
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
    private var cursorRingTs: Int = 0
    private var collectedRawEvents: [(tag: String, ringTs: Int, hex: String)] = []
    private var batteryLevel: Int?
    private var chargeState: Int?
    private var onCharger: Bool = false
    private var fullyCharged: Bool = false
    private var lastRssi: Int?
    private var firmware: String?
    private var apiVersion: String?
    private var bootloader: String?
    private var btStack: String?
    private var macAddress: String?
    private var isActive = false
    private var connectAttempt = 0
    private var connectTimeoutWork: DispatchWorkItem?

    func startSync(authKeyHex: String, ringTag: String, lastRingTs: Int) -> AsyncStream<OuraBLEEvent> {
        AsyncStream { continuation in
            self.queue.async { [weak self] in
                guard let self else { return }
                self.continuation?.finish()
                self.continuation = continuation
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
                } else if self.central?.state == .poweredOn {
                    self.beginScan()
                }
            }

            continuation.onTermination = { [weak self] _ in
                self?.stop()
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isActive = false
            self.connectTimeoutWork?.cancel()
            self.connectTimeoutWork = nil
            self.central?.stopScan()
            if let p = self.peripheral {
                self.central?.cancelPeripheralConnection(p)
            }
            self.peripheral = nil
            self.writeChar = nil
            self.notifyChar = nil
            self.continuation?.finish()
            self.continuation = nil
        }
    }

    private func beginScan() {
        guard let central, central.state == .poweredOn, isActive else { return }
        emit(.statusChanged(.scanning))
        central.scanForPeripherals(
            withServices: [serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    private func connectTo(_ p: CBPeripheral) {
        central?.stopScan()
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
                self.isActive = false
                self.emit(.statusChanged(.error("Ring didn't answer connect (may still be bonded to Mac — tap charger 2s & pull to refresh)")))
                self.continuation?.finish()
                self.continuation = nil
            }
        }
        connectTimeoutWork = timeout
        queue.asyncAfter(deadline: .now() + 8.0, execute: timeout)
    }

    private func emit(_ event: OuraBLEEvent) {
        continuation?.yield(event)
    }

    // MARK: - CBCentralManagerDelegate

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
           let first = restored.first {
            peripheral = first
            first.delegate = self
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if isActive { beginScan() }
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
        guard isActive else { return }

        // Strictly verify Oura 0x02B2 manufacturer payload matches locked ring tag (0x59)
        if let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, mfg.count >= 5 {
            let companyId = UInt16(mfg[0]) | (UInt16(mfg[1]) << 8)
            if companyId == 0x02B2 {
                let tagHex = String(format: "%02x", mfg[4])
                if !targetTag.isEmpty && tagHex != targetTag {
                    return // Strictly ignore other rings (e.g. 0x27)
                }
                let flags = mfg[3]
                onCharger = (flags & 0x02) != 0
                fullyCharged = (flags & 0x04) != 0
            }
        }

        lastRssi = RSSI.intValue
        connectTo(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        emit(.statusChanged(.error(error?.localizedDescription ?? "Failed to connect")))
        if isActive {
            queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.beginScan()
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        writeChar = nil
        notifyChar = nil
        if isActive, let error {
            emit(.statusChanged(.error(error.localizedDescription)))
        }
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let svc = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            emit(.statusChanged(.error("Oura service not found")))
            return
        }
        peripheral.discoverCharacteristics([writeUUID, notifyUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let chars = service.characteristics else { return }
        for ch in chars {
            if ch.uuid == writeUUID { writeChar = ch }
            if ch.uuid == notifyUUID { notifyChar = ch }
        }
        if let notifyChar {
            peripheral.setNotifyValue(true, for: notifyChar)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.isNotifying else { return }
        emit(.statusChanged(.authenticating))
        writeHex("2f012b") // Request 15-byte auth nonce
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value, !data.isEmpty else { return }
        let bytes = [UInt8](data)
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
        if hex == "2f022e00" {
            emit(.statusChanged(.syncing(drainedCount: 0)))
            writeHex("0803000000") // Version info
            writeHex("0c00")       // Battery level
            requestEvents(fromTs: cursorRingTs > 0 ? cursorRingTs + 1 : 0, count: 200)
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
            if bytes.count >= 20 {
                macAddress = bytes[14..<20].map { String(format: "%02x", $0) }.joined(separator: ":")
            }
            return
        }

        // 4. Battery level (0x0d)
        if bytes[0] == 0x0d, bytes.count >= 4 {
            batteryLevel = Int(bytes[2])
            chargeState = Int(bytes[3])
            return
        }

        // 5. History/Sensor Event (>= 0x40)
        if bytes[0] >= 0x40, bytes.count >= 6 {
            let rts = Int(bytes[2]) | (Int(bytes[3]) << 8) | (Int(bytes[4]) << 16) | (Int(bytes[5]) << 24)
            let tagHex = String(format: "0x%02x", bytes[0])
            collectedRawEvents.append((tag: tagHex, ringTs: rts, hex: hex))
            if rts > cursorRingTs { cursorRingTs = rts }
            emit(.statusChanged(.syncing(drainedCount: collectedRawEvents.count)))
            return
        }

        // 6. Batch summary (0x11)
        if bytes[0] == 0x11, bytes.count >= 8 {
            let returned = Int(bytes[2])
            let remaining = Int(bytes[4]) | (Int(bytes[5]) << 8) | (Int(bytes[6]) << 16) | (Int(bytes[7]) << 24)
            if returned > 0 && remaining > 0 {
                requestEvents(fromTs: cursorRingTs + 1, count: 200)
            } else {
                finishSyncAndEmit()
            }
        }
    }

    private func finishSyncAndEmit() {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let maxTs = cursorRingTs
        let payloads: [IngestEventPayload] = collectedRawEvents.map { item in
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
            name: "Oura Ring 4",
            firmware: firmware ?? "2.7.0",
            api: apiVersion ?? "2.0.0",
            bootloader: bootloader ?? "1.0.1",
            btStack: btStack ?? "5.0.15",
            mac: macAddress ?? "00:00:00:00:00:00",
            batteryLevel: batteryLevel,
            chargeState: chargeState,
            onCharger: onCharger,
            fullyCharged: fullyCharged,
            rssi: lastRssi
        )

        emit(.syncCompleted(OuraBLESyncResult(events: payloads, status: status, maxRingTs: maxTs)))
        emit(.statusChanged(.synced(battery: batteryLevel, drainedCount: payloads.count)))
        if let p = peripheral {
            central?.cancelPeripheralConnection(p)
        }
        isActive = false
        continuation?.finish()
        continuation = nil
    }

    private func requestEvents(fromTs: Int, count: Int) {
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
