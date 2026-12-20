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

// The only application-level requests allowed by --info. Responses use the
// Ring 4 layout from server.mjs. Drop the address and any unknown payloads.
enum InfoQuery: String {
    case version, battery

    var request: Data {
        switch self {
        case .version: return Data([0x08, 3, 0, 0, 0])
        case .battery: return Data([0x0c, 0])
        }
    }

    enum Reply: Equatable {
        case version(api: String, firmware: String, bootloader: String, btStack: String)
        case battery(level: UInt8, state: UInt8)
        case authenticationRequired
        case unexpected
    }

    func decode(_ data: Data) -> Reply {
        let bytes = Array(data)
        if bytes == [0x2f, 2, 0x2f, 1] { return .authenticationRequired }
        guard bytes.count >= 2, bytes[1] == bytes.count - 2 else { return .unexpected }
        switch self {
        case .version:
            guard bytes[0] == 9, bytes.count == 20 else { return .unexpected }
            func triple(_ start: Int) -> String {
                bytes[start..<(start + 3)].map(String.init).joined(separator: ".")
            }
            return .version(api: triple(2), firmware: triple(5), bootloader: triple(8), btStack: triple(11))
        case .battery:
            guard bytes[0] == 0x0d, bytes.count == 4, bytes[2] <= 100 else { return .unexpected }
            return .battery(level: bytes[2], state: bytes[3])
        }
    }
}

// Bluetooth Heart Rate Service 1.0, section 3.1. Values use little-endian order.
// RR intervals are in 1/1024 seconds. Preserve the raw units when available.
struct HeartMeasurement: Encodable {
    let type = "heart_rate"
    let timestamp: Double
    let bpm: Int
    let contact: Bool?
    let energyKJ: Int?
    let rrTicks: [Int]?

    init?(_ data: Data, timestamp: Double) {
        let bytes = Array(data)
        guard let flags = bytes.first, flags & 0xe0 == 0 else { return nil }
        var offset = 1
        func read(_ width: Int) -> Int? {
            guard offset + width <= bytes.count else { return nil }
            defer { offset += width }
            let low = Int(bytes[offset])
            return width == 1 ? low : low | (Int(bytes[offset + 1]) << 8)
        }

        guard let rate = read(flags & 1 == 0 ? 1 : 2) else { return nil }
        self.timestamp = timestamp
        bpm = rate
        contact = flags & 4 == 0 ? nil : flags & 2 != 0
        if flags & 8 != 0 {
            guard let energy = read(2) else { return nil }
            energyKJ = energy
        } else {
            energyKJ = nil
        }
        if flags & 16 != 0 {
            var intervals = [Int]()
            while let interval = read(2) { intervals.append(interval) }
            guard !intervals.isEmpty else { return nil }
            rrTicks = intervals
        } else {
            rrTicks = nil
        }
        guard offset == bytes.count else { return nil }
    }
}

enum Probe: Equatable {
    case inspect, heartRate(Int, wait: Bool, decode: Bool), info
}

enum ScanMode: Equatable {
    case bridge
    case timed(Double)
    case targeted(String, Probe)

    init?(_ args: [String]) {
        if args.isEmpty { self = .bridge; return }
        let wait = args.count == 4 && args.last == "--wait"
        guard args.count == 2 || ((args.count == 3 || wait) && ["--heart-rate", "--bpm"].contains(args[0])) else { return nil }
        if args[0] == "--duration" {
            guard let seconds = Double(args[1]), seconds.isFinite, seconds > 0 else { return nil }
            self = .timed(seconds)
            return
        }
        let frame = args[1].lowercased()
        guard frame.hasPrefix("b202"), frame.utf8.count == 12, frame.allSatisfy({ $0.isHexDigit }) else { return nil }
        switch args[0] {
        case "--inspect": self = .targeted(frame, .inspect)
        case "--info": self = .targeted(frame, .info)
        case "--heart-rate", "--bpm":
            guard let seconds = Int(args.count >= 3 ? args[2] : "60"), (1...3600).contains(seconds) else { return nil }
            self = .targeted(frame, .heartRate(seconds, wait: wait, decode: args[0] == "--bpm"))
        default: return nil
        }
    }

