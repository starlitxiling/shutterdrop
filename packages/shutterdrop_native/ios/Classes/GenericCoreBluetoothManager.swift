import CoreBluetooth
import CoreLocation
import Foundation

/// Generic CoreBluetooth + CoreLocation companion bridge supporting multi-brand
/// camera GATT services (e.g. Nikon `0xDE00`, Canon `0x00020000`, Sony `0xCC00`).
final class GenericCoreBluetoothManager: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, CLLocationManagerDelegate {
    private static let defaultWifiControlUuid = "00002003-3dd4-4255-8d62-6dc7b9bd5561"
    private static let nikonCompanyId = 0x0399
    private static let sonyCompanyId = 0x012D
    private static let canonCompanyId = 0x01A9

    private let emitEvent: ([String: Any]) -> Void
    private lazy var central = CBCentralManager(delegate: self, queue: nil)
    private lazy var locationManager = CLLocationManager()

    private var discovered: [String: CBPeripheral] = [:]
    private var connectedPeripheral: CBPeripheral?
    private var targetServiceFilter: CBUUID?
    private var characteristicsByUuid: [String: CBCharacteristic] = [:]
    private var pendingConnectCompletion: ((Bool) -> Void)?
    private var pendingServiceDiscoveryCount = 0
    private var serviceDiscoveryHadError = false
    private var pendingReadCompletions: [String: (Data?) -> Void] = [:]
    private var pendingWriteCompletions: [String: [(Bool) -> Void]] = [:]
    private var pendingNotifyCompletions: [String: (Bool) -> Void] = [:]
    private var gpsSyncEnabled = false

    init(emitEvent: @escaping ([String: Any]) -> Void) {
        self.emitEvent = emitEvent
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func startScan(serviceUuid: String?) {
        _ = central
        targetServiceFilter = serviceUuid.flatMap { $0.isEmpty ? nil : CBUUID(string: $0) }
        if central.state == .poweredOn {
            let services = targetServiceFilter.map { [$0] }
            central.scanForPeripherals(withServices: services, options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: false,
            ])
        }
    }

    func stopScan() {
        central.stopScan()
    }

