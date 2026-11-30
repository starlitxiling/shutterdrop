import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

class BleGpsController extends ChangeNotifier {
  BleGpsController({ShutterDropNative? native})
      : _native = native ?? ShutterDropNative.instance;

  final ShutterDropNative _native;
  StreamSubscription<NativeEvent>? _sub;

  bool _scanning = false;
  bool _connected = false;
  bool _simulatedBle = false;
  bool _gpsSyncEnabled = false;
  String? _connectedDeviceName;

  double _latitude = 35.6895;
  double _longitude = 139.6917;
  double _altitudeMeters = 42.3;
  DateTime? _lastPushTime;

  final List<NativeBleDevice> _discovered = [];
  final List<GattLogEntry> _logs = [];

  bool get isScanning => _scanning;
  bool get isConnected => _connected;
  bool get isSimulatedBle => _simulatedBle;
  bool get isGpsSyncEnabled => _gpsSyncEnabled;
  String? get connectedDeviceName => _connectedDeviceName;
  double get latitude => _latitude;
  double get longitude => _longitude;
  double get altitudeMeters => _altitudeMeters;
  DateTime? get lastPushTime => _lastPushTime;
  List<NativeBleDevice> get discovered => List.unmodifiable(_discovered);
  List<GattLogEntry> get logs => List.unmodifiable(_logs);

  String get formattedDms =>
      NikonBleCodec.formatDmsPair(_latitude, _longitude);

  Uint8List get latestTimePayload =>
      NikonBleCodec.encodeTimePayload(DateTime.now());

  Uint8List get latestGeoPayload => NikonBleCodec.encodeGeoPayload(
        latitude: _latitude,
        longitude: _longitude,
        altitudeMeters: _altitudeMeters,
        utcTime: DateTime.now().toUtc(),
      );

  void init() {
    _sub ??= _native.nativeEvents.listen(_onNativeEvent);
  }

  void _onNativeEvent(NativeEvent event) {
    if (event.type == 'ble_device_found') {
      final dev = NativeBleDevice.fromMap(event.payload);
      _discovered.removeWhere((d) => d.deviceId == dev.deviceId);
      _discovered.add(dev);
      notifyListeners();
    } else if (event.type == 'ble_gatt_log') {
      final rawBytes = (event.payload['bytes'] as List<Object?>?)
              ?.whereType<num>()
              .map((n) => n.toInt() & 0xFF)
              .toList(growable: false) ??
          const <int>[];
      _appendLog(
        direction: (event.payload['direction'] ?? 'INFO').toString(),
        uuid: (event.payload['characteristicUuid'] ?? '').toString(),
        payload: Uint8List.fromList(rawBytes),
        note: (event.payload['note'] ?? '').toString(),
      );
    } else if (event.type == 'location_update') {
      _latitude = (event.payload['latitude'] as num?)?.toDouble() ?? _latitude;
      _longitude =
          (event.payload['longitude'] as num?)?.toDouble() ?? _longitude;
      _altitudeMeters =
          (event.payload['altitudeMeters'] as num?)?.toDouble() ??
              _altitudeMeters;
      if (_gpsSyncEnabled && _connected) {
        unawaited(pushGeoOnce());
      } else {
        notifyListeners();
      }
    } else if (event.type == 'ble_state' &&
        event.payload['state'] == 'disconnected') {
      _connected = false;
      _connectedDeviceName = null;
      notifyListeners();
    }
  }

  Future<void> startScan({String? serviceUuid}) async {
    _discovered.clear();
    _scanning = true;
    _appendLog(
      direction: 'INFO',
      uuid: serviceUuid ?? NikonBleUuids.smartDeviceService,
      payload: Uint8List(0),
      note: 'Scanning nearby camera BLE companion services...',
    );
    notifyListeners();
    await _native.bleStartScan(serviceUuid: serviceUuid);
  }

  Future<void> stopScan() async {
    _scanning = false;
    await _native.bleStopScan();
    notifyListeners();
  }

  Future<void> connectSimulatedBle() async {
    _scanning = false;
    _simulatedBle = true;
    _connected = true;
    _connectedDeviceName = 'Nikon Z 5 (BLE 模拟配对)';
    final idBytes = NikonBleCodec.buildDeviceNamePayload('ShutterDrop_App');
    _appendLog(
      direction: 'TX',
      uuid: NikonBleUuids.deviceIdCharacteristic,
      payload: idBytes,
      note: 'Simulated pairing & client ID write',
    );
    notifyListeners();
  }