    var timeout: Double? {
        switch self {
        case .bridge: return nil
        case .timed(let seconds): return seconds
        case .targeted(_, .heartRate(let seconds, let wait, _)): return (wait ? 390 : 90) + Double(seconds)
        case .targeted: return 90
        }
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

    // One-shot probes require a fresh, exact match and never use the bridge's tag.
    private let targetFrame: String?
    private let probe: Probe?
    private let ouraWriteUUID = CBUUID(string: "98ED0002-A541-11E4-B6A0-0002A5D5C51B")
    private var infoWriter: CBCharacteristic?
    private var pendingQuery: InfoQuery?
    private var infoFinished = false
    private let heartService = CBUUID(string: "180D")
    private let measurement = CBUUID(string: "2A37")
    private let location = CBUUID(string: "2A38")
    private var packets = 0
    private var windowEndMs: Double?
    private var pendingServices = Set<ObjectIdentifier>()
    private var probeComplete = false

    init(mode: ScanMode) {
        if case let .targeted(frame, action) = mode {
            targetFrame = frame
            probe = action
        } else {
            targetFrame = nil
            probe = nil
        }
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: queue, options: [
            CBCentralManagerOptionShowPowerAlertKey: false
        ])
    }

    private func nowMs() -> Double {
        Date().timeIntervalSince1970 * 1000
    }

