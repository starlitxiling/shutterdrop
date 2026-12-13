import CoreBluetooth
import CoreLocation
import Foundation

/// Generic CoreBluetooth + CoreLocation companion bridge supporting multi-brand
/// camera GATT services (e.g. Nikon `0xDE00`, Canon `0x00020000`, Sony `0xCC00`).
final class GenericCoreBluetoothManager: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, CLLocationManagerDelegate {
    private static let defaultWifiControlUuid = "00002005-3dd4-4255-8d62-6dc7b9bd5561"
    private static let nikonCompanyId = 0x0399
    private static let sonyCompanyId = 0x012D
    private static let canonCompanyId = 0x01A9
    private static let gattOpTimeoutSeconds: TimeInterval = 8.0

    private struct PendingConnectRequest {
        let deviceId: String
        let serviceUuid: String?
        let deepSleepWakePulse: Bool
        let completion: (Bool) -> Void
        let timer: DispatchWorkItem
    }

    private let emitEvent: ([String: Any]) -> Void
    private lazy var central = CBCentralManager(delegate: self, queue: nil)
    private lazy var locationManager = CLLocationManager()

    private var discovered: [String: CBPeripheral] = [:]
    private var connectedPeripheral: CBPeripheral?
    private var targetServiceFilter: CBUUID?
    private var pendingScanRequested = false
    private var characteristicsByUuid: [String: CBCharacteristic] = [:]
    private var pendingConnectRequest: PendingConnectRequest?
    private var pendingConnectCompletion: ((Bool) -> Void)?
    private var pendingDeepSleepWakePulse = false
    private var deepSleepPulseConnected = false
    private var deepSleepPulseWorkItem: DispatchWorkItem?
    private var pendingServiceDiscoveryCount = 0
    private var serviceDiscoveryHadError = false
    private var pendingReadCompletions: [String: (completion: (Data?) -> Void, timer: DispatchWorkItem)] = [:]
    private var pendingWriteCompletions: [String: [(completion: (Bool) -> Void, timer: DispatchWorkItem)]] = [:]
    private var pendingNotifyCompletions: [String: (completion: (Bool) -> Void, timer: DispatchWorkItem)] = [:]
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
        pendingScanRequested = true
        if central.state == .poweredOn {
            // Do not pass withServices so Nikon 0x0399 / Sony 0x012D / Canon 0x01A9
            // standby manufacturer-data advertisements are never hardware-filtered out.
            central.scanForPeripherals(withServices: nil, options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: false,
            ])
        }
    }

    func stopScan() {
        pendingScanRequested = false
        if central.state == .poweredOn {
            central.stopScan()
        }
    }

    func connect(
        deviceId: String,
        serviceUuid: String?,
        deepSleepWakePulse: Bool = false,
        completion: @escaping (Bool) -> Void
    ) {
        let state = central.state
        failAllPendingCallbacks()
        if state == .unknown || state == .resetting {
            let timeoutWork = DispatchWorkItem { [weak self] in
                guard let self = self, let req = self.pendingConnectRequest else { return }
                self.pendingConnectRequest = nil
                req.completion(false)
            }
            pendingConnectRequest = PendingConnectRequest(
                deviceId: deviceId,
                serviceUuid: serviceUuid,
                deepSleepWakePulse: deepSleepWakePulse,
                completion: completion,
                timer: timeoutWork
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.gattOpTimeoutSeconds, execute: timeoutWork)
            return
        }
        guard state == .poweredOn else {
            completion(false)
            return
        }
        performConnect(
            deviceId: deviceId,
            serviceUuid: serviceUuid,
            deepSleepWakePulse: deepSleepWakePulse,
            completion: completion
        )
    }

    private func performConnect(
        deviceId: String,
        serviceUuid: String?,
        deepSleepWakePulse: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        var resolvedPeripheral = discovered[deviceId]
        if resolvedPeripheral == nil, let uuid = UUID(uuidString: deviceId) {
            if let retrieved = central.retrievePeripherals(withIdentifiers: [uuid]).first {
                discovered[deviceId] = retrieved
                resolvedPeripheral = retrieved
            }
        }
        guard let peripheral = resolvedPeripheral else {
            completion(false)
            return
        }
        deepSleepPulseWorkItem?.cancel()
        deepSleepPulseWorkItem = nil
        pendingDeepSleepWakePulse = deepSleepWakePulse
        deepSleepPulseConnected = false
        targetServiceFilter = serviceUuid.flatMap { $0.isEmpty ? nil : CBUUID(string: $0) }
        pendingConnectCompletion = completion
        pendingServiceDiscoveryCount = 0
        serviceDiscoveryHadError = false
        characteristicsByUuid.removeAll()
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func disconnect() {
        deepSleepPulseWorkItem?.cancel()
        deepSleepPulseWorkItem = nil
        pendingDeepSleepWakePulse = false
        deepSleepPulseConnected = false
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
        if let prev = pendingNotifyCompletions.removeValue(forKey: key) {
            prev.timer.cancel()
            prev.completion(false)
        }
        let timeoutWork = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if let timedOut = self.pendingNotifyCompletions.removeValue(forKey: key) {
                timedOut.completion(false)
            }
        }
        pendingNotifyCompletions[key] = (completion: completion, timer: timeoutWork)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.gattOpTimeoutSeconds, execute: timeoutWork)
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
            let timeoutWork = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                guard var queue = self.pendingWriteCompletions[key], !queue.isEmpty else { return }
                let head = queue.removeFirst()
                if queue.isEmpty {
                    self.pendingWriteCompletions.removeValue(forKey: key)
                } else {
                    self.pendingWriteCompletions[key] = queue
                }
                head.completion(false)
            }
            pendingWriteCompletions[key, default: []].append((completion: completion, timer: timeoutWork))
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.gattOpTimeoutSeconds, execute: timeoutWork)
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
        if let prev = pendingReadCompletions.removeValue(forKey: key) {
            prev.timer.cancel()
            prev.completion(nil)
        }
        let timeoutWork = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if let timedOut = self.pendingReadCompletions.removeValue(forKey: key) {
                timedOut.completion(nil)
            }
        }
        pendingReadCompletions[key] = (completion: completion, timer: timeoutWork)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.gattOpTimeoutSeconds, execute: timeoutWork)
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
        let payload = (data?.isEmpty == false ? data : nil) ?? Data([0x01])
        writeCharacteristic(
            serviceUuid: "",
            characteristicUuid: targetUuid,
            data: payload,
            completion: completion
        )
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            emitEvent(["type": "ble_state", "state": "poweredOn"])
            if pendingScanRequested {
                central.scanForPeripherals(withServices: nil, options: [
                    CBCentralManagerScanOptionAllowDuplicatesKey: false,
                ])
            }
            if let req = pendingConnectRequest {
                pendingConnectRequest = nil
                req.timer.cancel()
                performConnect(
                    deviceId: req.deviceId,
                    serviceUuid: req.serviceUuid,
                    deepSleepWakePulse: req.deepSleepWakePulse,
                    completion: req.completion
                )
            }
        case .poweredOff, .unauthorized, .unsupported:
            if let req = pendingConnectRequest {
                pendingConnectRequest = nil
                req.timer.cancel()
                req.completion(false)
            }
            failAllPendingCallbacks()
        case .unknown, .resetting:
            break
        @unknown default:
            break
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
        if pendingDeepSleepWakePulse {
            deepSleepPulseConnected = true
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.deepSleepPulseWorkItem = nil
                central.cancelPeripheralConnection(peripheral)
            }
            deepSleepPulseWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
            return
        }
        // Discover all services so Canon dual services (00010000 handshake + 00020000 Wi-Fi)
        // and Nikon/Sony services are all available regardless of targetServiceFilter.
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        deepSleepPulseWorkItem?.cancel()
        deepSleepPulseWorkItem = nil
        pendingDeepSleepWakePulse = false
        deepSleepPulseConnected = false
        let cb = pendingConnectCompletion
        pendingConnectCompletion = nil
        cb?(false)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if connectedPeripheral?.identifier == peripheral.identifier {
            if pendingDeepSleepWakePulse && deepSleepPulseConnected {
                deepSleepPulseWorkItem?.cancel()
                deepSleepPulseWorkItem = nil
                pendingDeepSleepWakePulse = false
                deepSleepPulseConnected = false
                connectedPeripheral = nil
                characteristicsByUuid.removeAll()
                let cb = pendingConnectCompletion
                pendingConnectCompletion = nil
                cb?(true)
                return
            }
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
        if let entry = pendingNotifyCompletions.removeValue(forKey: key) {
            entry.timer.cancel()
            entry.completion(ok)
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
            let entry = queue.removeFirst()
            entry.timer.cancel()
            if queue.isEmpty {
                pendingWriteCompletions.removeValue(forKey: key)
            } else {
                pendingWriteCompletions[key] = queue
            }
            entry.completion(ok)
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
        if let entry = pendingReadCompletions.removeValue(forKey: key) {
            entry.timer.cancel()
            entry.completion(error == nil ? data : nil)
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
        if let req = pendingConnectRequest {
            pendingConnectRequest = nil
            req.timer.cancel()
            req.completion(false)
        }

        let connectCb = pendingConnectCompletion
        pendingConnectCompletion = nil
        connectCb?(false)

        let reads = pendingReadCompletions
        pendingReadCompletions.removeAll()
        for (_, entry) in reads {
            entry.timer.cancel()
            entry.completion(nil)
        }

        let writes = pendingWriteCompletions
        pendingWriteCompletions.removeAll()
        for (_, list) in writes {
            for entry in list {
                entry.timer.cancel()
                entry.completion(false)
            }
        }

        let notifies = pendingNotifyCompletions
        pendingNotifyCompletions.removeAll()
        for (_, entry) in notifies {
            entry.timer.cancel()
            entry.completion(false)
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