  Future<bool> connectDevice(NativeBleDevice device) async {
    await stopScan();
    final ok = await _native.bleConnect(device.deviceId);
    if (ok) {
      _simulatedBle = false;
      _connected = true;
      _connectedDeviceName = device.name;
      final idBytes = NikonBleCodec.buildDeviceNamePayload('ShutterDrop_App');
      await _native.bleWriteCharacteristic(
        serviceUuid: NikonBleUuids.smartDeviceService,
        characteristicUuid: NikonBleUuids.deviceIdCharacteristic,
        bytes: idBytes,
      );
      notifyListeners();
    }
    return ok;
  }

  Future<void> disconnect() async {
    _gpsSyncEnabled = false;
    if (!_simulatedBle) {
      await _native.bleSetGpsSyncEnabled(false);
      await _native.bleDisconnect();
    }
    _connected = false;
    _simulatedBle = false;
    _connectedDeviceName = null;
    notifyListeners();
  }

  Future<void> syncCameraClock() async {
    final payload = NikonBleCodec.encodeTimePayload(DateTime.now());
    if (_simulatedBle) {
      _appendLog(
        direction: 'TX',
        uuid: NikonBleUuids.timeCharacteristic,
        payload: payload,
        note: 'Simulated TIME sync (0x2006)',
      );
    } else if (_connected) {
      await _native.bleWriteCharacteristic(
        serviceUuid: NikonBleUuids.smartDeviceService,
        characteristicUuid: NikonBleUuids.timeCharacteristic,
        bytes: payload,
      );
    }
    _lastPushTime = DateTime.now();
    notifyListeners();
  }

  Future<void> setGpsSyncEnabled(bool enabled) async {
    _gpsSyncEnabled = enabled;
    if (!_simulatedBle) {
      await _native.bleSetGpsSyncEnabled(enabled);
    }
    if (enabled && _connected) {
      await pushGeoOnce();
    }
    notifyListeners();
  }

  Future<void> pushGeoOnce() async {
    final payload = latestGeoPayload;
    if (_simulatedBle) {
      _appendLog(
        direction: 'TX',
        uuid: NikonBleUuids.geoCharacteristic,
        payload: payload,
        note: 'Simulated GEO push ($formattedDms)',
      );
    } else if (_connected) {
      await _native.bleWriteCharacteristic(
        serviceUuid: NikonBleUuids.smartDeviceService,
        characteristicUuid: NikonBleUuids.geoCharacteristic,
        bytes: payload,
      );
    }
    _lastPushTime = DateTime.now();
    notifyListeners();
  }

  Future<void> triggerWifiWakeup({String? characteristicUuid}) async {
    final targetChar =
        characteristicUuid ?? NikonBleUuids.experimentalWifiControlCharacteristic;
    if (_simulatedBle) {
      _appendLog(
        direction: 'TX',
        uuid: targetChar,
        payload: Uint8List.fromList([0x01, 0x00]),
        note: 'BLE Wi-Fi high-speed wakeup pulse sent',
      );
      notifyListeners();
      return;
    }
    if (_connected) {
      await _native.bleTriggerWifiWakeup(characteristicUuid: targetChar);
    }
  }

  void recordCompanionSleep(CameraBrand brand) {
    _appendLog(
      direction: 'TX',
      uuid: PowerOffWakeupCatalog.forBrand(brand).wakeupCharacteristicUuid,
      payload: Uint8List.fromList([0x00, 0x00]),
      note: 'Returned ${brand.englishName} Wi-Fi radio to power-off BLE standby',
    );
    notifyListeners();
  }

  void _appendLog({
    required String direction,
    required String uuid,
    required Uint8List payload,
    required String note,
  }) {
    _logs.insert(
      0,
      GattLogEntry(
        timestamp: DateTime.now(),
        direction: direction,
        characteristicUuid: uuid,
        payload: payload,
        note: note,
      ),
    );
    if (_logs.length > 100) {
      _logs.removeLast();
    }
  }

  String exportLogsText() {
    return _logs
        .map(
          (l) =>
              '[${l.timestamp.toIso8601String()}] ${l.direction} ${l.characteristicUuid} | ${l.hexPayload} | ${l.note}',
        )
        .join('\n');
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
