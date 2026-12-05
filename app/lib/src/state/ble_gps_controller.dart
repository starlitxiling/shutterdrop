import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

class BleGpsController extends ChangeNotifier {
  BleGpsController({
    ShutterDropNative? native,
    this.onDeviceConnected,
  }) : _native = native ?? ShutterDropNative.instance;

  final ShutterDropNative _native;
  void Function(String deviceId, String deviceName)? onDeviceConnected;
  StreamSubscription<NativeEvent>? _sub;

  bool _scanning = false;
  bool _connected = false;
  bool _simulatedBle = false;
  bool _gpsSyncEnabled = false;
  bool _hasRealLocationFix = false;
  String? _connectedDeviceId;
  String? _connectedDeviceName;
  String? _lastError;

  double? _latitude;
  double? _longitude;
  double? _altitudeMeters;
  DateTime? _lastPushTime;

  final List<NativeBleDevice> _discovered = [];
  final List<GattLogEntry> _logs = [];

  bool get isScanning => _scanning;
  bool get isConnected => _connected;
  bool get isSimulatedBle => _simulatedBle;
  bool get isSimulated => _simulatedBle;
  bool get isGpsSyncEnabled => _gpsSyncEnabled;
  bool get hasRealLocationFix => _hasRealLocationFix;
  String? get connectedDeviceId => _connectedDeviceId;
  String? get connectedDeviceName => _connectedDeviceName;
  String? get lastError => _lastError;
  double get latitude => _latitude ?? 0.0;
  double get longitude => _longitude ?? 0.0;
  double get altitudeMeters => _altitudeMeters ?? 0.0;
  DateTime? get lastPushTime => _lastPushTime;
  List<NativeBleDevice> get discovered => List.unmodifiable(_discovered);
  List<GattLogEntry> get logs => List.unmodifiable(_logs);

  bool get _hasUsableCoordinates =>
      (_hasRealLocationFix || _simulatedBle) &&
      _latitude != null &&
      _longitude != null;

  String get formattedDms => _hasUsableCoordinates
      ? NikonBleCodec.formatDmsPair(_latitude!, _longitude!)
      : '等待获取真实 GPS 定位';

  Uint8List get latestTimePayload =>
      NikonBleCodec.encodeTimePayload(DateTime.now());

  Uint8List get latestGeoPayload => _hasUsableCoordinates
      ? NikonBleCodec.encodeGeoPayload(
          latitude: _latitude!,
          longitude: _longitude!,
          altitudeMeters: _altitudeMeters ?? 0.0,
          utcTime: DateTime.now().toUtc(),
        )
      : Uint8List(0);

  void clearError() {
    if (_lastError == null) return;
    _lastError = null;
    notifyListeners();
  }

  void init() {
    _sub ??= _native.nativeEvents.listen(_onNativeEvent);
  }

