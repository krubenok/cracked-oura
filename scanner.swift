import Foundation
import CoreBluetooth

struct BLEEvent: Codable {
    let type: String
    let timestamp: Double
    let id: String?
    let name: String?
    let localName: String?
    let rssi: Int?
    let txPower: Int?
    let connectable: Bool?
    let companyId: String?
    let manufacturerDataHex: String?
    let serviceUUIDs: [String]?
    let overflowServiceUUIDs: [String]?
    let solicitedServiceUUIDs: [String]?
    let serviceData: [String: String]?
    let isOura: Bool?
    let message: String?
    // GATT fields
    let status: String?
    let serviceUUID: String?
    let characteristicUUID: String?
    let properties: [String]?
    let valueHex: String?
    let valueUtf8: String?
    let notifying: Bool?
    let error: String?
}

struct Command: Codable {
    let cmd: String
    let id: String?
    let service: String?
    let characteristic: String?
    let hex: String?
    let withResponse: Bool?
    let enabled: Bool?
    let ringTag: String?
}

extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }

    init?(hexString: String) {
        let cleaned = hexString.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "0X", with: "")
        guard cleaned.count % 2 == 0, !cleaned.isEmpty else { return nil }
        var data = Data(capacity: cleaned.count / 2)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        self = data
    }

    var safeUtf8: String? {
        guard !isEmpty else { return nil }
        guard let str = String(data: self, encoding: .utf8) else { return nil }
        let printable = str.unicodeScalars.allSatisfy { s in
            (s.value >= 0x20 && s.value <= 0x7E) || s.value == 0x09 || s.value == 0x0A || s.value == 0x0D
        }
        return printable ? str : nil
    }
}