    private func emit(_ event: some Encodable) {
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
            id: probe == nil ? id : nil,
            name: probe == nil ? name : nil,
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
        guard targetFrame == nil else { return }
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

        if targetFrame != nil {
            switch central.state {
            case .poweredOn:
                central.scanForPeripherals(withServices: [ouraServiceUUID], options: [
                    CBCentralManagerScanOptionAllowDuplicatesKey: true
                ])
            case .unauthorized, .unsupported, .poweredOff: exit(1)
            default: break
            }
            return
        }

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
        if targetFrame == nil { peripherals[pid] = peripheral }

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
        if let targetFrame {
            guard connectingPeripheral == nil, connectable == true, mfgHex == targetFrame,
                  serviceUUIDs?.contains(ouraServiceUUID.uuidString) == true else { return }
            central.stopScan()
            connectingPeripheral = peripheral
            peripheral.delegate = self
            emitSimple(type: "gatt_status", status: "connecting", message: "RSSI \(RSSI.intValue) dBm")
            central.connect(peripheral, options: nil)
            queue.asyncAfter(deadline: .now() + 40) { [self] in
                guard peripheral.state == .connecting else { return }
                emitSimple(type: "gatt_error", error: "Connection timed out")
                centralManager.cancelPeripheralConnection(peripheral)
                exit(1)
            }
            return
        }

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
        switch probe {
        case .heartRate: peripheral.discoverServices([heartService])
        case .inspect: peripheral.discoverServices(nil)
        case .info, nil: peripheral.discoverServices([ouraServiceUUID])
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let pid = peripheral.identifier.uuidString
        emitSimple(type: "gatt_status", id: pid, name: peripheral.name, status: "failed", error: error?.localizedDescription)
        if targetFrame != nil { exit(1) }
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: true
        ])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let pid = peripheral.identifier.uuidString
        characteristics.removeValue(forKey: pid)
        emitSimple(type: "gatt_status", id: pid, name: peripheral.name, status: "disconnected", error: error?.localizedDescription)
        if targetFrame != nil { exit(probeComplete && error == nil ? 0 : 1) }
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: true
        ])
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let pid = peripheral.identifier.uuidString
        if let error = error {
            emitSimple(type: "gatt_error", id: pid, error: "discoverServices: \(error.localizedDescription)")
            if targetFrame != nil { centralManager.cancelPeripheralConnection(peripheral) }
            return
        }
        let services = peripheral.services ?? []
        if case .info = probe {
            guard let service = services.first(where: { $0.uuid == ouraServiceUUID }) else {
                finishInfo(peripheral, error: "Oura service unavailable")
                return
            }
            peripheral.discoverCharacteristics([ouraWriteUUID, ouraNotifyUUID], for: service)
            return
        }
        if case .heartRate = probe {
            guard let service = services.first(where: { $0.uuid == heartService }) else {
                emitSimple(type: "gatt_error", error: "Heart Rate Service unavailable")
                centralManager.cancelPeripheralConnection(peripheral)
                return
            }
            peripheral.discoverCharacteristics([location, measurement], for: service)
            return
        }
        if targetFrame != nil {
            pendingServices = Set(services.map(ObjectIdentifier.init))
            if services.isEmpty {
                emitSimple(type: "gatt_error", error: "No services found")
                centralManager.cancelPeripheralConnection(peripheral)
                return
            }
        }
        for svc in services {
            emitSimple(type: "gatt_service", id: pid, serviceUUID: svc.uuid.uuidString)
            peripheral.discoverCharacteristics(nil, for: svc)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let pid = peripheral.identifier.uuidString
        if let error = error {
            emitSimple(type: "gatt_error", id: pid, serviceUUID: service.uuid.uuidString, error: "discoverCharacteristics: \(error.localizedDescription)")
            if targetFrame != nil { centralManager.cancelPeripheralConnection(peripheral) }
            return
        }
        let chars = service.characteristics ?? []
        if case .info = probe {
            guard service.uuid == ouraServiceUUID,
                  let writer = chars.first(where: { $0.uuid == ouraWriteUUID && $0.properties.contains(.write) }),
                  let reader = chars.first(where: { $0.uuid == ouraNotifyUUID && $0.properties.contains(.notify) }) else {
                finishInfo(peripheral, error: "Oura command characteristics unavailable")
                return
            }
            infoWriter = writer
            peripheral.setNotifyValue(true, for: reader)
            return
        }
        if case .heartRate = probe {
            guard service.uuid == heartService,
                  let hr = chars.first(where: { $0.uuid == measurement && $0.properties.contains(.notify) }) else {
                emitSimple(type: "gatt_error", error: "Heart Rate Measurement unavailable")
                centralManager.cancelPeripheralConnection(peripheral)
                return
            }
            if let body = chars.first(where: { $0.uuid == location && $0.properties.contains(.read) }) {
                peripheral.readValue(for: body)
            }
            peripheral.setNotifyValue(true, for: hr)
            return
        }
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
            if targetFrame == nil && ch.uuid == ouraNotifyUUID {
                peripheral.setNotifyValue(true, for: ch)
            }
        }
        if targetFrame != nil, pendingServices.remove(ObjectIdentifier(service)) != nil, pendingServices.isEmpty {
            probeComplete = true
            centralManager.cancelPeripheralConnection(peripheral)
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
        if case .info = probe {
            guard error == nil, characteristic.isNotifying, characteristic.uuid == ouraNotifyUUID else {
                finishInfo(peripheral, error: "Oura notification subscription failed")
                return
            }
            if pendingQuery == nil { sendInfo(.version, to: peripheral) }
            return
        }
        if case .heartRate(let seconds, let wait, _) = probe {
            guard error == nil, characteristic.isNotifying else {
                centralManager.cancelPeripheralConnection(peripheral)
                return
            }
            if wait {
                emitSimple(type: "heart_rate_ready", message: "Wear the ring and press Return to begin")
                DispatchQueue.global().async { [self] in
                    let ready = readLine() == ""
                    queue.async { [self] in
                        guard ready else {
                            emitSimple(type: "gatt_error", error: "Confirmation missing")
                            centralManager.cancelPeripheralConnection(peripheral)
                            return
                        }
                        startWindow(seconds, peripheral)
                    }
                }
            } else {
                startWindow(seconds, peripheral)
            }
        }
    }

    private func startWindow(_ seconds: Int, _ peripheral: CBPeripheral) {
        windowEndMs = nowMs() + Double(seconds) * 1000
        packets = 0
        emitSimple(type: "heart_rate_start", message: "\(seconds)s")
        queue.asyncAfter(wallDeadline: .now() + .seconds(seconds)) { [self] in
            windowEndMs = nil
            emitSimple(type: "heart_rate_summary", message: "Measurement packets: \(packets) in \(seconds)s")
            probeComplete = true
            centralManager.cancelPeripheralConnection(peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if case .info = probe {
            guard error == nil, characteristic.uuid == ouraNotifyUUID,
                  let query = pendingQuery, let data = characteristic.value else {
                finishInfo(peripheral, error: "Unexpected Oura notification")
                return
            }
            receiveInfo(query, data: data, from: peripheral)
            return
        }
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
        if case .heartRate(_, _, let decode) = probe, characteristic.uuid == measurement {
            let received = nowMs()
            guard let windowEndMs, received < windowEndMs else { return }
            packets += 1
            if !decode {
                emitSimple(type: "heart_rate_packet", message: "\(data.count) bytes")
            } else if let reading = HeartMeasurement(data, timestamp: received) {
                emit(reading)
            } else {
                emitSimple(type: "gatt_error", error: "Malformed Heart Rate Measurement (\(data.count) bytes)")
            }
            return
        }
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
            if case .info = probe {
                finishInfo(peripheral, error: error.localizedDescription)
                return
            }
            emitSimple(
                type: "gatt_error",
                id: pid,
                serviceUUID: characteristic.service?.uuid.uuidString,
                characteristicUUID: characteristic.uuid.uuidString,
                error: "write: \(error.localizedDescription)"
            )
        }
    }

    private func sendInfo(_ query: InfoQuery, to peripheral: CBPeripheral) {
        guard !infoFinished, let writer = infoWriter else { return }
        pendingQuery = query
        emitSimple(type: "info_request", status: query.rawValue)
        peripheral.writeValue(query.request, for: writer, type: .withResponse)
        queue.asyncAfter(deadline: .now() + 8) { [self] in
            if pendingQuery == query { finishInfo(peripheral, error: "No reply to \(query.rawValue)") }
        }
    }

    private func receiveInfo(_ query: InfoQuery, data: Data, from peripheral: CBPeripheral) {
        guard !infoFinished else { return }
        switch query.decode(data) {
        case let .version(api, firmware, bootloader, btStack):
            emitSimple(type: "ring_version", message: "API \(api), firmware \(firmware), bootloader \(bootloader), Bluetooth \(btStack)")
            sendInfo(.battery, to: peripheral)
        case let .battery(level, state):
            emitSimple(type: "ring_battery", message: "Level \(level)%, charge state \(state)")
            finishInfo(peripheral)
        case .authenticationRequired:
            emitSimple(type: "info_result", status: "authentication_required", message: query.rawValue)
            finishInfo(peripheral)
        case .unexpected:
            finishInfo(peripheral, error: "Unexpected \(query.rawValue) reply (\(data.count) bytes)")
        }
    }

    private func finishInfo(_ peripheral: CBPeripheral, error: String? = nil) {
        guard !infoFinished else { return }
        infoFinished = true
        pendingQuery = nil
        probeComplete = error == nil
        if let error { emitSimple(type: "gatt_error", error: error) }
        centralManager.cancelPeripheralConnection(peripheral)
    }
}

#if !PROBE_TESTS
guard let mode = ScanMode(Array(CommandLine.arguments.dropFirst())) else {
    fputs("Usage: ble-scanner [--duration SECONDS | --inspect B202xxxxxxxx | --info B202xxxxxxxx | (--heart-rate | --bpm) B202xxxxxxxx [SECONDS [--wait]]]\n", stderr)
    exit(2)
}

let scanner = BLEScanner(mode: mode)

// Background thread reading JSON commands from stdin
if mode == .bridge {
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

if let duration = mode.timeout {
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
        if case .targeted = mode {
            fputs("Inspection timed out. Check the latest advertisement and Bluetooth access.\n", stderr)
            exit(1)
        }
        exit(0)
    }
}

RunLoop.main.run()
#endif