    func connect(deviceId: String, serviceUuid: String?, completion: @escaping (Bool) -> Void) {
        guard let peripheral = discovered[deviceId] else {
            completion(false)
            return
        }
        failAllPendingCallbacks()
        targetServiceFilter = serviceUuid.flatMap { $0.isEmpty ? nil : CBUUID(string: $0) }
        pendingConnectCompletion = completion
        pendingServiceDiscoveryCount = 0
        serviceDiscoveryHadError = false
        characteristicsByUuid.removeAll()
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func disconnect() {
        if let p = connectedPeripheral {
            central.cancelPeripheralConnection(p)
        }
        connectedPeripheral = nil
        characteristicsByUuid.removeAll()
        pendingServiceDiscoveryCount = 0
        serviceDiscoveryHadError = false
        failAllPendingCallbacks()
    }

    func enableSubscription(
        characteristicUuid: String,
        indication: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        _ = indication
        let key = characteristicUuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let peripheral = connectedPeripheral,
              let ch = characteristicsByUuid[key] else {
            completion(false)
            return
        }
        let prev = pendingNotifyCompletions.removeValue(forKey: key)
        prev?(false)
        pendingNotifyCompletions[key] = completion
        peripheral.setNotifyValue(true, for: ch)
    }

    func writeCharacteristic(
        serviceUuid: String,
        characteristicUuid: String,
        data: Data,
        completion: @escaping (Bool) -> Void
    ) {
        _ = serviceUuid
        let key = characteristicUuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let peripheral = connectedPeripheral,
              let ch = characteristicsByUuid[key] else {
            completion(false)
            return
        }
        let writeType: CBCharacteristicWriteType = ch.properties.contains(.write) ? .withResponse : .withoutResponse
        emitEvent([
            "type": "ble_gatt_log",
            "direction": "TX",
            "characteristicUuid": key,
            "bytes": [UInt8](data).map { Int($0) },
            "note": "Write dispatched (\(data.count) bytes)",
        ])
        if writeType == .withResponse {
            pendingWriteCompletions[key, default: []].append(completion)
            peripheral.writeValue(data, for: ch, type: .withResponse)
        } else {
            peripheral.writeValue(data, for: ch, type: .withoutResponse)
            completion(true)
        }
    }

    func readCharacteristic(
        serviceUuid: String,
        characteristicUuid: String,
        completion: @escaping (Data?) -> Void
    ) {
        _ = serviceUuid
        let key = characteristicUuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let peripheral = connectedPeripheral,
              let ch = characteristicsByUuid[key] else {
            completion(nil)
            return
        }
        let prev = pendingReadCompletions.removeValue(forKey: key)
        prev?(nil)
        pendingReadCompletions[key] = completion
        peripheral.readValue(for: ch)
    }

    func setGpsSyncEnabled(_ enabled: Bool) {
        gpsSyncEnabled = enabled
        if enabled {
            locationManager.requestWhenInUseAuthorization()
            locationManager.startUpdatingLocation()
        } else {
            locationManager.stopUpdatingLocation()
        }
    }

    func triggerWifiWakeup(
        characteristicUuid: String?,
        data: Data? = nil,
        completion: @escaping (Bool) -> Void
    ) {
        let targetUuid = (characteristicUuid?.isEmpty == false ? characteristicUuid : nil)
            ?? Self.defaultWifiControlUuid
        let payload = data ?? Data([0x01, 0x00])
        if payload.isEmpty {
            completion(false)
            return
        }
        writeCharacteristic(
            serviceUuid: "",
            characteristicUuid: targetUuid,
            data: payload,
            completion: completion
        )
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            emitEvent(["type": "ble_state", "state": "poweredOn"])
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let id = peripheral.identifier.uuidString
        let rawName = (peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty)
            ?? ((advertisementData[CBAdvertisementDataLocalNameKey] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty)

        var matchedCompanyId: Int?
        var matchedMfgBytes: [Int]?
        var fallbackCameraName: String?

        if let rawMfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
           rawMfg.count >= 2 {
            let companyId = Int(rawMfg[0]) | (Int(rawMfg[1]) << 8)
            let stripped = rawMfg.count > 2 ? Data(rawMfg.dropFirst(2)) : Data()
            if companyId == Self.nikonCompanyId {
                matchedCompanyId = companyId
                matchedMfgBytes = [UInt8](stripped).map { Int($0) }
                fallbackCameraName = "Nikon Camera"
            } else if companyId == Self.sonyCompanyId,
                      stripped.count >= 2,
                      stripped[0] == 0x03,
                      stripped[1] == 0x00 {
                matchedCompanyId = companyId
                matchedMfgBytes = [UInt8](stripped).map { Int($0) }
                fallbackCameraName = "Sony Camera"
            } else if companyId == Self.canonCompanyId {
                matchedCompanyId = companyId
                matchedMfgBytes = [UInt8](stripped).map { Int($0) }
                fallbackCameraName = "Canon Camera"
            }
        }

        let isCamera = matchedCompanyId != nil || Self.isCameraDeviceName(rawName)
        guard let displayName = rawName ?? fallbackCameraName else {
            return
        }

        discovered[id] = peripheral
        var payload: [String: Any] = [
            "type": "ble_device_found",
            "deviceId": id,
            "name": displayName,
            "rssi": RSSI.intValue,
            "bonded": false,
            "isCamera": isCamera,
            "fromLiveScan": true,
        ]
        if let companyId = matchedCompanyId, let mfgBytes = matchedMfgBytes {
            payload["manufacturerCompanyId"] = companyId
            payload["manufacturerData"] = mfgBytes
        }
        emitEvent(payload)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectedPeripheral = peripheral
        let services = targetServiceFilter.map { [$0] }
        peripheral.discoverServices(services)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let cb = pendingConnectCompletion
        pendingConnectCompletion = nil
        cb?(false)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if connectedPeripheral?.identifier == peripheral.identifier {
            connectedPeripheral = nil
            characteristicsByUuid.removeAll()
            pendingServiceDiscoveryCount = 0
            serviceDiscoveryHadError = false
            failAllPendingCallbacks()
            emitEvent(["type": "ble_state", "state": "disconnected"])
        }
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services else {
            let cb = pendingConnectCompletion
            pendingConnectCompletion = nil
            cb?(false)
            return
        }
        if services.isEmpty {
            let cb = pendingConnectCompletion
            pendingConnectCompletion = nil
            cb?(true)
            return
        }
        pendingServiceDiscoveryCount = services.count
        serviceDiscoveryHadError = false
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for ch in service.characteristics ?? [] {
            characteristicsByUuid[ch.uuid.uuidString.lowercased()] = ch
        }
        if error != nil {
            serviceDiscoveryHadError = true
        }
        pendingServiceDiscoveryCount -= 1
        if pendingServiceDiscoveryCount <= 0 {
            pendingServiceDiscoveryCount = 0
            let cb = pendingConnectCompletion
            pendingConnectCompletion = nil
            cb?(!serviceDiscoveryHadError)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let key = characteristic.uuid.uuidString.lowercased()
        let ok = error == nil && characteristic.isNotifying
        if ok {
            emitEvent([
                "type": "ble_gatt_log",
                "direction": "TX",
                "characteristicUuid": key,
                "bytes": [],
                "note": "CCCD enabled",
            ])
        }
        if let cb = pendingNotifyCompletions.removeValue(forKey: key) {
            cb(ok)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let key = characteristic.uuid.uuidString.lowercased()
        let ok = error == nil
        emitEvent([
            "type": "ble_gatt_log",
            "direction": "TX",
            "characteristicUuid": key,
            "bytes": [],
            "note": ok ? "Write completed" : "Write failed: \(error?.localizedDescription ?? "error")",
        ])
        if var queue = pendingWriteCompletions[key], !queue.isEmpty {
            let cb = queue.removeFirst()
            if queue.isEmpty {
                pendingWriteCompletions.removeValue(forKey: key)
            } else {
                pendingWriteCompletions[key] = queue
            }
            cb(ok)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let key = characteristic.uuid.uuidString.lowercased()
        let data = characteristic.value
        let intBytes = data.map { [UInt8]($0).map { Int($0) } } ?? []
        if data != nil {
            emitEvent([
                "type": "ble_gatt_log",
                "direction": "RX",
                "characteristicUuid": key,
                "bytes": intBytes,
                "note": "Characteristic value updated",
            ])
        }
        if let cb = pendingReadCompletions.removeValue(forKey: key) {
            cb(error == nil ? data : nil)
        } else if error == nil, data != nil {
            emitEvent([
                "type": "ble_characteristic_changed",
                "characteristicUuid": key,
                "bytes": intBytes,
            ])
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard gpsSyncEnabled, let loc = locations.last else { return }
        emitEvent([
            "type": "location_update",
            "latitude": loc.coordinate.latitude,
            "longitude": loc.coordinate.longitude,
            "altitudeMeters": loc.altitude,
            "timestampMs": Int(loc.timestamp.timeIntervalSince1970 * 1000),
        ])
    }

    // MARK: - Helpers

    private func failAllPendingCallbacks() {
        let connectCb = pendingConnectCompletion
        pendingConnectCompletion = nil
        connectCb?(false)

        let reads = pendingReadCompletions
        pendingReadCompletions.removeAll()
        for (_, cb) in reads {
            cb(nil)
        }

        let writes = pendingWriteCompletions
        pendingWriteCompletions.removeAll()
        for (_, list) in writes {
            for cb in list {
                cb(false)
            }
        }

        let notifies = pendingNotifyCompletions
        pendingNotifyCompletions.removeAll()
        for (_, cb) in notifies {
            cb(false)
        }
    }

    private static func isCameraDeviceName(_ name: String?) -> Bool {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return false
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("z_") || lower.hasPrefix("z ") {
            return true
        }
        return ["nikon", "eos", "ilce", "fuji", "x2d"].contains { lower.contains($0) }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