final class BLEScanner: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var centralManager: CBCentralManager!
    private let queue = DispatchQueue(label: "ble.scanner.queue")
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = []
        return e
    }()

    private let ouraServiceUUID = CBUUID(string: "98ED0001-A541-11E4-B6A0-0002A5D5C51B")
    private let ouraNotifyUUID = CBUUID(string: "98ED0003-A541-11E4-B6A0-0002A5D5C51B")

    private var peripherals: [String: CBPeripheral] = [:]
    private var characteristics: [String: [String: CBCharacteristic]] = [:] // peripheralId -> charUUID -> CBCharacteristic
    private var pendingOuraConnect = false
    private var targetOuraRingTag: String? = "59"
    private var connectingPeripheral: CBPeripheral? = nil

    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: queue, options: [
            CBCentralManagerOptionShowPowerAlertKey: false
        ])
    }

    private func nowMs() -> Double {
        Date().timeIntervalSince1970 * 1000
    }

    private func emit(_ event: BLEEvent) {
        if let data = try? encoder.encode(event),
           let str = String(data: data, encoding: .utf8) {
            print(str)
            fflush(stdout)
        }
    }

    private func emitSimple(
        type: String,
        id: String? = nil,
        name: String? = nil,
        status: String? = nil,
        serviceUUID: String? = nil,
        characteristicUUID: String? = nil,
        properties: [String]? = nil,
        valueHex: String? = nil,
        valueUtf8: String? = nil,
        notifying: Bool? = nil,
        message: String? = nil,
        error: String? = nil
    ) {
        emit(BLEEvent(
            type: type,
            timestamp: nowMs(),
            id: id,
            name: name,
            localName: nil,
            rssi: nil,
            txPower: nil,
            connectable: nil,
            companyId: nil,
            manufacturerDataHex: nil,
            serviceUUIDs: nil,
            overflowServiceUUIDs: nil,
            solicitedServiceUUIDs: nil,
            serviceData: nil,
            isOura: nil,
            message: message,
            status: status,
            serviceUUID: serviceUUID,
            characteristicUUID: characteristicUUID,
            properties: properties,
            valueHex: valueHex,
            valueUtf8: valueUtf8,
            notifying: notifying,
            error: error
        ))
    }

    private func stateName(_ state: CBManagerState) -> String {
        switch state {
        case .unknown: return "unknown"
        case .resetting: return "resetting"
        case .unsupported: return "unsupported"
        case .unauthorized: return "unauthorized"
        case .poweredOff: return "poweredOff"
        case .poweredOn: return "poweredOn"
        @unknown default: return "other(\(state.rawValue))"
        }
    }

    private func propNames(_ props: CBCharacteristicProperties) -> [String] {
        var list: [String] = []
        if props.contains(.read) { list.append("read") }
        if props.contains(.write) { list.append("write") }
        if props.contains(.writeWithoutResponse) { list.append("writeWithoutResponse") }
        if props.contains(.notify) { list.append("notify") }
        if props.contains(.indicate) { list.append("indicate") }
        if props.contains(.broadcast) { list.append("broadcast") }
        if props.contains(.authenticatedSignedWrites) { list.append("signedWrite") }
        return list
    }

    // MARK: - Command Handler (from stdin)

    func handleCommand(_ cmd: Command) {
        queue.async { [weak self] in
            guard let self = self else { return }
            switch cmd.cmd {
            case "connect_oura":
                if let prev = self.connectingPeripheral, prev.state == .connecting {
                    self.centralManager.cancelPeripheralConnection(prev)
                }
                self.connectingPeripheral = nil
                if let tag = cmd.ringTag?.lowercased(), !tag.isEmpty {
                    self.targetOuraRingTag = tag
                }
                self.pendingOuraConnect = true
                let tagDesc = self.targetOuraRingTag ?? "any"
                self.emitSimple(type: "gatt_status", id: "oura-auto", status: "connecting", message: "Waiting for next Oura ping matching tag 0x\(tagDesc)...")

            case "connect":
                guard let id = cmd.id else { return }
                self.pendingOuraConnect = false
                var target = self.peripherals[id]
                if target == nil, let uuid = UUID(uuidString: id) {
                    let retrieved = self.centralManager.retrievePeripherals(withIdentifiers: [uuid])
                    target = retrieved.first
                    if let t = target { self.peripherals[id] = t }
                }
                guard let peripheral = target else {
                    self.emitSimple(type: "gatt_error", id: id, error: "Peripheral not found in scan cache")
                    return
                }
                peripheral.delegate = self
                self.connectingPeripheral = peripheral
                self.emitSimple(type: "gatt_status", id: id, name: peripheral.name, status: "connecting")
                self.centralManager.connect(peripheral, options: nil)

            case "disconnect":
                self.pendingOuraConnect = false
                if let id = cmd.id, let peripheral = self.peripherals[id] {
                    self.centralManager.cancelPeripheralConnection(peripheral)
                } else if let prev = self.connectingPeripheral {
                    self.centralManager.cancelPeripheralConnection(prev)
                }
                self.connectingPeripheral = nil

            case "read":
                guard let id = cmd.id,
                      let charId = cmd.characteristic?.uppercased(),
                      let peripheral = self.peripherals[id],
                      let ch = self.characteristics[id]?[charId] else {
                    self.emitSimple(type: "gatt_error", id: cmd.id, characteristicUUID: cmd.characteristic, error: "Characteristic not found")
                    return
                }
                peripheral.readValue(for: ch)

            case "subscribe":
                guard let id = cmd.id,
                      let charId = cmd.characteristic?.uppercased(),
                      let peripheral = self.peripherals[id],
                      let ch = self.characteristics[id]?[charId] else {
                    self.emitSimple(type: "gatt_error", id: cmd.id, characteristicUUID: cmd.characteristic, error: "Characteristic not found")
                    return
                }
                peripheral.setNotifyValue(cmd.enabled ?? true, for: ch)

            case "write":
                guard let id = cmd.id,
                      let charId = cmd.characteristic?.uppercased(),
                      let hex = cmd.hex,
                      let data = Data(hexString: hex),
                      let peripheral = self.peripherals[id],
                      let ch = self.characteristics[id]?[charId] else {
                    self.emitSimple(type: "gatt_error", id: cmd.id, characteristicUUID: cmd.characteristic, error: "Invalid write target or hex payload")
                    return
                }
                let useResponse = cmd.withResponse ?? ch.properties.contains(.write)
                let writeType: CBCharacteristicWriteType = (useResponse && ch.properties.contains(.write)) ? .withResponse : .withoutResponse
                peripheral.writeValue(data, for: ch, type: writeType)
                self.emitSimple(
                    type: "gatt_tx",
                    id: id,
                    serviceUUID: ch.service?.uuid.uuidString,
                    characteristicUUID: ch.uuid.uuidString,
                    valueHex: data.hexString,
                    valueUtf8: data.safeUtf8,
                    message: writeType == .withResponse ? "withResponse" : "withoutResponse"
                )

            default:
                self.emitSimple(type: "gatt_error", error: "Unknown command: \(cmd.cmd)")
            }
        }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let name = stateName(central.state)
        emitSimple(type: "state", message: name)

        if central.state == .poweredOn {
            let connectedOura = central.retrieveConnectedPeripherals(withServices: [ouraServiceUUID])
            for p in connectedOura {
                let pid = p.identifier.uuidString
                peripherals[pid] = p
                emit(BLEEvent(
                    type: "connected",
                    timestamp: nowMs(),
                    id: pid,
                    name: p.name,
                    localName: p.name,
                    rssi: nil,
                    txPower: nil,
                    connectable: true,
                    companyId: nil,
                    manufacturerDataHex: nil,
                    serviceUUIDs: [ouraServiceUUID.uuidString],
                    overflowServiceUUIDs: nil,
                    solicitedServiceUUIDs: nil,
                    serviceData: nil,
                    isOura: true,
                    message: "Connected peripheral matching Oura service UUID",
                    status: nil, serviceUUID: nil, characteristicUUID: nil,
                    properties: nil, valueHex: nil, valueUtf8: nil, notifying: nil, error: nil
                ))
            }

            central.scanForPeripherals(withServices: nil, options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: true
            ])
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let pid = peripheral.identifier.uuidString
        peripherals[pid] = peripheral

        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let peripheralName = peripheral.name
        let txPower = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue

        var companyIdHex: String? = nil
        var mfgHex: String? = nil
        if let mfgData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            mfgHex = mfgData.hexString
            if mfgData.count >= 2 {
                let cid = UInt16(mfgData[0]) | (UInt16(mfgData[1]) << 8)
                companyIdHex = String(format: "0x%04X", cid)
            }
        }

        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map { $0.uuidString }
        let overflowUUIDs = (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID])?.map { $0.uuidString }
        let solicitedUUIDs = (advertisementData[CBAdvertisementDataSolicitedServiceUUIDsKey] as? [CBUUID])?.map { $0.uuidString }

        var serviceDataMap: [String: String]? = nil
        if let rawServiceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data], !rawServiceData.isEmpty {
            var dict: [String: String] = [:]
            for (uuid, data) in rawServiceData {
                dict[uuid.uuidString] = data.hexString
            }
            serviceDataMap = dict
        }

        let combinedName = (localName ?? peripheralName ?? "").lowercased()
        let allUUIDs = (serviceUUIDs ?? []) + (overflowUUIDs ?? []) + (solicitedUUIDs ?? []) + Array((serviceDataMap ?? [:]).keys)
        let hasOuraUUID = allUUIDs.contains { $0.uppercased().hasPrefix("98ED") }
        let hasOuraName = combinedName.contains("oura")
        let hasOuraCompany = (companyIdHex == "0x02B2" || companyIdHex == "0x072E")
        let isOura = hasOuraUUID || hasOuraName || hasOuraCompany

        emit(BLEEvent(
            type: "advertisement",
            timestamp: nowMs(),
            id: pid,
            name: peripheralName,
            localName: localName,
            rssi: RSSI.intValue,
            txPower: txPower,
            connectable: connectable,
            companyId: companyIdHex,
            manufacturerDataHex: mfgHex,
            serviceUUIDs: serviceUUIDs,
            overflowServiceUUIDs: overflowUUIDs,
            solicitedServiceUUIDs: solicitedUUIDs,
            serviceData: serviceDataMap,
            isOura: isOura,
            message: nil,
            status: nil, serviceUUID: nil, characteristicUUID: nil,
            properties: nil, valueHex: nil, valueUtf8: nil, notifying: nil, error: nil
        ))

        // Extract Oura Ring 4 identifier byte (byte 4 of 6-byte 0x02B2 payload: b202 04 <flags> <tag> 01)
        var ouraRingTag: String? = nil
        if let mfg = mfgHex, companyIdHex == "0x02B2", mfg.count >= 10 {
            let start = mfg.index(mfg.startIndex, offsetBy: 8)
            let end = mfg.index(mfg.startIndex, offsetBy: 10)
            ouraRingTag = String(mfg[start..<end]).lowercased()
        }

        // If auto-connecting to Oura, ONLY connect if ring tag matches targetOuraRingTag!
        let tagMatches = (targetOuraRingTag == nil) || (ouraRingTag == targetOuraRingTag)
        if isOura && pendingOuraConnect && tagMatches && (connectable ?? true) {
            pendingOuraConnect = false
            central.stopScan()
            peripheral.delegate = self
            connectingPeripheral = peripheral
            emitSimple(type: "gatt_status", id: pid, name: localName ?? peripheralName ?? "Oura Ring", status: "connecting")
            central.connect(peripheral, options: nil)
            queue.asyncAfter(deadline: .now() + 8.0) { [weak self] in
                guard let self = self else { return }
                if self.connectingPeripheral?.identifier == peripheral.identifier && peripheral.state != .connected {
                    self.centralManager.cancelPeripheralConnection(peripheral)
                    self.emitSimple(type: "gatt_status", id: pid, name: peripheral.name, status: "failed", error: "Timed out after 8s (ring may be rejecting unbonded connections or rotated its BLE address)")
                    self.centralManager.scanForPeripherals(withServices: nil, options: [
                        CBCentralManagerScanOptionAllowDuplicatesKey: true
                    ])
                }
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let pid = peripheral.identifier.uuidString
        pendingOuraConnect = false
        connectingPeripheral = peripheral
        characteristics[pid] = [:]
        peripheral.delegate = self
        emitSimple(type: "gatt_status", id: pid, name: peripheral.name, status: "connected")
        peripheral.discoverServices([ouraServiceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let pid = peripheral.identifier.uuidString
        emitSimple(type: "gatt_status", id: pid, name: peripheral.name, status: "failed", error: error?.localizedDescription)
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: true
        ])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let pid = peripheral.identifier.uuidString
        characteristics.removeValue(forKey: pid)
        emitSimple(type: "gatt_status", id: pid, name: peripheral.name, status: "disconnected", error: error?.localizedDescription)
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: true
        ])
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let pid = peripheral.identifier.uuidString
        if let error = error {
            emitSimple(type: "gatt_error", id: pid, error: "discoverServices: \(error.localizedDescription)")
            return
        }
        guard let services = peripheral.services else { return }
        for svc in services {
            emitSimple(type: "gatt_service", id: pid, serviceUUID: svc.uuid.uuidString)
            peripheral.discoverCharacteristics(nil, for: svc)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let pid = peripheral.identifier.uuidString
        if let error = error {
            emitSimple(type: "gatt_error", id: pid, serviceUUID: service.uuid.uuidString, error: "discoverCharacteristics: \(error.localizedDescription)")
            return
        }
        guard let chars = service.characteristics else { return }
        for ch in chars {
            let cuuid = ch.uuid.uuidString.uppercased()
            characteristics[pid, default: [:]][cuuid] = ch
            emitSimple(
                type: "gatt_characteristic",
                id: pid,
                serviceUUID: service.uuid.uuidString,
                characteristicUUID: ch.uuid.uuidString,
                properties: propNames(ch.properties),
                notifying: ch.isNotifying
            )

            // Auto-subscribe ONLY to Oura Notify characteristic (98ED0003) cleanly without spamming reads
            if ch.uuid == ouraNotifyUUID {
                peripheral.setNotifyValue(true, for: ch)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let pid = peripheral.identifier.uuidString
        emitSimple(
            type: "gatt_notify_state",
            id: pid,
            serviceUUID: characteristic.service?.uuid.uuidString,
            characteristicUUID: characteristic.uuid.uuidString,
            notifying: characteristic.isNotifying,
            error: error?.localizedDescription
        )
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let pid = peripheral.identifier.uuidString
        if let error = error {
            emitSimple(
                type: "gatt_error",
                id: pid,
                serviceUUID: characteristic.service?.uuid.uuidString,
                characteristicUUID: characteristic.uuid.uuidString,
                error: "read/notify: \(error.localizedDescription)"
            )
            return
        }
        let data = characteristic.value ?? Data()
        emitSimple(
            type: "gatt_rx",
            id: pid,
            serviceUUID: characteristic.service?.uuid.uuidString,
            characteristicUUID: characteristic.uuid.uuidString,
            valueHex: data.hexString,
            valueUtf8: data.safeUtf8,
            notifying: characteristic.isNotifying
        )
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let pid = peripheral.identifier.uuidString
        if let error = error {
            emitSimple(
                type: "gatt_error",
                id: pid,
                serviceUUID: characteristic.service?.uuid.uuidString,
                characteristicUUID: characteristic.uuid.uuidString,
                error: "write: \(error.localizedDescription)"
            )
        }
    }
}

// Parse optional --duration <seconds>
var durationSeconds: Double? = nil
let args = CommandLine.arguments
if let idx = args.firstIndex(of: "--duration"), idx + 1 < args.count {
    durationSeconds = Double(args[idx + 1])
}

let scanner = BLEScanner()

// Background thread reading JSON commands from stdin
if durationSeconds == nil {
    DispatchQueue.global(qos: .userInitiated).async {
        let decoder = JSONDecoder()
        while let line = readLine() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if let data = trimmed.data(using: .utf8),
               let cmd = try? decoder.decode(Command.self, from: data) {
                scanner.handleCommand(cmd)
            }
        }
    }
}

if let duration = durationSeconds {
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
        exit(0)
    }
}

RunLoop.main.run()
