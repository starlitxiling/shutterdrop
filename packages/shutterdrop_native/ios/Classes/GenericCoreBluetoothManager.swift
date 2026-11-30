import CoreBluetooth
import CoreLocation
import Foundation

/// Generic CoreBluetooth + CoreLocation companion bridge supporting multi-brand
/// camera GATT services (e.g. Nikon `0xDE00` or generic BLE scan).
final class GenericCoreBluetoothManager: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, CLLocationManagerDelegate {
    private static let defaultWifiControlUuid = "00002003-3dd4-4255-8d62-6dc7b9bd5561"

    private let emitEvent: ([String: Any]) -> Void
    private lazy var central = CBCentralManager(delegate: self, queue: nil)
    private lazy var locationManager = CLLocationManager()

    private var discovered: [String: CBPeripheral] = [:]
    private var connectedPeripheral: CBPeripheral?
    private var targetServiceFilter: CBUUID?
    private var characteristicsByUuid: [String: CBCharacteristic] = [:]
    private var pendingConnectCompletion: ((Bool) -> Void)?
    private var pendingReadCompletions: [String: (Data?) -> Void] = [:]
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
        targetServiceFilter = serviceUuid.flatMap { $0.isEmpty ? nil : CBUUID(string: $0) }
        pendingConnectCompletion = completion
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func disconnect() {
        if let p = connectedPeripheral {
            central.cancelPeripheralConnection(p)
        }
        connectedPeripheral = nil
        characteristicsByUuid.removeAll()
    }

    func writeCharacteristic(
        serviceUuid: String,
        characteristicUuid: String,
        data: Data,
        completion: @escaping (Bool) -> Void
    ) {
        let key = characteristicUuid.lowercased()
        guard let peripheral = connectedPeripheral,
              let ch = characteristicsByUuid[key] else {
            completion(false)
            return
        }
        let writeType: CBCharacteristicWriteType = ch.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(data, for: ch, type: writeType)
        emitEvent([
            "type": "ble_gatt_log",
            "direction": "TX",
            "characteristicUuid": key,
            "bytes": [UInt8](data),
            "note": "Wrote \(data.count) bytes",
        ])
        completion(true)
    }

    func readCharacteristic(
        serviceUuid: String,
        characteristicUuid: String,
        completion: @escaping (Data?) -> Void
    ) {
        let key = characteristicUuid.lowercased()
        guard let peripheral = connectedPeripheral,
              let ch = characteristicsByUuid[key] else {
            completion(nil)
            return
        }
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

    func triggerWifiWakeup(characteristicUuid: String?, completion: @escaping (Bool) -> Void) {
        let key = (characteristicUuid ?? Self.defaultWifiControlUuid).lowercased()
        guard let peripheral = connectedPeripheral,
              let ch = characteristicsByUuid[key] else {
            completion(false)
            return
        }
        let payload = Data([0x01, 0x00])
        peripheral.writeValue(payload, for: ch, type: .withResponse)
        emitEvent([
            "type": "ble_gatt_log",
            "direction": "TX",
            "characteristicUuid": key,
            "bytes": [0x01, 0x00],
            "note": "Wi-Fi wakeup probe",
        ])
        completion(true)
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
        discovered[id] = peripheral
        emitEvent([
            "type": "ble_device_found",
            "deviceId": id,
            "name": peripheral.name ?? "Camera BLE",
            "rssi": RSSI.intValue,
        ])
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

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services else {
            let cb = pendingConnectCompletion
            pendingConnectCompletion = nil
            cb?(false)
            return
        }
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for ch in service.characteristics ?? [] {
            characteristicsByUuid[ch.uuid.uuidString.lowercased()] = ch
        }
        let cb = pendingConnectCompletion
        pendingConnectCompletion = nil
        cb?(error == nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let key = characteristic.uuid.uuidString.lowercased()
        let data = characteristic.value
        if let bytes = data {
            emitEvent([
                "type": "ble_gatt_log",
                "direction": "RX",
                "characteristicUuid": key,
                "bytes": [UInt8](bytes),
                "note": "Characteristic value updated",
            ])
        }
        if let cb = pendingReadCompletions.removeValue(forKey: key) {
            cb(error == nil ? data : nil)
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
}
