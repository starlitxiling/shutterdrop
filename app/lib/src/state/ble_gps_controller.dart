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
  String? _connectedDeviceId;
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
  String? get connectedDeviceId => _connectedDeviceId;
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
      _connectedDeviceId = null;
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
    _connectedDeviceId = 'sim-ble-nikon-z5';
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
      _connectedDeviceId = device.deviceId;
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

  /// Reconnects to a previously remembered BLE camera companion device ID.
  Future<bool> connectByDeviceId(
    String deviceId, {
    String? deviceName,
    String? serviceUuid,
  }) async {
    final trimmed = deviceId.trim();
    if (trimmed.isEmpty) return false;
    if (_connected && _connectedDeviceId == trimmed) {
      return true;
    }
    final ok = await _native.bleConnect(trimmed, serviceUuid: serviceUuid);
    if (ok) {
      _simulatedBle = false;
      _connected = true;
      _connectedDeviceId = trimmed;
      _connectedDeviceName =
          (deviceName != null && deviceName.trim().isNotEmpty)
              ? deviceName.trim()
              : trimmed;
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
    _connectedDeviceId = null;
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

  /// Writes the brand-specific BLE Wi-Fi wakeup sequence to the camera's
  /// wakeup GATT characteristic so a powered-off camera raises its Wi-Fi AP.
  Future<bool> triggerWifiWakeup({
    String? serviceUuid,
    String? characteristicUuid,
    List<int>? payloadBytes,
  }) async {
    final targetService = serviceUuid ?? NikonBleUuids.smartDeviceService;
    final targetChar =
        characteristicUuid ?? NikonBleUuids.experimentalWifiControlCharacteristic;
    final bytes = Uint8List.fromList(
      (payloadBytes != null && payloadBytes.isNotEmpty)
          ? payloadBytes
          : const <int>[0x01, 0x00],
    );

    if (_simulatedBle) {
      _appendLog(
        direction: 'TX',
        uuid: targetChar,
        payload: bytes,
        note: 'BLE Wi-Fi high-speed wakeup pulse sent',
      );
      notifyListeners();
      return true;
    }

    if (!_connected) {
      return false;
    }

    var ok = await _native.bleWriteCharacteristic(
      serviceUuid: targetService,
      characteristicUuid: targetChar,
      bytes: bytes,
    );
    if (!ok) {
      ok = await _native.bleTriggerWifiWakeup(characteristicUuid: targetChar);
    }
    _appendLog(
      direction: 'TX',
      uuid: targetChar,
      payload: bytes,
      note: ok
          ? 'BLE Wi-Fi high-speed wakeup pulse sent'
          : 'BLE Wi-Fi wakeup write did not acknowledge',
    );
    notifyListeners();
    return ok;
  }

  /// Writes the brand-specific remote sleep payload over BLE so the camera
  /// shuts down its Wi-Fi radio and returns to low-energy standby.
  Future<bool> triggerRemoteSleep({
    String? serviceUuid,
    String? characteristicUuid,
    List<int>? payloadBytes,
  }) async {
    final targetService = serviceUuid ?? NikonBleUuids.smartDeviceService;
    final targetChar =
        characteristicUuid ?? NikonBleUuids.experimentalWifiControlCharacteristic;
    final bytes = Uint8List.fromList(
      (payloadBytes != null && payloadBytes.isNotEmpty)
          ? payloadBytes
          : const <int>[0x00, 0x00],
    );

    if (_simulatedBle) {
      _appendLog(
        direction: 'TX',
        uuid: targetChar,
        payload: bytes,
        note: 'Returned camera Wi-Fi radio to power-off BLE standby',
      );
      notifyListeners();
      return true;
    }

    if (!_connected) {
      return false;
    }

    final ok = await _native.bleWriteCharacteristic(
      serviceUuid: targetService,
      characteristicUuid: targetChar,
      bytes: bytes,
    );
    _appendLog(
      direction: 'TX',
      uuid: targetChar,
      payload: bytes,
      note: ok
          ? 'Returned camera Wi-Fi radio to power-off BLE standby'
          : 'BLE remote sleep write did not acknowledge',
    );
    notifyListeners();
    return ok;
  }

  void recordCompanionSleep(CameraBrand brand) {
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    final payload = profile.sleepPayloadBytes.isNotEmpty
        ? Uint8List.fromList(profile.sleepPayloadBytes)
        : Uint8List.fromList(const <int>[0x00, 0x00]);
    _appendLog(
      direction: 'TX',
      uuid: profile.wakeupCharacteristicUuid,
      payload: payload,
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