  static bool _looksLikeCameraName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('z_') || lower.startsWith('z ')) return true;
    return lower.contains('nikon') ||
        lower.contains('eos') ||
        lower.contains('ilce') ||
        lower.contains('fuji') ||
        lower.contains('x2d');
  }

  static int _devicePriority(NativeBleDevice d) {
    if (d.bonded && d.isCamera) return 3;
    if (d.isCamera) return 2;
    if (d.bonded) return 1;
    return 0;
  }

  static String _formatBleError({
    int? status,
    required String operation,
    required String rawMessage,
  }) {
    if (status == 5) {
      return '蓝牙鉴权被相机拒绝（GATT status=5）：请在系统蓝牙或 SnapBridge 完成配对鉴权后重试';
    }
    if (status == 15) {
      return '蓝牙通道需要加密配对（GATT status=15）：请先在系统蓝牙中配对相机';
    }
    if (status == 133) {
      return '蓝牙底层连接异常（GATT_ERROR 133）：请关闭再开启手机蓝牙或重启相机后重试';
    }
    if (rawMessage.isNotEmpty) {
      return '蓝牙操作失败：$rawMessage';
    }
    return '蓝牙操作 ($operation) 失败${status != null ? '（status=$status）' : ''}';
  }

  void _sortDiscovered() {
    _discovered.sort((a, b) {
      final pCmp = _devicePriority(b).compareTo(_devicePriority(a));
      if (pCmp != 0) return pCmp;
      final rssiCmp = b.rssi.compareTo(a.rssi);
      if (rssiCmp != 0) return rssiCmp;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  }

  void _onNativeEvent(NativeEvent event) {
    if (event.type == 'ble_device_found') {
      final incoming = NativeBleDevice.fromMap(event.payload);
      final existingIdx =
          _discovered.indexWhere((d) => d.deviceId == incoming.deviceId);
      final existing = existingIdx >= 0 ? _discovered[existingIdx] : null;
      final merged = NativeBleDevice(
        deviceId: incoming.deviceId,
        name: incoming.name,
        rssi: incoming.rssi,
        bonded: incoming.bonded || (existing?.bonded ?? false),
        isCamera: incoming.isCamera ||
            (existing?.isCamera ?? false) ||
            _looksLikeCameraName(incoming.name),
      );
      if (existingIdx >= 0) {
        _discovered[existingIdx] = merged;
      } else {
        _discovered.add(merged);
      }
      _sortDiscovered();
      notifyListeners();
    } else if (event.type == 'ble_error') {
      final status = (event.payload['status'] as num?)?.toInt();
      final operation = (event.payload['operation'] ?? 'BLE').toString();
      final message = (event.payload['message'] ?? '').toString().trim();
      _lastError = _formatBleError(
        status: status,
        operation: operation,
        rawMessage: message,
      );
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
      final lat = (event.payload['latitude'] as num?)?.toDouble();
      final lon = (event.payload['longitude'] as num?)?.toDouble();
      final alt = (event.payload['altitudeMeters'] as num?)?.toDouble();
      if (lat != null && lon != null && lat.isFinite && lon.isFinite) {
        _latitude = lat;
        _longitude = lon;
        _altitudeMeters = (alt != null && alt.isFinite) ? alt : (_altitudeMeters ?? 0.0);
        _hasRealLocationFix = true;
        _lastError = null;
        if (_gpsSyncEnabled && _connected) {
          unawaited(pushGeoOnce());
        } else {
          notifyListeners();
        }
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
    _lastError = null;
    if (!kIsWeb && !_simulatedBle) {
      final granted = await _native.requestBlePermissions();
      if (!granted) {
        _scanning = false;
        _lastError = '需要开启蓝牙 / 附近设备权限才能扫描相机';
        notifyListeners();
        return;
      }
    }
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
    _lastError = null;
    _scanning = false;
    _simulatedBle = true;
    _hasRealLocationFix = true;
    _latitude = 35.6895;
    _longitude = 139.6917;
    _altitudeMeters = 42.3;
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
    _lastError = null;
    await stopScan();
    final ok = await _native.bleConnect(device.deviceId);
    if (ok) {
      if (_simulatedBle) {
        _hasRealLocationFix = false;
        _latitude = null;
        _longitude = null;
        _altitudeMeters = null;
      }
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
      onDeviceConnected?.call(device.deviceId, device.name);
      notifyListeners();
    } else {
      _lastError ??= '未能连接蓝牙设备「${device.name}」，请确认相机蓝牙已开启并处于可配对状态';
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
    _lastError = null;
    final ok = await _native.bleConnect(trimmed, serviceUuid: serviceUuid);
    if (ok) {
      if (_simulatedBle) {
        _hasRealLocationFix = false;
        _latitude = null;
        _longitude = null;
        _altitudeMeters = null;
      }
      _simulatedBle = false;
      _connected = true;
      _connectedDeviceId = trimmed;
      final resolvedName =
          (deviceName != null && deviceName.trim().isNotEmpty)
              ? deviceName.trim()
              : trimmed;
      _connectedDeviceName = resolvedName;
      onDeviceConnected?.call(trimmed, resolvedName);
      notifyListeners();
    } else {
      _lastError ??= '未能重连已保存的蓝牙相机，请确认相机蓝牙已开启且在附近';
      notifyListeners();
    }
    return ok;
  }

  Future<void> disconnect() async {
    _gpsSyncEnabled = false;
    _lastError = null;
    if (!_simulatedBle) {
      await _native.bleSetGpsSyncEnabled(false);
      await _native.bleDisconnect();
    } else {
      _hasRealLocationFix = false;
      _latitude = null;
      _longitude = null;
      _altitudeMeters = null;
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
    _lastError = null;
    if (!enabled) {
      _gpsSyncEnabled = false;
      if (!_simulatedBle) {
        await _native.bleSetGpsSyncEnabled(false);
      }
      notifyListeners();
      return;
    }

    if (!_hasRealLocationFix && !_simulatedBle) {
      final granted = await _native.requestLocationPermission();
      if (!granted) {
        _gpsSyncEnabled = false;
        _lastError = '需要定位权限并等待手机获取真实 GPS 坐标';
        notifyListeners();
        return;
      }
      await _native.bleSetGpsSyncEnabled(true);
      _gpsSyncEnabled = true;
      if (!_hasRealLocationFix) {
        _lastError = '需要定位权限并等待手机获取真实 GPS 坐标';
        notifyListeners();
        return;
      }
    } else {
      _gpsSyncEnabled = true;
      if (!_simulatedBle) {
        await _native.bleSetGpsSyncEnabled(true);
      }
    }

    if (_connected) {
      await pushGeoOnce();
    }
    notifyListeners();
  }

  Future<void> pushGeoOnce() async {
    _lastError = null;
    if (!_hasRealLocationFix && !_simulatedBle) {
      final granted = await _native.requestLocationPermission();
      if (granted && _connected) {
        // Trigger native location provider so a real fix can arrive shortly.
        await _native.bleSetGpsSyncEnabled(true);
      }
      if (!_hasRealLocationFix) {
        _lastError = '需要定位权限并等待手机获取真实 GPS 坐标';
        notifyListeners();
        return;
      }
    }

    final payload = latestGeoPayload;
    if (payload.isEmpty) {
      _lastError = '需要定位权限并等待手机获取真实 GPS 坐标';
      notifyListeners();
      return;
    }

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
