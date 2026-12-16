import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import 'saved_camera_store.dart';

class BleWakeupOutcome {
  const BleWakeupOutcome({
    required this.succeeded,
    this.ssid,
    this.passphrase,
    this.clientDeviceId,
    this.clientNonce,
    this.cameraSerial,
    this.diagnosticNote,
    this.sonyAdvInfo,
  });

  final bool succeeded;
  final String? ssid;
  final String? passphrase;
  final int? clientDeviceId;
  final int? clientNonce;
  final String? cameraSerial;
  final String? diagnosticNote;
  final SonyBleAdvInfo? sonyAdvInfo;
}

class _PendingCharWaiter {
  _PendingCharWaiter({
    required this.uuid,
    required this.completer,
    required this.timer,
    this.predicate,
  });

  final String uuid;
  final Completer<Uint8List> completer;
  final Timer timer;
  final bool Function(Uint8List bytes)? predicate;
}

class _BufferedCharNotification {
  const _BufferedCharNotification({
    required this.uuid,
    required this.bytes,
    required this.receivedAt,
  });

  final String uuid;
  final Uint8List bytes;
  final DateTime receivedAt;
}

class BleGpsController extends ChangeNotifier {
  BleGpsController({
    ShutterDropNative? native,
    SavedCameraStore? savedCameras,
    this.onDeviceConnected,
    Random? random,
    Duration classicBondSwitchDelay = const Duration(milliseconds: 1500),
    Duration reconnectRetryDelay = const Duration(milliseconds: 450),
  })  : _native = native ?? ShutterDropNative.instance,
        _savedCameras = savedCameras,
        _random = random ?? Random.secure(),
        _classicBondSwitchDelay = classicBondSwitchDelay,
        _reconnectRetryDelay = reconnectRetryDelay;

  final ShutterDropNative _native;
  SavedCameraStore? _savedCameras;
  final Random _random;
  final Duration _classicBondSwitchDelay;
  final Duration _reconnectRetryDelay;
  void Function(String deviceId, String deviceName)? onDeviceConnected;
  StreamSubscription<NativeEvent>? _sub;
  bool _disposed = false;

  final StreamController<({String uuid, Uint8List bytes})> _charChanges =
      StreamController<({String uuid, Uint8List bytes})>.broadcast();
  final List<_PendingCharWaiter> _pendingCharWaiters = <_PendingCharWaiter>[];
  final List<_BufferedCharNotification> _bufferedCharNotifications =
      <_BufferedCharNotification>[];

  bool _scanning = false;
  bool _connected = false;
  bool _connecting = false;
  String? _connectingDeviceId;
  bool _simulatedBle = false;
  bool _gpsSyncEnabled = false;
  bool _hasRealLocationFix = false;
  String? _connectedDeviceId;
  String? _connectedDeviceName;
  CameraBrand? _connectedBrand;
  String? _lastError;

  String? _nikonAuthenticatedDeviceId;
  ({
    Uint8List key1,
    Uint8List key2,
    int saltIndex,
    Uint8List stage1Frame,
    Uint8List stage2Frame,
  })? _nikonAuthSession;
  String? _preferredSortName;
  int? _preferredNikonClientDeviceId;

  double? _latitude;
  double? _longitude;
  double? _altitudeMeters;
  DateTime? _lastPushTime;
  String? _initialTimeSyncedDeviceId;
  DateTime? _lastGeoWriteAt;
  bool _sentInvalidGeoOnce = false;
  bool _isEnsuringAuthForGps = false;
  bool _geoWriteInFlight = false;
  int _att80RecoveryCount = 0;

  final List<NativeBleDevice> _discovered = [];
  final Map<String, SonyBleAdvInfo> _sonyAdvByDeviceId = {};
  final Map<String, NikonBleAdvInfo> _nikonAdvByDeviceId = {};
  final List<GattLogEntry> _logs = [];

  bool get isScanning => _scanning;
  bool get isConnected => _connected;
  bool get isConnecting => _connecting;
  String? get connectingDeviceId => _connectingDeviceId;
  bool get isSimulatedBle => _simulatedBle;
  bool get isSimulated => _simulatedBle;
  bool get isGpsSyncEnabled => _gpsSyncEnabled;
  bool get hasRealLocationFix => _hasRealLocationFix;
  bool get isWaitingForLocationFix =>
      _gpsSyncEnabled && !_hasRealLocationFix && !_simulatedBle;
  String? get connectedDeviceId => _connectedDeviceId;
  String? get connectedDeviceName => _connectedDeviceName;
  CameraBrand get connectedBrand => _simulatedBle
      ? CameraBrand.nikon
      : (_connectedBrand ??
          _inferBrandForDevice(
            deviceId: _connectedDeviceId,
            deviceName: _connectedDeviceName,
          ));

  /// Whether Nikon LSS `0x2006 TIME` / `0x2007 GEO` companion writes are
  /// supported on the currently connected camera (Nikon bodies or simulated
  /// BLE only).
  bool get supportsCompanionTimeAndGps =>
      _simulatedBle || connectedBrand == CameraBrand.nikon;
  String? get lastError => _lastError;
  double get latitude => _latitude ?? 0.0;
  double get longitude => _longitude ?? 0.0;
  double get altitudeMeters => _altitudeMeters ?? 0.0;
  DateTime? get lastPushTime => _lastPushTime;
  List<NativeBleDevice> get discovered => List.unmodifiable(_discovered);
  List<GattLogEntry> get logs => List.unmodifiable(_logs);
  Stream<({String uuid, Uint8List bytes})> get characteristicChanges =>
      _charChanges.stream;

  SonyBleAdvInfo? get activeSonyAdvInfo =>
      _connectedDeviceId != null ? _sonyAdvByDeviceId[_connectedDeviceId!] : null;

  SonyBleAdvInfo? sonyAdvInfoFor(String? deviceId) =>
      deviceId == null ? null : _sonyAdvByDeviceId[deviceId];

  NikonBleAdvInfo? nikonAdvInfoFor(String? deviceId) =>
      deviceId == null ? null : _nikonAdvByDeviceId[deviceId];

  void attachSavedCameras(SavedCameraStore savedCameras) {
    _savedCameras = savedCameras;
    final nikonProfile = savedCameras.forBrand(CameraBrand.nikon);
    if (nikonProfile != null) {
      setSortPreferences(
        preferredName: nikonProfile.bleDeviceName ?? nikonProfile.displayName,
        preferredNikonClientDeviceId: nikonProfile.bleClientDeviceId,
      );
    }
  }

  void setSortPreferences({
    String? preferredName,
    int? preferredNikonClientDeviceId,
  }) {
    _preferredSortName = preferredName?.trim();
    _preferredNikonClientDeviceId = preferredNikonClientDeviceId;
    if (_discovered.isNotEmpty) {
      _sortDiscovered();
      notifyListeners();
    }
  }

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
        lower.contains('canon') ||
        lower.contains('ilce') ||
        lower.contains('sony camera') ||
        lower.contains('fuji') ||
        lower.contains('x2d');
  }

  static NikonBleAdvInfo? parseNikonAdv(NativeBleDevice d) {
    if (d.manufacturerCompanyId != NikonBleUuids.companyId ||
        d.manufacturerData.length < 4) {
      return null;
    }
    final bytes = Uint8List.fromList(d.manufacturerData);
    return NikonBleAdvInfo.tryParseManufacturerData(
          bytes,
          hasCompanyIdPrefix: false,
        ) ??
        NikonBleAdvInfo.tryParseManufacturerData(bytes);
  }

  static SonyBleAdvInfo? parseSonyAdv(NativeBleDevice d) {
    if (d.manufacturerCompanyId != SonyBleUuids.companyId ||
        d.manufacturerData.length < 2) {
      return null;
    }
    final bytes = Uint8List.fromList(d.manufacturerData);
    return SonyBleAdvInfo.tryParseManufacturerData(
          bytes,
          includesCompanyId: false,
        ) ??
        SonyBleAdvInfo.tryParseManufacturerData(
          bytes,
          includesCompanyId: true,
        );
  }

  static bool hasVerifiedCameraMfgData(NativeBleDevice d) {
    if (d.manufacturerCompanyId == NikonBleUuids.companyId &&
        d.manufacturerData.length >= 4) {
      return true;
    }
    if (d.manufacturerCompanyId == SonyBleUuids.companyId) {
      return parseSonyAdv(d) != null;
    }
    if (d.manufacturerCompanyId == CanonBleUuids.companyId) {
      return true;
    }
    return false;
  }

  @visibleForTesting
  static int devicePriorityFor(
    NativeBleDevice d, {
    String? preferredName,
    int? preferredNikonClientDeviceId,
  }) {
    final verifiedMfg = hasVerifiedCameraMfgData(d);
    final sonyRejectedNonCamera =
        d.manufacturerCompanyId == SonyBleUuids.companyId &&
            parseSonyAdv(d) == null;
    final isCam = !sonyRejectedNonCamera &&
        (d.isCamera || verifiedMfg || _looksLikeCameraName(d.name));

    // Live scan hits MUST rank strictly above static bondedDevices entries
    // so rotated Nikon Z5 RPA MACs never lose to stale cached addresses.
    final int baseTier;
    if (d.fromLiveScan && verifiedMfg) {
      baseTier = 500;
    } else if (d.fromLiveScan && isCam) {
      baseTier = 400;
    } else if (!d.fromLiveScan && isCam) {
      baseTier = 200;
    } else if (d.fromLiveScan) {
      baseTier = 100;
    } else if (d.bonded) {
      baseTier = 50;
    } else {
      baseTier = 0;
    }

    var tieBonus = 0;
    if (isCam) {
      if (preferredNikonClientDeviceId != null) {
        final nikonAdv = parseNikonAdv(d);
        if (nikonAdv != null && nikonAdv.deviceId == preferredNikonClientDeviceId) {
          tieBonus += 40;
        }
      }
      final cleanPref = preferredName?.trim().toLowerCase() ?? '';
      if (cleanPref.isNotEmpty) {
        final cleanName = d.name.trim().toLowerCase();
        if (cleanName == cleanPref ||
            cleanName.contains(cleanPref) ||
            cleanPref.contains(cleanName)) {
          tieBonus += 20;
        }
      }
      if (d.bonded) {
        tieBonus += 5;
      }
    }

    return baseTier + tieBonus;
  }

  int _devicePriority(NativeBleDevice d) => devicePriorityFor(
        d,
        preferredName: _preferredSortName,
        preferredNikonClientDeviceId: _preferredNikonClientDeviceId,
      );

  static String _formatBleError({
    int? status,
    required String operation,
    required String rawMessage,
  }) {
    if (status == -2) {
      return '相机蓝牙尚未完成唤醒初始化（缺少 LSS 服务，status=-2），正在重试…';
    }
    if (status == -1 && rawMessage.contains('手机蓝牙未开启')) {
      return '手机蓝牙未开启，请先打开系统蓝牙后重试';
    }
    if (status == -1 && rawMessage.contains('缺少蓝牙')) {
      return '缺少「附近设备 / 蓝牙」权限，请在系统设置授权后重试';
    }
    if (status == 5) {
      return '蓝牙鉴权被相机拒绝（GATT status=5）：首次配对请在相机菜单进入「连接到智能设备 → 配对(蓝牙) → 开始配对」，或关闭尼康官方 SnapBridge 后台占线后重试';
    }
    if (status == 8 || rawMessage.contains('GATT_CONN_TIMEOUT(8)')) {
      return '相机蓝牙链路超时（GATT status=8）：请确认相机靠近手机后重试';
    }
    if (status == 15) {
      return '蓝牙通道需要加密配对（GATT status=15）：请先在相机「连接到智能设备 → 配对(蓝牙) → 开始配对」与系统蓝牙完成配对，并关闭 SnapBridge 后台占线后重试';
    }
    if (status == 19 ||
        rawMessage.contains('GATT_STATUS(19)') ||
        rawMessage.contains('GATT_REMOTE_USER_TERMINATED(19)')) {
      return '相机主动断开蓝牙连接（GATT status=19）：每台手机独立配对，但相机同一时间仅能连接 1 台手机。请先关闭 SnapBridge 或其他已连手机的蓝牙，并在相机「连接到智能设备 → 选择智能设备」切换到本机（首次配对请进入「配对(蓝牙) → 开始配对」）后重试';
    }
    if (status == 129 || rawMessage.contains('GATT_INTERNAL_ERROR(129)')) {
      return '相机蓝牙服务正在从休眠初始化（GATT status=129），正在重试…';
    }
    if (status == 133) {
      return '蓝牙底层连接异常（GATT_ERROR 133）：请关闭再开启手机蓝牙或重启相机后重试';
    }
    if (status == 147 ||
        rawMessage.contains('GATT_STATUS(147)') ||
        rawMessage.contains('GATT_CONNECTION_TIMEOUT')) {
      return '蓝牙连接超时（GATT status=147）：未收到相机响应，请确认相机停留在「配对（蓝牙）→ 开始配对」界面并靠近手机后重新搜索重试';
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

  static Uint8List _extractEventBytes(Object? raw) {
    if (raw is Uint8List) return raw;
    if (raw is List) {
      return Uint8List.fromList(
        raw.whereType<num>().map((n) => n.toInt() & 0xFF).toList(growable: false),
      );
    }
    return Uint8List(0);
  }

  void _failPendingCharWaiters(String reason) {
    if (_pendingCharWaiters.isEmpty) return;
    final pending = List<_PendingCharWaiter>.from(_pendingCharWaiters);
    _pendingCharWaiters.clear();
    for (final w in pending) {
      w.timer.cancel();
      if (!w.completer.isCompleted) {
        w.completer.completeError(StateError(reason));
      }
    }
  }

  void _clearBufferedNotificationsFor(String uuid) {
    final normalized = uuid.trim().toLowerCase();
    _bufferedCharNotifications.removeWhere((n) => n.uuid == normalized);
  }

  void _cancelWaitersFor(String uuid) {
    final normalized = uuid.trim().toLowerCase();
    for (var i = _pendingCharWaiters.length - 1; i >= 0; i--) {
      final w = _pendingCharWaiters[i];
      if (w.uuid == normalized) {
        w.timer.cancel();
        _pendingCharWaiters.removeAt(i);
      }
    }
  }

  /// Registers a one-shot awaitable waiter for `ble_characteristic_changed` on
  /// [characteristicUuid]. Call before triggering a write when awaiting an
  /// immediate indication/notification so events are never missed.
  Future<Uint8List> waitForCharacteristicChange(
    String characteristicUuid, {
    Duration timeout = const Duration(seconds: 8),
    bool Function(Uint8List bytes)? predicate,
  }) {
    final targetUuid = characteristicUuid.trim().toLowerCase();
    final now = DateTime.now();
    _bufferedCharNotifications.removeWhere(
      (n) => now.difference(n.receivedAt) > const Duration(seconds: 5),
    );
    for (var i = 0; i < _bufferedCharNotifications.length; i++) {
      final item = _bufferedCharNotifications[i];
      if (item.uuid == targetUuid &&
          (predicate == null || predicate(item.bytes))) {
        _bufferedCharNotifications.removeAt(i);
        return Future<Uint8List>.value(item.bytes);
      }
    }

    final completer = Completer<Uint8List>();
    late final _PendingCharWaiter waiter;
    final timer = Timer(timeout, () {
      _pendingCharWaiters.remove(waiter);
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException(
            '等待蓝牙特征 $targetUuid 通知超时 (${timeout.inSeconds}s)',
            timeout,
          ),
        );
      }
    });
    waiter = _PendingCharWaiter(
      uuid: targetUuid,
      completer: completer,
      timer: timer,
      predicate: predicate,
    );
    _pendingCharWaiters.add(waiter);
    return completer.future;
  }

  void _handleCharacteristicChangedEvent(Map<String, Object?> payload) {
    final uuid =
        (payload['characteristicUuid'] ?? '').toString().trim().toLowerCase();
    if (uuid.isEmpty) return;
    final bytes = _extractEventBytes(payload['bytes']);
    _charChanges.add((uuid: uuid, bytes: bytes));

    for (var i = 0; i < _pendingCharWaiters.length; i++) {
      final w = _pendingCharWaiters[i];
      if (w.uuid == uuid && (w.predicate == null || w.predicate!(bytes))) {
        _pendingCharWaiters.removeAt(i);
        w.timer.cancel();
        if (!w.completer.isCompleted) {
          w.completer.complete(bytes);
        }
        return;
      }
    }

    _bufferedCharNotifications.add(
      _BufferedCharNotification(
        uuid: uuid,
        bytes: bytes,
        receivedAt: DateTime.now(),
      ),
    );
    if (_bufferedCharNotifications.length > 24) {
      _bufferedCharNotifications.removeAt(0);
    }
  }

  void _onNativeEvent(NativeEvent event) {
    if (event.type == 'ble_device_found') {
      final incoming = NativeBleDevice.fromMap(event.payload);
      final existingIdx =
          _discovered.indexWhere((d) => d.deviceId == incoming.deviceId);
      final existing = existingIdx >= 0 ? _discovered[existingIdx] : null;
      final useIncomingAdv = incoming.fromLiveScan ||
          existing == null ||
          !existing.fromLiveScan;
      final companyId = useIncomingAdv
          ? (incoming.manufacturerCompanyId ?? existing?.manufacturerCompanyId)
          : (existing.manufacturerCompanyId ?? incoming.manufacturerCompanyId);
      final mfgData = useIncomingAdv
          ? (incoming.manufacturerData.isNotEmpty
              ? incoming.manufacturerData
              : (existing?.manufacturerData ?? const <int>[]))
          : (existing.manufacturerData.isNotEmpty
              ? existing.manufacturerData
              : incoming.manufacturerData);
      final name = incoming.fromLiveScan && incoming.name.trim().isNotEmpty
          ? incoming.name
          : (existing != null && existing.fromLiveScan && existing.name.trim().isNotEmpty
              ? existing.name
              : incoming.name);
      final tempMerged = NativeBleDevice(
        deviceId: incoming.deviceId,
        name: name,
        rssi: incoming.fromLiveScan
            ? incoming.rssi
            : (existing?.fromLiveScan == true ? existing!.rssi : incoming.rssi),
        bonded: incoming.bonded || (existing?.bonded ?? false),
        isCamera: incoming.isCamera || (existing?.isCamera ?? false),
        fromLiveScan: incoming.fromLiveScan || (existing?.fromLiveScan ?? false),
        manufacturerCompanyId: companyId,
        manufacturerData: mfgData,
      );

      final sonyAdv = parseSonyAdv(tempMerged);
      if (sonyAdv != null) {
        final firstSeen = !_sonyAdvByDeviceId.containsKey(tempMerged.deviceId);
        _sonyAdvByDeviceId[tempMerged.deviceId] = sonyAdv;
        if (firstSeen) {
          _appendLog(
            direction: 'INFO',
            uuid: SonyBleUuids.cameraControlService,
            payload: sonyAdv.rawPayload,
            note:
                'Sony BLE adv: powerOn=${sonyAdv.wirelessPowerOnEnabled}, '
                'handoverSupported=${sonyAdv.wifiHandoverSupported}, '
                'handoverEnabled=${sonyAdv.wifiHandoverEnabled}',
          );
        }
      }
      final nikonAdv = parseNikonAdv(tempMerged);
      if (nikonAdv != null) {
        _nikonAdvByDeviceId[tempMerged.deviceId] = nikonAdv;
      }

      final sonyNonCamera =
          tempMerged.manufacturerCompanyId == SonyBleUuids.companyId &&
              sonyAdv == null;
      final verifiedMfg = hasVerifiedCameraMfgData(tempMerged);
      final merged = NativeBleDevice(
        deviceId: tempMerged.deviceId,
        name: tempMerged.name,
        rssi: tempMerged.rssi,
        bonded: tempMerged.bonded,
        isCamera: !sonyNonCamera &&
            (tempMerged.isCamera ||
                verifiedMfg ||
                _looksLikeCameraName(tempMerged.name)),
        fromLiveScan: tempMerged.fromLiveScan,
        manufacturerCompanyId: tempMerged.manufacturerCompanyId,
        manufacturerData: tempMerged.manufacturerData,
      );

      if (existingIdx >= 0) {
        _discovered[existingIdx] = merged;
      } else {
        _discovered.add(merged);
      }
      _sortDiscovered();
      notifyListeners();
    } else if (event.type == 'ble_characteristic_changed') {
      _handleCharacteristicChangedEvent(event.payload);
    } else if (event.type == 'ble_error') {
      final status = (event.payload['status'] as num?)?.toInt();
      final operation = (event.payload['operation'] ?? 'BLE').toString();
      final uuid = (event.payload['characteristicUuid'] ?? '').toString().toLowerCase();
      final message = (event.payload['message'] ?? '').toString().trim();
      if (status == 0x80 &&
          (uuid.contains('00002007') || uuid.contains('00002006'))) {
        // Nikon ATT 0x80 indicates unauthenticated or stale BLE session; clear
        // auth state and allow one bounded re-authentication on next push.
        _nikonAuthenticatedDeviceId = null;
        _initialTimeSyncedDeviceId = null;
        if (_gpsSyncEnabled && _connected && _att80RecoveryCount < 1) {
          _att80RecoveryCount++;
          unawaited(pushGeoOnce(force: true));
        }
      }
      _lastError = _formatBleError(
        status: status,
        operation: operation,
        rawMessage: message,
      );
      notifyListeners();
    } else if (event.type == 'ble_gatt_log') {
      final rawBytes = _extractEventBytes(event.payload['bytes']);
      _appendLog(
        direction: (event.payload['direction'] ?? 'INFO').toString(),
        uuid: (event.payload['characteristicUuid'] ?? '').toString(),
        payload: rawBytes,
        note: (event.payload['note'] ?? '').toString(),
      );
    } else if (event.type == 'location_update') {
      final lat = (event.payload['latitude'] as num?)?.toDouble();
      final lon = (event.payload['longitude'] as num?)?.toDouble();
      final alt = (event.payload['altitudeMeters'] as num?)?.toDouble();
      if (lat != null && lon != null && lat.isFinite && lon.isFinite) {
        _latitude = lat;
        _longitude = lon;
        _altitudeMeters =
            (alt != null && alt.isFinite) ? alt : (_altitudeMeters ?? 0.0);
        _hasRealLocationFix = true;
        _sentInvalidGeoOnce = false;
        _lastError = null;
        if (_gpsSyncEnabled && _connected && supportsCompanionTimeAndGps) {
          unawaited(pushGeoOnce());
        } else {
          notifyListeners();
        }
      }
    } else if (event.type == 'ble_state' &&
        event.payload['state'] == 'disconnected') {
      final wasSimulated = _simulatedBle;
      _connected = false;
      _gpsSyncEnabled = false;
      _sentInvalidGeoOnce = false;
      _connectedDeviceId = null;
      _connectedDeviceName = null;
      _connectedBrand = null;
      _nikonAuthenticatedDeviceId = null;
      _nikonAuthSession = null;
      _initialTimeSyncedDeviceId = null;
      _att80RecoveryCount = 0;
      if (!wasSimulated) {
        unawaited(_native.bleSetGpsSyncEnabled(false));
      }
      _failPendingCharWaiters('蓝牙连接已断开');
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
    final nikonProfile = _savedCameras?.forBrand(CameraBrand.nikon);
    if (nikonProfile != null) {
      _preferredSortName ??=
          nikonProfile.bleDeviceName ?? nikonProfile.displayName;
      _preferredNikonClientDeviceId ??= nikonProfile.bleClientDeviceId;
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
    _connectedBrand = CameraBrand.nikon;
    final idBytes = NikonBleCodec.buildClientDeviceName32('ShutterDrop');
    _appendLog(
      direction: 'TX',
      uuid: NikonBleUuids.deviceIdCharacteristic,
      payload: idBytes,
      note: 'Simulated pairing & client ID write',
    );
    notifyListeners();
  }

  CameraBrand _inferBrandForDevice({
    String? deviceId,
    String? deviceName,
    String? serviceUuid,
  }) {
    if (deviceId != null) {
      final dev = _discovered.where((d) => d.deviceId == deviceId).firstOrNull;
      if (dev?.manufacturerCompanyId == NikonBleUuids.companyId) {
        return CameraBrand.nikon;
      }
      if (dev?.manufacturerCompanyId == CanonBleUuids.companyId) {
        return CameraBrand.canon;
      }
      if (dev?.manufacturerCompanyId == SonyBleUuids.companyId) {
        return CameraBrand.sony;
      }
    }
    if (serviceUuid != null && serviceUuid.trim().isNotEmpty) {
      final lowerSvc = serviceUuid.trim().toLowerCase();
      if (lowerSvc == NikonBleUuids.smartDeviceService) {
        return CameraBrand.nikon;
      }
      if (lowerSvc == CanonBleUuids.wifiService ||
          lowerSvc == CanonBleUuids.handshakeService) {
        return CameraBrand.canon;
      }
      if (lowerSvc == SonyBleUuids.cameraControlService) {
        return CameraBrand.sony;
      }
    }
    final lowerName = (deviceName ?? '').toLowerCase();
    if (lowerName.contains('canon') || lowerName.contains('eos')) {
      return CameraBrand.canon;
    }
    if (lowerName.contains('sony') || lowerName.contains('ilce')) {
      return CameraBrand.sony;
    }
    if (lowerName.contains('fuji')) {
      return CameraBrand.fujifilm;
    }
    if (lowerName.contains('x2d') || lowerName.contains('hasselblad')) {
      return CameraBrand.hasselblad;
    }
    return CameraBrand.nikon;
  }

  int _generateNonZeroUint32() {
    while (true) {
      final hi = _random.nextInt(0x10000);
      final lo = _random.nextInt(0x10000);
      final val = ((hi << 16) | lo) & 0xFFFFFFFF;
      if (val != 0) return val;
    }
  }

  /// Nikon SnapBridge Smart-Device fresh pairing requires `clientDeviceId`'s
  /// low byte to be `0x01`.
  int _generateNikonClientDeviceId() =>
      (_generateNonZeroUint32() & 0xFFFFFF00) | 0x01;

  Uint8List _generateTimestamp8() {
    final out = Uint8List(8);
    for (var i = 0; i < 8; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }

  static String? _preserveRealName(String? primary, String? fallback) {
    final p = primary?.trim();
    if (p != null && p.isNotEmpty && !isGenericCameraLabel(p)) {
      return p;
    }
    final f = fallback?.trim();
    if (f != null && f.isNotEmpty && !isGenericCameraLabel(f)) {
      return f;
    }
    return (p != null && p.isNotEmpty) ? p : f;
  }

  Future<void> _persistNikonIdentity({
    required int clientDeviceId,
    required int clientNonce,
    String? cameraSerial,
    String? wifiSsid,
    String? wifiPassphrase,
    String? serverDeviceName,
  }) async {
    final store = _savedCameras;
    if (store == null) return;
    if (!store.isLoaded) {
      await store.load();
    }
    final existing = store.forBrand(CameraBrand.nikon);
    final resolvedBleName = _preserveRealName(
      serverDeviceName,
      _preserveRealName(_connectedDeviceName, existing?.bleDeviceName),
    );
    await store.rememberCamera(
      SavedCameraProfile(
        brand: CameraBrand.nikon,
        displayName: existing?.displayName ??
            ((cameraSerial != null && cameraSerial.isNotEmpty)
                ? 'Nikon ($cameraSerial)'
                : CameraBrand.nikon.displayName),
        wifiSsid: (wifiSsid != null && wifiSsid.isNotEmpty)
            ? wifiSsid
            : (existing?.wifiSsid ?? ''),
        wifiPassphrase: (wifiPassphrase != null && wifiPassphrase.isNotEmpty)
            ? wifiPassphrase
            : (existing?.wifiPassphrase ?? ''),
        lastGatewayHost: existing?.lastGatewayHost ??
            PowerOffWakeupCatalog.nikon.defaultGatewayHost,
        wifiBssid: existing?.wifiBssid,
        bleDeviceId: _connectedDeviceId ?? existing?.bleDeviceId,
        bleDeviceName: resolvedBleName,
        bleClientDeviceId: clientDeviceId,
        bleClientNonce: clientNonce,
        lastConnectedAt: DateTime.now(),
      ),
    );
  }

  static bool _hasConcreteCameraName(String? name) {
    final trimmed = name?.trim();
    return trimmed != null &&
        trimmed.isNotEmpty &&
        !isGenericCameraLabel(trimmed);
  }

  Future<String?> _readNikonServerDeviceName() async {
    try {
      final raw2003 = await _native.bleReadCharacteristic(
        serviceUuid: NikonBleUuids.smartDeviceService,
        characteristicUuid: NikonBleUuids.serverDeviceNameCharacteristic,
      );
      if (raw2003 != null && raw2003.isNotEmpty) {
        final decoded = utf8
            .decode(raw2003, allowMalformed: true)
            .replaceAll('\u0000', '')
            .trim();
        if (decoded.isNotEmpty) {
          return decoded;
        }
      }
    } catch (_) {
      // Best-effort read of 00002003 SERVER_DEVICE_NAME; non-fatal if unavailable.
    }
    return null;
  }

  Future<void> _bestEffortReadCharacteristic({
    required String serviceUuid,
    required String characteristicUuid,
  }) async {
    try {
      await _native.bleReadCharacteristic(
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid,
      );
    } catch (_) {
      // Best-effort Stage-1 characteristic read; non-fatal if unavailable.
    }
  }

  Future<String> _resolveClientName({
    String? override,
    SavedCameraStore? store,
  }) async {
    final trimmed = override?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      return trimmed;
    }
    final targetStore = store ?? _savedCameras;
    if (targetStore != null) {
      final identity = await targetStore.getOrCreateClientIdentity();
      return identity.clientName;
    }
    return 'ShutterDrop';
  }

  Future<
      ({
        bool authenticated,
        int clientDeviceId,
        int clientNonce,
        String? cameraSerial,
        NikonConnectionConfig? config,
        String? serverDeviceName,
      })> _runNikonBlowfishAuth({
    SavedCameraStore? savedCameras,
    String? clientName,
    int? clientDeviceIdOverride,
    int? clientNonceOverride,
    bool deferPostAuthReads = false,
    bool forceFreshIdentity = false,
    String? advertisedDeviceName,
  }) async {
    final effectiveStore = savedCameras ?? _savedCameras;
    if (effectiveStore != null && !effectiveStore.isLoaded) {
      await effectiveStore.load();
    }
    final existingNikon = effectiveStore?.forBrand(CameraBrand.nikon);
    final savedClientId =
        clientDeviceIdOverride ?? existingNikon?.bleClientDeviceId;
    final useSavedIdentity =
        !forceFreshIdentity || clientDeviceIdOverride != null;
    final hasValidSavedId =
        useSavedIdentity && savedClientId != null && (savedClientId & 0xFF) == 0x01;
    final clientDeviceId =
        hasValidSavedId ? savedClientId : _generateNikonClientDeviceId();
    final clientNonce = hasValidSavedId
        ? (clientNonceOverride ??
            existingNikon?.bleClientNonce ??
            _generateNonZeroUint32())
        : _generateNonZeroUint32();

    // Subscribe all 5 CCCDs in exact official SnapBridge trace order before Stage 1
    // (00002008 -> 0000200a -> 00002000 -> 00002020 -> 00002021) for both
    // initial pairing and post-bond reconnect.
    await _native.bleEnableSubscription(
      characteristicUuid: NikonBleUuids.lssControlPointCharacteristic,
      indication: false,
    );
    await _native.bleEnableSubscription(
      characteristicUuid: NikonBleUuids.lssControlPoint2Characteristic,
      indication: false,
    );
    _clearBufferedNotificationsFor(NikonBleUuids.pairCharacteristic);
    final sub2000Ok = await _native.bleEnableSubscription(
      characteristicUuid: NikonBleUuids.pairCharacteristic,
      indication: true,
    );
    if (!sub2000Ok) {
      return (
        authenticated: false,
        clientDeviceId: clientDeviceId,
        clientNonce: clientNonce,
        cameraSerial: null,
        config: null,
        serverDeviceName: null,
      );
    }
    await _native.bleEnableSubscription(
      characteristicUuid: NikonBleUuids.lssStatusCharacteristic2020,
      indication: false,
    );
    await _native.bleEnableSubscription(
      characteristicUuid: NikonBleUuids.lssStatusCharacteristic2021,
      indication: false,
    );

    final ourTs8 = _generateTimestamp8();
    final stage1 = NikonBleAuthHandshake.buildStage1Frame(
      ourTimestamp8: ourTs8,
      clientDeviceId: clientDeviceId,
      clientNonce: clientNonce,
    );
    final stage2Future = waitForCharacteristicChange(
      NikonBleUuids.pairCharacteristic,
      timeout: const Duration(seconds: 8),
      predicate: (bytes) =>
          bytes.length == NikonBleAuthHandshake.frameLength &&
          bytes[0] == NikonBleAuthHandshake.stage2,
    );
    unawaited(stage2Future.then<void>((_) {}, onError: (_) {}));
    final wroteStage1 = await _native.bleWriteCharacteristic(
      serviceUuid: NikonBleUuids.smartDeviceService,
      characteristicUuid: NikonBleUuids.pairCharacteristic,
      bytes: stage1,
    );
    if (!wroteStage1) {
      stage2Future.ignore();
      _cancelWaitersFor(NikonBleUuids.pairCharacteristic);
      return (
        authenticated: false,
        clientDeviceId: clientDeviceId,
        clientNonce: clientNonce,
        cameraSerial: null,
        config: null,
        serverDeviceName: null,
      );
    }

    final stage2Frame = await stage2Future;
    final stage3 = NikonBleAuthHandshake.processStage2AndBuildStage3(
      stage2Frame: stage2Frame,
      ourTimestamp8: ourTs8,
    );

    final stage4Future = waitForCharacteristicChange(
      NikonBleUuids.pairCharacteristic,
      timeout: const Duration(seconds: 8),
      predicate: (bytes) =>
          bytes.length == NikonBleAuthHandshake.frameLength &&
          bytes[0] == NikonBleAuthHandshake.stage4,
    );
    unawaited(stage4Future.then<void>((_) {}, onError: (_) {}));
    final wroteStage3 = await _native.bleWriteCharacteristic(
      serviceUuid: NikonBleUuids.smartDeviceService,
      characteristicUuid: NikonBleUuids.pairCharacteristic,
      bytes: stage3.stage3Frame,
    );
    if (!wroteStage3) {
      stage4Future.ignore();
      _cancelWaitersFor(NikonBleUuids.pairCharacteristic);
      return (
        authenticated: false,
        clientDeviceId: clientDeviceId,
        clientNonce: clientNonce,
        cameraSerial: null,
        config: null,
        serverDeviceName: null,
      );
    }

    final stage4Frame = await stage4Future;
    final stage4 = NikonBleAuthHandshake.parseStage4Frame(stage4Frame);
    final key2 = Uint8List.fromList(Uint8List.sublistView(stage1, 9, 17));
    _nikonAuthSession = (
      key1: Uint8List.fromList(stage4.key1),
      key2: key2,
      saltIndex: stage3.saltIndex,
      stage1Frame: Uint8List.fromList(stage1),
      stage2Frame: Uint8List.fromList(stage2Frame),
    );

    final effectiveClientName = await _resolveClientName(
      override: clientName,
      store: effectiveStore,
    );
    final name32 = NikonBleCodec.buildClientDeviceName32(effectiveClientName);
    await _native.bleWriteCharacteristic(
      serviceUuid: NikonBleUuids.smartDeviceService,
      characteristicUuid: NikonBleUuids.deviceIdCharacteristic,
      bytes: name32,
    );

    NikonConnectionConfig? decryptedConfig;
    String? serverDeviceName;

    if (!deferPostAuthReads) {
      await _native.bleReadCharacteristic(
        serviceUuid: NikonBleUuids.smartDeviceService,
        characteristicUuid: NikonBleUuids.powerControlCharacteristic,
      );

      final encrypted2004 = await _native.bleReadCharacteristic(
        serviceUuid: NikonBleUuids.smartDeviceService,
        characteristicUuid: NikonBleUuids.connectionConfigCharacteristic,
      );
      if (encrypted2004 != null && encrypted2004.length >= 98) {
        decryptedConfig = NikonBleAuthHandshake.tryDecryptConnectionConfig(
          encrypted2004: encrypted2004,
          key1: stage4.key1,
          key2: Uint8List.sublistView(stage1, 9, 17),
          saltIndex: stage3.saltIndex,
          stage1Frame: stage1,
          stage2Frame: stage2Frame,
        );
      }

      serverDeviceName = await _readNikonServerDeviceName();
    } else {
      // Match official SnapBridge BleConnection.pairing() + BleLibPairingRepository
      // Stage-1 completion before disconnecting BLE for Classic BR/EDR bond:
      // 2003 (read) -> 2006 CURRENT_TIME (write) -> 2009 -> 2A24 -> 200B -> 2A26 -> 2009.
      serverDeviceName = await _readNikonServerDeviceName();
      final currentTimePayload = NikonBleCodec.encodeTimePayload(DateTime.now());
      try {
        await _native.bleWriteCharacteristic(
          serviceUuid: NikonBleUuids.smartDeviceService,
          characteristicUuid: NikonBleUuids.timeCharacteristic,
          bytes: currentTimePayload,
        );
      } catch (e) {
        _appendLog(
          direction: 'ERR',
          uuid: NikonBleUuids.timeCharacteristic,
          payload: currentTimePayload,
          note: 'Best-effort 00002006 CURRENT_TIME write failed: $e',
        );
      }
      await _bestEffortReadCharacteristic(
        serviceUuid: NikonBleUuids.smartDeviceService,
        characteristicUuid: NikonBleUuids.lssFeatureCharacteristic,
      );
      await _bestEffortReadCharacteristic(
        serviceUuid: NikonBleUuids.deviceInformationService,
        characteristicUuid: NikonBleUuids.modelNumberStringCharacteristic,
      );
      await _bestEffortReadCharacteristic(
        serviceUuid: NikonBleUuids.smartDeviceService,
        characteristicUuid: NikonBleUuids.lssSerialNumberCharacteristic,
      );
      await _bestEffortReadCharacteristic(
        serviceUuid: NikonBleUuids.deviceInformationService,
        characteristicUuid: NikonBleUuids.firmwareRevisionStringCharacteristic,
      );
      await _bestEffortReadCharacteristic(
        serviceUuid: NikonBleUuids.smartDeviceService,
        characteristicUuid: NikonBleUuids.lssFeatureCharacteristic,
      );
    }

    if (serverDeviceName != null &&
        !isGenericCameraLabel(serverDeviceName) &&
        isGenericCameraLabel(_connectedDeviceName)) {
      _connectedDeviceName = serverDeviceName;
    }

    _nikonAuthenticatedDeviceId = _connectedDeviceId;
    if (effectiveStore != null) {
      _savedCameras = effectiveStore;
      await _persistNikonIdentity(
        clientDeviceId: clientDeviceId,
        clientNonce: clientNonce,
        cameraSerial: stage4.cameraSerial,
        wifiSsid: decryptedConfig?.ssid,
        wifiPassphrase: decryptedConfig?.passphrase,
        serverDeviceName: serverDeviceName,
      );
    }

    _appendLog(
      direction: 'INFO',
      uuid: NikonBleUuids.pairCharacteristic,
      payload: stage4.key1,
      note: 'Nikon 4-stage Blowfish auth OK (serial=${stage4.cameraSerial}'
          '${serverDeviceName != null ? ', classicName=$serverDeviceName' : ''}'
          '${decryptedConfig != null ? ', ssid=${decryptedConfig.ssid}' : ''})',
    );

    return (
      authenticated: true,
      clientDeviceId: clientDeviceId,
      clientNonce: clientNonce,
      cameraSerial: stage4.cameraSerial,
      config: decryptedConfig,
      serverDeviceName: serverDeviceName,
    );
  }

  Future<bool> connectDevice(
    NativeBleDevice device, {
    bool freshPairing = false,
  }) async {
    if (_connecting) {
      return false;
    }
    _connecting = true;
    _connectingDeviceId = device.deviceId;
    _lastError = null;
    notifyListeners();
    try {
      await stopScan();
      final inferredBrand = _inferBrandForDevice(
        deviceId: device.deviceId,
        deviceName: device.name,
      );
      var usedReconnectRetry = false;
      var ok = await _native.bleConnect(device.deviceId);
      if (!ok && inferredBrand == CameraBrand.nikon) {
        if (_lastError == null) {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          if (_disposed) return false;
        }
        if (_lastError?.contains('status=19') == true ||
            _lastError?.contains('status=-2') == true ||
            _lastError?.contains('status=129') == true) {
          usedReconnectRetry = true;
          _appendLog(
            direction: 'INFO',
            uuid: NikonBleUuids.pairCharacteristic,
            payload: Uint8List(0),
            note: 'Nikon cold BLE discovery/init failed ($_lastError); retrying once',
          );
          if (_reconnectRetryDelay > Duration.zero) {
            await Future<void>.delayed(_reconnectRetryDelay);
            if (_disposed) return false;
          }
          _lastError = null;
          ok = await _native.bleConnect(
            device.deviceId,
            serviceUuid: NikonBleUuids.smartDeviceService,
          );
        }
      }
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
        _connectedBrand = inferredBrand;
        _nikonAuthenticatedDeviceId = null;
        _nikonAuthSession = null;
        if (inferredBrand != CameraBrand.nikon && _gpsSyncEnabled) {
          _gpsSyncEnabled = false;
          _sentInvalidGeoOnce = false;
          unawaited(_native.bleSetGpsSyncEnabled(false));
        }

        final existingSavedName =
            _savedCameras?.forBrand(inferredBrand)?.bleDeviceName;
        _connectedDeviceName =
            _preserveRealName(device.name, existingSavedName) ?? device.name;

        if (inferredBrand == CameraBrand.nikon) {
          final isAndroid =
              !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
          final isAndroidUnbonded = isAndroid && (freshPairing || !device.bonded);
          var alreadyClassicBonded = !isAndroidUnbonded;
          if (isAndroidUnbonded && !freshPairing) {
            alreadyClassicBonded = await _native.bleHasClassicCameraBond(
              cameraName: device.name,
              serverDeviceName: null,
              fallbackName: existingSavedName,
            );
          }

          var authSucceeded = false;
          int? authClientDeviceId;
          int? authClientNonce;
          String? serverDeviceName;
          try {
            final authRes = await _runNikonBlowfishAuth(
              deferPostAuthReads: !alreadyClassicBonded,
              forceFreshIdentity: freshPairing,
              advertisedDeviceName: device.name,
            );
            authSucceeded = authRes.authenticated;
            authClientDeviceId = authRes.clientDeviceId;
            authClientNonce = authRes.clientNonce;
            serverDeviceName = authRes.serverDeviceName;
          } catch (e) {
            _lastError ??=
                '尼康蓝牙鉴权未完成：$e（首次配对请在相机进入「连接到智能设备 → 配对(蓝牙) → 开始配对」，并关闭 SnapBridge）';
          }
          if (!usedReconnectRetry && alreadyClassicBonded && !authSucceeded) {
            if (_connected) {
              // Yield briefly so EventChannel ble_state=disconnected can settle
              // when an in-flight GATT op resolves false before the event arrives.
              await Future<void>.delayed(const Duration(milliseconds: 80));
              if (_disposed) return false;
            }
            if (!_connected) {
              _appendLog(
                direction: 'INFO',
                uuid: NikonBleUuids.pairCharacteristic,
                payload: Uint8List(0),
                note:
                    'Nikon post-bond BLE link dropped before Blowfish auth finished; retrying once',
              );
              if (_reconnectRetryDelay > Duration.zero) {
                await Future<void>.delayed(_reconnectRetryDelay);
              }
              if (_disposed) return false;
              _lastError = null;
              final retryConnected = await _native.bleConnect(
                device.deviceId,
                serviceUuid: NikonBleUuids.smartDeviceService,
              );
              if (retryConnected) {
                _simulatedBle = false;
                _connected = true;
                _connectedDeviceId = device.deviceId;
                _connectedDeviceName =
                    _preserveRealName(device.name, existingSavedName) ??
                        device.name;
                _connectedBrand = CameraBrand.nikon;
                _nikonAuthenticatedDeviceId = null;
                _nikonAuthSession = null;
                try {
                  final retryAuth = await _runNikonBlowfishAuth(
                    deferPostAuthReads: false,
                    forceFreshIdentity: freshPairing,
                    advertisedDeviceName: device.name,
                  );
                  authSucceeded = retryAuth.authenticated;
                  authClientDeviceId = retryAuth.clientDeviceId;
                  authClientNonce = retryAuth.clientNonce;
                  serverDeviceName = retryAuth.serverDeviceName;
                } catch (e) {
                  _lastError ??=
                      '尼康蓝牙鉴权未完成：$e（首次配对请在相机进入「连接到智能设备 → 配对(蓝牙) → 开始配对」，并关闭 SnapBridge）';
                }
              } else {
                _connected = false;
                _connectedDeviceId = null;
                _connectedDeviceName = null;
                _connectedBrand = null;
                _nikonAuthenticatedDeviceId = null;
                _nikonAuthSession = null;
                _lastError ??=
                    '未能连接蓝牙设备「${device.name}」，请确认相机蓝牙已开启并处于可配对状态';
              }
            }
          }
          if (!authSucceeded || !_connected) {
            await _native.bleDisconnect();
            _connected = false;
            _connectedDeviceId = null;
            _connectedDeviceName = null;
            _connectedBrand = null;
            _nikonAuthenticatedDeviceId = null;
            _nikonAuthSession = null;
            _initialTimeSyncedDeviceId = null;
            _lastError ??=
                '尼康蓝牙鉴权未完成，请在相机进入「连接到智能设备 → 配对(蓝牙) → 开始配对」，并关闭 SnapBridge 后重试';
            _failPendingCharWaiters('尼康蓝牙鉴权未完成');
            notifyListeners();
            return false;
          }
          if (authSucceeded && isAndroidUnbonded) {
            if (!freshPairing && !alreadyClassicBonded && serverDeviceName != null) {
              alreadyClassicBonded = await _native.bleHasClassicCameraBond(
                cameraName: device.name,
                serverDeviceName: serverDeviceName,
                fallbackName: existingSavedName,
              );
              if (alreadyClassicBonded) {
                var postBondAuthed = false;
                try {
                  final reAuth = await _runNikonBlowfishAuth(
                    clientDeviceIdOverride: authClientDeviceId,
                    clientNonceOverride: authClientNonce,
                    deferPostAuthReads: false,
                    advertisedDeviceName: device.name,
                  );
                  postBondAuthed = reAuth.authenticated;
                  if (!postBondAuthed) {
                    _lastError ??= '尼康蓝牙鉴权未完成，请保持相机蓝牙开启后重试';
                  }
                } catch (e) {
                  _lastError ??= '尼康蓝牙鉴权未完成：$e';
                  _appendLog(
                    direction: 'ERR',
                    uuid: NikonBleUuids.connectionConfigCharacteristic,
                    payload: Uint8List(0),
                    note: 'Post-auth 2001/2004 read error: $e',
                  );
                }
                if (!postBondAuthed || !_connected) {
                  await _native.bleDisconnect();
                  _connected = false;
                  _connectedDeviceId = null;
                  _connectedDeviceName = null;
                  _connectedBrand = null;
                  _nikonAuthenticatedDeviceId = null;
                  _nikonAuthSession = null;
                  _initialTimeSyncedDeviceId = null;
                  _lastError ??= '尼康蓝牙鉴权未完成，请保持相机蓝牙开启后重试';
                  _failPendingCharWaiters('尼康蓝牙鉴权未完成');
                  notifyListeners();
                  return false;
                }
              }
            }
            if (alreadyClassicBonded) {
              if (!_connected) {
                await _native.bleDisconnect();
                _connected = false;
                _connectedDeviceId = null;
                _connectedDeviceName = null;
                _connectedBrand = null;
                _nikonAuthenticatedDeviceId = null;
                _nikonAuthSession = null;
                _initialTimeSyncedDeviceId = null;
                _failPendingCharWaiters('蓝牙连接已断开');
                notifyListeners();
                return false;
              }
              _appendLog(
                direction: 'INFO',
                uuid: NikonBleUuids.serverDeviceNameCharacteristic,
                payload: Uint8List(0),
                note:
                    'Classic BT bond already present for ${serverDeviceName ?? existingSavedName ?? device.name}; keeping authenticated BLE session',
              );
              onDeviceConnected?.call(
                device.deviceId,
                _connectedDeviceName ?? device.name,
              );
              notifyListeners();
              return true;
            }

            _appendLog(
              direction: 'INFO',
              uuid: NikonBleUuids.serverDeviceNameCharacteristic,
              payload: Uint8List(0),
              note:
                  'BLE Blowfish auth OK; switching to Classic Bluetooth pairing (00002003=${serverDeviceName ?? device.name})',
            );
            await _native.bleDisconnect();
            _connected = false;
            _nikonAuthenticatedDeviceId = null;
            _failPendingCharWaiters('切换经典蓝牙配对，暂断 BLE GATT');
            notifyListeners();

            if (_classicBondSwitchDelay > Duration.zero) {
              await Future<void>.delayed(_classicBondSwitchDelay);
            }

            var classicBonded = false;
            try {
              classicBonded = await _native.blePairClassicCamera(
                cameraName: _hasConcreteCameraName(device.name)
                    ? device.name
                    : (serverDeviceName ?? existingSavedName ?? device.name),
                serverDeviceName: serverDeviceName,
                forceRebond: freshPairing,
              );
            } catch (e) {
              _appendLog(
                direction: 'ERR',
                uuid: NikonBleUuids.serverDeviceNameCharacteristic,
                payload: Uint8List(0),
                note: 'Classic BT pairing error for ${device.name}: $e',
              );
            }

            if (!classicBonded) {
              _connected = false;
              _connectedDeviceId = null;
              _connectedDeviceName = null;
              _connectedBrand = null;
              _nikonAuthenticatedDeviceId = null;
              _nikonAuthSession = null;
              _lastError ??=
                  '经典蓝牙配对未完成：请在手机弹窗点击「配对」，同时在相机屏幕确认「确定 (OK)」后重试';
              notifyListeners();
              return false;
            }

            _appendLog(
              direction: 'INFO',
              uuid: NikonBleUuids.serverDeviceNameCharacteristic,
              payload: Uint8List(0),
              note:
                  'Classic BT paired with ${serverDeviceName ?? device.name}; scanning for BLE reconnect',
            );

            final currentTargetName = _preserveRealName(
              serverDeviceName,
              !isGenericCameraLabel(device.name) ? device.name : null,
            );
            final postBondTarget = SavedCameraProfile(
              brand: CameraBrand.nikon,
              displayName: currentTargetName ?? device.name,
              wifiSsid: '',
              lastGatewayHost: PowerOffWakeupCatalog.nikon.defaultGatewayHost,
              bleDeviceId: device.deviceId,
              bleDeviceName: currentTargetName,
              bleClientDeviceId: authClientDeviceId,
              bleClientNonce: authClientNonce,
              lastConnectedAt: DateTime.now(),
            );
            final freshDevice = await scanForSavedCamera(
              brand: CameraBrand.nikon,
              saved: postBondTarget,
              timeout: const Duration(seconds: 15),
            );
            final reconnectId = freshDevice?.deviceId ?? device.deviceId;
            final reconnectName =
                _preserveRealName(freshDevice?.name, currentTargetName) ??
                    currentTargetName ??
                    device.name;
            final reconnected = await _native.bleConnect(
              reconnectId,
              serviceUuid: NikonBleUuids.smartDeviceService,
            );
            if (!reconnected) {
              _connected = false;
              _connectedDeviceId = null;
              _connectedDeviceName = null;
              _connectedBrand = null;
              _nikonAuthenticatedDeviceId = null;
              _nikonAuthSession = null;
              _lastError ??=
                  '经典蓝牙配对已完成，但重连相机 BLE 失败，请确认相机处于开机或待机状态后重试';
              notifyListeners();
              return false;
            }

            _simulatedBle = false;
            _connected = true;
            _connectedDeviceId = reconnectId;
            _connectedDeviceName = reconnectName;
            _connectedBrand = CameraBrand.nikon;
            _nikonAuthenticatedDeviceId = null;
            _nikonAuthSession = null;

            var activeDeviceId = reconnectId;
            var round2Authed = false;
            try {
              final reAuthRes = await _runNikonBlowfishAuth(
                clientDeviceIdOverride: authClientDeviceId,
                clientNonceOverride: authClientNonce,
                deferPostAuthReads: false,
              );
              round2Authed = reAuthRes.authenticated;
            } catch (e) {
              _lastError ??= '经典蓝牙配对后重连 BLE 鉴权失败：$e';
            }

            if (!round2Authed) {
              await _native.bleDisconnect();
              _connected = false;
              _nikonAuthenticatedDeviceId = null;
              _nikonAuthSession = null;
              if (_reconnectRetryDelay > Duration.zero) {
                await Future<void>.delayed(const Duration(milliseconds: 1500));
                if (_disposed) return false;
              }
              _lastError = null;
              final retryFresh = await scanForSavedCamera(
                brand: CameraBrand.nikon,
                saved: postBondTarget,
                timeout: const Duration(seconds: 8),
              );
              final retryId = retryFresh?.deviceId ?? reconnectId;
              final retryConnected = await _native.bleConnect(
                retryId,
                serviceUuid: NikonBleUuids.smartDeviceService,
              );
              if (retryConnected) {
                activeDeviceId = retryId;
                _simulatedBle = false;
                _connected = true;
                _connectedDeviceId = retryId;
                _connectedDeviceName = _preserveRealName(
                      retryFresh?.name,
                      reconnectName,
                    ) ??
                    reconnectName;
                _connectedBrand = CameraBrand.nikon;
                _nikonAuthenticatedDeviceId = null;
                _nikonAuthSession = null;
                try {
                  final retryAuthRes = await _runNikonBlowfishAuth(
                    clientDeviceIdOverride: authClientDeviceId,
                    clientNonceOverride: authClientNonce,
                    deferPostAuthReads: false,
                  );
                  round2Authed = retryAuthRes.authenticated;
                  if (!round2Authed) {
                    _lastError ??= '经典蓝牙配对后重连 BLE 鉴权未完成，请重试';
                  }
                } catch (e) {
                  _lastError ??= '经典蓝牙配对后重连 BLE 鉴权失败：$e';
                }
              } else {
                _lastError ??= '经典蓝牙配对后重连 BLE 鉴权未完成，请重试';
              }
            }

            if (!_connected || !round2Authed) {
              await _native.bleDisconnect();
              _connected = false;
              _connectedDeviceId = null;
              _connectedDeviceName = null;
              _connectedBrand = null;
              _nikonAuthenticatedDeviceId = null;
              _nikonAuthSession = null;
              _initialTimeSyncedDeviceId = null;
              _lastError ??= '经典蓝牙配对后重连 BLE 鉴权未完成，请重试';
              _failPendingCharWaiters('尼康蓝牙鉴权未完成');
              notifyListeners();
              return false;
            }

            onDeviceConnected?.call(
              activeDeviceId,
              _connectedDeviceName ?? reconnectName,
            );
            notifyListeners();
            return true;
          }
        }

        if (!_connected) {
          notifyListeners();
          return false;
        }
        onDeviceConnected?.call(
          device.deviceId,
          _connectedDeviceName ?? device.name,
        );
        notifyListeners();
        return true;
      } else {
        final wasGpsActive = _gpsSyncEnabled && !_simulatedBle;
        _connected = false;
        _simulatedBle = false;
        _gpsSyncEnabled = false;
        _sentInvalidGeoOnce = false;
        _connectedDeviceId = null;
        _connectedDeviceName = null;
        _connectedBrand = null;
        _nikonAuthenticatedDeviceId = null;
        _nikonAuthSession = null;
        _initialTimeSyncedDeviceId = null;
        if (wasGpsActive) {
          unawaited(_native.bleSetGpsSyncEnabled(false));
        }
        _failPendingCharWaiters('蓝牙连接失败');
        _lastError ??= '未能连接蓝牙设备「${device.name}」，请确认相机蓝牙已开启并处于可配对状态';
        notifyListeners();
        return false;
      }
    } finally {
      _connecting = false;
      _connectingDeviceId = null;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  static String _normalizeCameraName(String? raw) {
    if (raw == null) return '';
    return raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  static bool isGenericCameraLabel(String? raw) {
    final lower = raw?.trim().toLowerCase() ?? '';
    return lower == 'nikon camera' ||
        lower == 'sony camera' ||
        lower == 'canon camera';
  }

  bool _matchesBrandForScan(NativeBleDevice d, CameraBrand brand) {
    if (d.manufacturerCompanyId != null) {
      switch (brand) {
        case CameraBrand.nikon:
          if (d.manufacturerCompanyId == NikonBleUuids.companyId) return true;
          if (d.manufacturerCompanyId == CanonBleUuids.companyId ||
              d.manufacturerCompanyId == SonyBleUuids.companyId) {
            return false;
          }
        case CameraBrand.canon:
          if (d.manufacturerCompanyId == CanonBleUuids.companyId) return true;
          if (d.manufacturerCompanyId == NikonBleUuids.companyId ||
              d.manufacturerCompanyId == SonyBleUuids.companyId) {
            return false;
          }
        case CameraBrand.sony:
          if (d.manufacturerCompanyId == SonyBleUuids.companyId) {
            return parseSonyAdv(d) != null;
          }
          if (d.manufacturerCompanyId == NikonBleUuids.companyId ||
              d.manufacturerCompanyId == CanonBleUuids.companyId) {
            return false;
          }
        case CameraBrand.fujifilm:
        case CameraBrand.hasselblad:
        case CameraBrand.generic:
          break;
      }
    }
    final sonyNonCamera =
        d.manufacturerCompanyId == SonyBleUuids.companyId &&
            parseSonyAdv(d) == null;
    if (sonyNonCamera) return false;

    final isCam = d.isCamera ||
        hasVerifiedCameraMfgData(d) ||
        _looksLikeCameraName(d.name);
    if (!isCam) return false;

    final lowerName = d.name.trim().toLowerCase();
    if (lowerName.isNotEmpty) {
      final inferred = _inferBrandForDevice(
        deviceId: d.deviceId,
        deviceName: d.name,
      );
      if (brand == CameraBrand.nikon) {
        if (inferred != CameraBrand.nikon) return false;
      } else if (inferred != brand) {
        return false;
      }
    }
    return true;
  }

  bool _matchesSavedName(NativeBleDevice d, SavedCameraProfile? saved) {
    if (saved == null) return false;
    if (d.name.trim().isEmpty || isGenericCameraLabel(d.name)) return false;
    final normFound = _normalizeCameraName(d.name);
    if (normFound.isEmpty) return false;
    final candidates = <String?>[
      saved.bleDeviceName,
      saved.wifiSsid,
      if (!isGenericCameraLabel(saved.displayName) &&
          saved.displayName != saved.brand.displayName)
        saved.displayName,
    ];
    for (final raw in candidates) {
      final normSaved = _normalizeCameraName(raw);
      if (normSaved.isEmpty) continue;
      if (normFound == normSaved) return true;
      final minLen =
          normFound.length < normSaved.length ? normFound.length : normSaved.length;
      if (minLen >= 6 &&
          (normFound.contains(normSaved) || normSaved.contains(normFound))) {
        return true;
      }
    }
    return false;
  }

  /// Performs a short live BLE scan to resolve a saved camera's current RPA MAC
  /// before dialing GATT on reconnect.
  Future<NativeBleDevice?> scanForSavedCamera({
    required CameraBrand brand,
    SavedCameraProfile? saved,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    if (_simulatedBle || kIsWeb || _disposed) return null;
    init();

    final profile = PowerOffWakeupCatalog.forBrand(brand);
    final serviceUuid =
        profile.bleServiceUuid.trim().isNotEmpty ? profile.bleServiceUuid : null;
    final hasExactIdentity = (brand == CameraBrand.nikon &&
            saved?.bleClientDeviceId != null) ||
        (saved?.bleDeviceName?.trim().isNotEmpty ?? false) ||
        (saved?.wifiSsid.trim().isNotEmpty ?? false);

    final completer = Completer<NativeBleDevice?>();
    NativeBleDevice? bestBrandFallback;
    var bestFallbackScore = -1;

    late final StreamSubscription<NativeEvent> scanSub;
    Timer? timer;

    void finish(NativeBleDevice? result) {
      timer?.cancel();
      if (!completer.isCompleted) {
        completer.complete(result);
      }
    }

    scanSub = _native.nativeEvents.listen((event) {
      if (event.type != 'ble_device_found' || completer.isCompleted) return;
      final incoming = NativeBleDevice.fromMap(event.payload);
      if (!incoming.fromLiveScan) return;
      if (!_matchesBrandForScan(incoming, brand)) return;

      if (brand == CameraBrand.nikon && saved?.bleClientDeviceId != null) {
        final nikonAdv = parseNikonAdv(incoming);
        if (nikonAdv != null && nikonAdv.deviceId == saved!.bleClientDeviceId) {
          finish(incoming);
          return;
        }
      }

      if (_matchesSavedName(incoming, saved)) {
        finish(incoming);
        return;
      }

      final isBrandCam =
          incoming.isCamera || hasVerifiedCameraMfgData(incoming);
      if (isBrandCam) {
        if (!hasExactIdentity) {
          finish(incoming);
          return;
        }
        final score = devicePriorityFor(
          incoming,
          preferredName:
              saved?.bleDeviceName ?? saved?.wifiSsid ?? saved?.displayName,
          preferredNikonClientDeviceId: saved?.bleClientDeviceId,
        );
        if (score > bestFallbackScore) {
          bestFallbackScore = score;
          bestBrandFallback = incoming;
        }
      }
    });

    timer = Timer(timeout, () {
      finish(bestBrandFallback);
    });

    _scanning = true;
    if (!_disposed) {
      notifyListeners();
    }
    try {
      await _native.bleStartScan(serviceUuid: serviceUuid);
      return await completer.future;
    } finally {
      timer.cancel();
      await scanSub.cancel();
      _scanning = false;
      await _native.bleStopScan();
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  /// Sends Nikon SnapBridge's two-step deep-sleep wake pulse:
  /// dials a brief GATT ACL connection (`deepSleepWakePulse: true`), holds 50ms
  /// WITHOUT service discovery, and gracefully disconnects so a powered-off
  /// Nikon Z body's EXPEED CPU boots from deep sleep.
  Future<bool> connectDeepSleepWakePulse(
    String deviceId, {
    String? serviceUuid,
  }) async {
    final trimmed = deviceId.trim();
    if (trimmed.isEmpty) return false;
    if (_simulatedBle) return true;
    _lastError = null;
    _appendLog(
      direction: 'INFO',
      uuid: serviceUuid ?? NikonBleUuids.smartDeviceService,
      payload: Uint8List(0),
      note: 'Sending deep-sleep BLE wake pulse to $trimmed',
    );
    final ok = await _native.bleConnect(
      trimmed,
      serviceUuid: serviceUuid,
      deepSleepWakePulse: true,
    );
    _appendLog(
      direction: ok ? 'INFO' : 'ERR',
      uuid: serviceUuid ?? NikonBleUuids.smartDeviceService,
      payload: Uint8List(0),
      note: ok
          ? 'Deep-sleep BLE wake pulse completed for $trimmed'
          : 'Deep-sleep BLE wake pulse failed for $trimmed',
    );
    notifyListeners();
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
      _nikonAuthenticatedDeviceId = null;
      _nikonAuthSession = null;
      final inferredBrand = _inferBrandForDevice(
        deviceId: trimmed,
        deviceName: deviceName,
        serviceUuid: serviceUuid,
      );
      _connectedBrand = inferredBrand;
      if (inferredBrand != CameraBrand.nikon && _gpsSyncEnabled) {
        _gpsSyncEnabled = false;
        _sentInvalidGeoOnce = false;
        unawaited(_native.bleSetGpsSyncEnabled(false));
      }
      final savedName = _savedCameras?.forBrand(inferredBrand)?.bleDeviceName;
      final resolvedName = _preserveRealName(deviceName, savedName) ?? trimmed;
      _connectedDeviceName = resolvedName;
      onDeviceConnected?.call(trimmed, resolvedName);
      notifyListeners();
      return true;
    } else {
      final wasGpsActive = _gpsSyncEnabled && !_simulatedBle;
      _connected = false;
      _simulatedBle = false;
      _gpsSyncEnabled = false;
      _sentInvalidGeoOnce = false;
      _connectedDeviceId = null;
      _connectedDeviceName = null;
      _connectedBrand = null;
      _nikonAuthenticatedDeviceId = null;
      _nikonAuthSession = null;
      _initialTimeSyncedDeviceId = null;
      if (wasGpsActive) {
        unawaited(_native.bleSetGpsSyncEnabled(false));
      }
      _failPendingCharWaiters('蓝牙连接失败');
      _lastError ??= '未能重连已保存的蓝牙相机，请确认相机蓝牙已开启且在附近';
      notifyListeners();
      return false;
    }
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
    _connectedBrand = null;
    _nikonAuthenticatedDeviceId = null;
    _nikonAuthSession = null;
    _initialTimeSyncedDeviceId = null;
    _att80RecoveryCount = 0;
    _failPendingCharWaiters('蓝牙连接已断开');
    notifyListeners();
  }

  /// Ensures the Nikon 4-stage Blowfish LSS session is authenticated before
  /// writing protected characteristics (`00002006 TIME` / `00002007 GEO`).
  Future<bool> _ensureNikonAuthenticatedForCompanionWrite() async {
    if (_simulatedBle) return true;
    if (!_connected || _connectedDeviceId == null) return false;
    if (_nikonAuthenticatedDeviceId == _connectedDeviceId) return true;
    if (_isEnsuringAuthForGps) return false;
    _isEnsuringAuthForGps = true;
    try {
      await _runNikonBlowfishAuth(savedCameras: _savedCameras);
      return _nikonAuthenticatedDeviceId == _connectedDeviceId;
    } catch (e) {
      _appendLog(
        direction: 'INFO',
        uuid: NikonBleUuids.pairCharacteristic,
        payload: Uint8List(0),
        note: 'Nikon BLE auth before TIME/GEO write failed: $e',
      );
      return false;
    } finally {
      _isEnsuringAuthForGps = false;
    }
  }

  Future<void> syncCameraClock() async {
    if (!_simulatedBle && _connected && !supportsCompanionTimeAndGps) {
      _lastError =
          '当前已连 ${connectedBrand.displayName} 机身暂不支持尼康 BLE 时间同步（仅支持 Wi-Fi 唤醒）';
      notifyListeners();
      return;
    }
    final payload = NikonBleCodec.encodeTimePayload(DateTime.now());
    if (_simulatedBle) {
      _appendLog(
        direction: 'TX',
        uuid: NikonBleUuids.timeCharacteristic,
        payload: payload,
        note: 'Simulated TIME sync (0x2006)',
      );
    } else if (_connected) {
      final authed = await _ensureNikonAuthenticatedForCompanionWrite();
      if (!authed) {
        _lastError = '相机蓝牙鉴权未完成，请保持相机蓝牙开启后重试';
        notifyListeners();
        return;
      }
      final ok = await _native.bleWriteCharacteristic(
        serviceUuid: NikonBleUuids.smartDeviceService,
        characteristicUuid: NikonBleUuids.timeCharacteristic,
        bytes: payload,
      );
      if (ok) {
        _initialTimeSyncedDeviceId = _connectedDeviceId;
      }
    }
    _lastPushTime = DateTime.now();
    notifyListeners();
  }

  Future<void> setGpsSyncEnabled(bool enabled) async {
    _lastError = null;
    if (!enabled) {
      _gpsSyncEnabled = false;
      _sentInvalidGeoOnce = false;
      if (!_simulatedBle) {
        await _native.bleSetGpsSyncEnabled(false);
      }
      notifyListeners();
      return;
    }

    if (!_simulatedBle && _connected && !supportsCompanionTimeAndGps) {
      _gpsSyncEnabled = false;
      _sentInvalidGeoOnce = false;
      _lastError =
          '当前已连 ${connectedBrand.displayName} 机身暂不支持尼康 BLE 定位与时间同步（仅支持 Wi-Fi 唤醒）';
      notifyListeners();
      return;
    }

    if (!_hasRealLocationFix && !_simulatedBle) {
      final granted = await _native.requestLocationPermission();
      if (!granted) {
        _gpsSyncEnabled = false;
        _lastError = '需要授予定位权限才能自动写入拍摄位置';
        notifyListeners();
        return;
      }
      _gpsSyncEnabled = true;
      await _native.bleSetGpsSyncEnabled(true);
      // Do not treat initial satellite acquisition as an error; native
      // LocationManager will emit fresh last-known or live fixes shortly.
      notifyListeners();
      if (_hasRealLocationFix && _connected) {
        await pushGeoOnce(force: true);
      }
      return;
    } else {
      _gpsSyncEnabled = true;
      if (!_simulatedBle) {
        await _native.bleSetGpsSyncEnabled(true);
      }
    }

    if (_connected) {
      await pushGeoOnce(force: true);
    }
    notifyListeners();
  }

  Future<void> pushGeoOnce({bool force = false}) async {
    // Coalesce concurrent GPS pushes (e.g. dual GPS+NETWORK provider bursts or
    // initial Blowfish handshake in progress) so we never emit false auth errors
    // or collide with an in-flight ATT 0x80 re-authentication.
    if (_geoWriteInFlight || _isEnsuringAuthForGps) {
      return;
    }
    if (!_simulatedBle && _connected && !supportsCompanionTimeAndGps) {
      _lastError =
          '当前已连 ${connectedBrand.displayName} 机身暂不支持尼康 BLE 定位写入（仅支持 Wi-Fi 唤醒）';
      notifyListeners();
      return;
    }
    _geoWriteInFlight = true;
    try {
      _lastError = null;
      if (!_hasRealLocationFix && !_simulatedBle) {
        final granted = await _native.requestLocationPermission();
        if (!granted) {
          _lastError = '需要授予定位权限才能写入 GPS 位置';
          notifyListeners();
          return;
        }
        // Only keep native continuous GPS updates active when continuous GPS
        // sync is enabled; a one-shot manual push must not leave GPS running.
        if (_connected && _gpsSyncEnabled) {
          await _native.bleSetGpsSyncEnabled(true);
        }
        if (!_hasRealLocationFix) {
          // Send at most one invalid-fix marker per outage so Nikon firmware
          // never blacklists the link for spamming valid=0 frames.
          if (_connected &&
              !_sentInvalidGeoOnce &&
              _nikonAuthenticatedDeviceId == _connectedDeviceId) {
            _sentInvalidGeoOnce = true;
            final invalidPayload = NikonBleCodec.encodeGeoPayload(
              latitude: 0,
              longitude: 0,
              altitudeMeters: 0,
              utcTime: DateTime.now().toUtc(),
              validFix: false,
              satellites: 0,
            );
            await _native.bleWriteCharacteristic(
              serviceUuid: NikonBleUuids.smartDeviceService,
              characteristicUuid: NikonBleUuids.geoCharacteristic,
              bytes: invalidPayload,
            );
          }
          notifyListeners();
          return;
        }
      }

      final now = DateTime.now();
      if (!force &&
          !_simulatedBle &&
          _lastGeoWriteAt != null &&
          now.difference(_lastGeoWriteAt!) < const Duration(seconds: 4)) {
        return;
      }

      final payload = latestGeoPayload;
      if (payload.isEmpty) {
        notifyListeners();
        return;
      }

      if (_simulatedBle) {
        _appendLog(
          direction: 'TX',
          uuid: NikonBleUuids.geoCharacteristic,
          payload: payload,
          note: 'Simulated GEO push (41B WGS-84)',
        );
      } else if (_connected) {
        final authed = await _ensureNikonAuthenticatedForCompanionWrite();
        if (!authed) {
          _lastError = '相机蓝牙鉴权未完成，无法写入位置';
          notifyListeners();
          return;
        }
        // Always sync 10-byte 00002006 TIME once before the first 41-byte GEO
        // write in a session so Nikon Z 5 does not reject the fix for RTC skew.
        if (_initialTimeSyncedDeviceId != _connectedDeviceId) {
          final timePayload = NikonBleCodec.encodeTimePayload(DateTime.now());
          final timeOk = await _native.bleWriteCharacteristic(
            serviceUuid: NikonBleUuids.smartDeviceService,
            characteristicUuid: NikonBleUuids.timeCharacteristic,
            bytes: timePayload,
          );
          if (!timeOk) {
            // Abort before writing 00002007 so any ATT 0x80 re-auth triggered
            // by 00002006 TIME does not collide with an immediate GEO write.
            return;
          }
          _initialTimeSyncedDeviceId = _connectedDeviceId;
        }
        _lastGeoWriteAt = now;
        final ok = await _native.bleWriteCharacteristic(
          serviceUuid: NikonBleUuids.smartDeviceService,
          characteristicUuid: NikonBleUuids.geoCharacteristic,
          bytes: payload,
        );
        if (ok) {
          _att80RecoveryCount = 0;
        }
      }
      _lastPushTime = now;
      notifyListeners();
    } finally {
      _geoWriteInFlight = false;
    }
  }

  /// Dispatches brand-verified BLE Wi-Fi wakeup:
  /// - Nikon: 4-stage Blowfish auth (`00002000`) -> `00002002` 32B -> `00002004`
  ///   best-effort decrypt -> write `[0x01]` to `00002005`.
  /// - Canon: `CanonBleWakeupDriver` (`00010000` -> `00020003` -> `[0x0A]` ->
  ///   `[0x01]` -> read `00020004`/`00020006`).
  /// - Sony: `SonyBleAdvInfo` capability check + best-effort `CC06`/`CC07` read
  ///   (never writes guessed `CC02` bytes).
  Future<BleWakeupOutcome> wakeupCameraWifi({
    required CameraBrand brand,
    SavedCameraStore? savedCameras,
    String? clientName,
  }) async {
    if (_simulatedBle) {
      final profile = PowerOffWakeupCatalog.forBrand(brand);
      final bytes = Uint8List.fromList(
        profile.wakeupPayloadBytes.isNotEmpty
            ? profile.wakeupPayloadBytes
            : const <int>[0x01],
      );
      _appendLog(
        direction: 'TX',
        uuid: profile.wakeupCharacteristicUuid,
        payload: bytes,
        note: 'BLE Wi-Fi high-speed wakeup pulse sent',
      );
      notifyListeners();
      return const BleWakeupOutcome(succeeded: true);
    }

    if (!_connected) {
      return const BleWakeupOutcome(
        succeeded: false,
        diagnosticNote: '蓝牙尚未连接',
      );
    }

    switch (brand) {
      case CameraBrand.nikon:
        try {
          int? clientDeviceId;
          int? clientNonce;
          String? cameraSerial;
          NikonConnectionConfig? config;

          if (_nikonAuthenticatedDeviceId != _connectedDeviceId) {
            final authRes = await _runNikonBlowfishAuth(
              savedCameras: savedCameras,
              clientName: clientName,
            );
            clientDeviceId = authRes.clientDeviceId;
            clientNonce = authRes.clientNonce;
            cameraSerial = authRes.cameraSerial;
            config = authRes.config;
            if (!authRes.authenticated) {
              _lastError ??=
                  '尼康 00002000 蓝牙鉴权未通过：请在相机进入「连接到智能设备 → 配对(蓝牙) → 开始配对」，或关闭 SnapBridge 后台占线后重试';
              notifyListeners();
              return BleWakeupOutcome(
                succeeded: false,
                clientDeviceId: clientDeviceId,
                clientNonce: clientNonce,
                diagnosticNote: _lastError,
              );
            }
          }

          // Match SnapBridge BleLibConnectionRepository.e() (disableConnectionRequest)
          // before writing 00002005=[0x01].
          try {
            final cp = await _native.bleReadCharacteristic(
              serviceUuid: NikonBleUuids.smartDeviceService,
              characteristicUuid: NikonBleUuids.lssControlPointCharacteristic,
            );
            if (cp != null && cp.length >= 2 && (cp[1] & 0x0F) == 0x01) {
              final cleared = Uint8List.fromList(<int>[cp[0], cp[1] & 0xF0]);
              final cpOk = await _native.bleWriteCharacteristic(
                serviceUuid: NikonBleUuids.smartDeviceService,
                characteristicUuid: NikonBleUuids.lssControlPointCharacteristic,
                bytes: cleared,
              );
              _appendLog(
                direction: 'TX',
                uuid: NikonBleUuids.lssControlPointCharacteristic,
                payload: cleared,
                note: cpOk
                    ? 'Cleared Nikon 0x2008 ConnectionRequest flag'
                    : 'Failed to clear Nikon 0x2008 ConnectionRequest flag',
              );
            }
          } catch (e) {
            _appendLog(
              direction: 'ERR',
              uuid: NikonBleUuids.lssControlPointCharacteristic,
              payload: Uint8List(0),
              note: 'Best-effort 0x2008 ConnectionRequest clear error: $e',
            );
          }

          // Match SnapBridge CameraConnectByWiFiUseCase (j.smali:1469): read
          // 00002001 POWER_CONTROL right before writing 00002005=[0x01].
          try {
            final raw2001 = await _native.bleReadCharacteristic(
              serviceUuid: NikonBleUuids.smartDeviceService,
              characteristicUuid: NikonBleUuids.powerControlCharacteristic,
            );
            final powerState = NikonPowerControlState.tryDecode(raw2001);
            _appendLog(
              direction: 'RX',
              uuid: NikonBleUuids.powerControlCharacteristic,
              payload: raw2001 ?? Uint8List(0),
              note: 'Nikon 0x2001 POWER_CONTROL = ${powerState.label}',
            );
          } catch (e) {
            _appendLog(
              direction: 'ERR',
              uuid: NikonBleUuids.powerControlCharacteristic,
              payload: Uint8List(0),
              note: 'Best-effort 0x2001 POWER_CONTROL read error: $e',
            );
          }

          final wakeBytes = Uint8List.fromList(const <int>[0x01]);
          final ok = await _native.bleWriteCharacteristic(
            serviceUuid: NikonBleUuids.smartDeviceService,
            characteristicUuid:
                NikonBleUuids.connectionEstablishmentCharacteristic,
            bytes: wakeBytes,
          );
          _appendLog(
            direction: 'TX',
            uuid: NikonBleUuids.connectionEstablishmentCharacteristic,
            payload: wakeBytes,
            note: ok
                ? 'Nikon 0x2005 [0x01] Wi-Fi AP wakeup sent'
                : 'Nikon 0x2005 [0x01] wakeup write failed',
          );
          if (!ok) {
            _lastError ??= '写入尼康 00002005 Wi-Fi 唤醒指令失败';
          } else {
            // Match SnapBridge CameraConnectByWiFiUseCase (j.smali:2073): read
            // 00002004 CONNECTION_CONFIGURATION after 00002005=[0x01] (gives
            // firmware a clean GATT round-trip & refreshes encrypted Wi-Fi creds).
            final authCtx = _nikonAuthSession;
            if (authCtx != null) {
              try {
                final postWake2004 = await _native.bleReadCharacteristic(
                  serviceUuid: NikonBleUuids.smartDeviceService,
                  characteristicUuid: NikonBleUuids.connectionConfigCharacteristic,
                );
                if (postWake2004 != null && postWake2004.length >= 98) {
                  final refreshed =
                      NikonBleAuthHandshake.tryDecryptConnectionConfig(
                    encrypted2004: postWake2004,
                    key1: authCtx.key1,
                    key2: authCtx.key2,
                    saltIndex: authCtx.saltIndex,
                    stage1Frame: authCtx.stage1Frame,
                    stage2Frame: authCtx.stage2Frame,
                  );
                  if (refreshed != null) {
                    config = refreshed;
                    final effectiveStore = savedCameras ?? _savedCameras;
                    final effectiveClientId = clientDeviceId ??
                        effectiveStore?.forBrand(CameraBrand.nikon)?.bleClientDeviceId;
                    final effectiveNonce = clientNonce ??
                        effectiveStore?.forBrand(CameraBrand.nikon)?.bleClientNonce;
                    if (effectiveStore != null &&
                        effectiveClientId != null &&
                        effectiveNonce != null) {
                      _savedCameras = effectiveStore;
                      await _persistNikonIdentity(
                        clientDeviceId: effectiveClientId,
                        clientNonce: effectiveNonce,
                        cameraSerial: cameraSerial,
                        wifiSsid: refreshed.ssid,
                        wifiPassphrase: refreshed.passphrase,
                      );
                    }
                  }
                }
              } catch (e) {
                _appendLog(
                  direction: 'ERR',
                  uuid: NikonBleUuids.connectionConfigCharacteristic,
                  payload: Uint8List(0),
                  note: 'Best-effort post-0x2005 0x2004 read error: $e',
                );
              }
            }
            // Nikon Z bodies keep Wi-Fi AP down until the active BLE GATT link
            // is gracefully released after 00002005=[0x01] (verified in SnapBridge j.smali).
            try {
              await _native.bleSetGpsSyncEnabled(false);
              await _native.bleDisconnect();
            } catch (e) {
              _appendLog(
                direction: 'ERR',
                uuid: NikonBleUuids.connectionEstablishmentCharacteristic,
                payload: Uint8List(0),
                note: 'Best-effort BLE release after 0x2005 [0x01] failed: $e',
              );
            }
            _connected = false;
            _gpsSyncEnabled = false;
            _connectedDeviceId = null;
            _connectedDeviceName = null;
            _connectedBrand = null;
            _nikonAuthenticatedDeviceId = null;
            _nikonAuthSession = null;
            _failPendingCharWaiters('尼康蓝牙唤醒已发送，释放 BLE 链路以启动相机 Wi-Fi 热点');
          }
          notifyListeners();
          return BleWakeupOutcome(
            succeeded: ok,
            ssid: config?.ssid,
            passphrase: config?.passphrase,
            clientDeviceId: clientDeviceId,
            clientNonce: clientNonce,
            cameraSerial: cameraSerial,
            diagnosticNote: ok ? null : _lastError,
          );
        } catch (e) {
          _lastError ??=
              '尼康蓝牙鉴权/唤醒失败：$e（首次配对请在 Z5「连接到智能设备 → 配对(蓝牙) → 开始配对」或关闭 SnapBridge 后台占线）';
          notifyListeners();
          return BleWakeupOutcome(
            succeeded: false,
            diagnosticNote: _lastError,
          );
        }

      case CameraBrand.canon:
        try {
          _clearBufferedNotificationsFor(CanonBleUuids.wifiStatusCharacteristic);
          final driver = CanonBleWakeupDriver(
            enableNotifications: (serviceUuid, charUuid) async {
              final ok = await _native.bleEnableSubscription(
                characteristicUuid: charUuid,
                indication: false,
              );
              if (!ok) {
                throw CanonBleWakeupException(
                  '无法订阅佳能 $charUuid 状态通知',
                  phase: CanonBleWakeupPhase.subscribing,
                );
              }
            },
            writeCharacteristic: (serviceUuid, charUuid, value) async {
              final ok = await _native.bleWriteCharacteristic(
                serviceUuid: serviceUuid,
                characteristicUuid: charUuid,
                bytes: value,
              );
              if (!ok) {
                throw CanonBleWakeupException(
                  '写入佳能特征 $charUuid 失败',
                );
              }
            },
            readCharacteristic: (serviceUuid, charUuid) async {
              final bytes = await _native.bleReadCharacteristic(
                serviceUuid: serviceUuid,
                characteristicUuid: charUuid,
              );
              if (bytes == null) {
                throw CanonBleWakeupException(
                  '读取佳能特征 $charUuid 失败',
                );
              }
              return bytes;
            },
            waitForStatusNotification: (serviceUuid, charUuid, timeout) {
              return waitForCharacteristicChange(charUuid, timeout: timeout);
            },
            clientName: await _resolveClientName(
              override: clientName,
              store: savedCameras,
            ),
          );
          final res = await driver.wakeup();
          _appendLog(
            direction: 'RX',
            uuid: CanonBleUuids.wifiSsidCharacteristic,
            payload: res.statusBytes,
            note: 'Canon BLE Wi-Fi wakeup ready (ssid=${res.ssid})',
          );
          notifyListeners();
          return BleWakeupOutcome(
            succeeded: true,
            ssid: res.ssid,
            passphrase: res.passphrase,
          );
        } catch (e) {
          _lastError = '佳能 BLE 唤醒失败：$e';
          notifyListeners();
          return BleWakeupOutcome(
            succeeded: false,
            diagnosticNote: _lastError,
          );
        }

      case CameraBrand.sony:
        final adv = activeSonyAdvInfo;
        final ssidBytes = await _native.bleReadCharacteristic(
          serviceUuid: SonyBleUuids.cameraControlService,
          characteristicUuid: SonyBleUuids.wifiSsidCharacteristic,
        );
        final passBytes = await _native.bleReadCharacteristic(
          serviceUuid: SonyBleUuids.cameraControlService,
          characteristicUuid: SonyBleUuids.wifiPasswordCharacteristic,
        );
        final creds = SonyBleCredentialParser.tryParse(
          ssidBytes: ssidBytes,
          passwordBytes: passBytes,
        );
        final advSummary = adv == null
            ? '未解析到索尼 0x012D 广播标记'
            : '关机唤醒=${adv.wirelessPowerOnEnabled ? "已开启" : "未开启"} · '
                'Wi-Fi 交接支持=${adv.wifiHandoverSupported ? "支持" : "未知"}';
        final diag = creds != null
            ? '已从索尼 CC06/CC07 读取热点「${creds.ssid}」（$advSummary；索尼 CC02 唤醒指令未公开，若热点未开启请在机身「智能手机连接」打开 Wi-Fi）'
            : '索尼 BLE 尚未公开 CC02 唤醒指令（$advSummary）；请在机身手动开启「传输/远程 → 智能手机连接」热点后直连';
        _appendLog(
          direction: 'INFO',
          uuid: SonyBleUuids.cameraControlService,
          payload: adv?.rawPayload ?? Uint8List(0),
          note: diag,
        );
        notifyListeners();
        return BleWakeupOutcome(
          succeeded: false,
          ssid: creds?.ssid,
          passphrase: creds?.passphrase,
          sonyAdvInfo: adv,
          diagnosticNote: diag,
        );

      case CameraBrand.fujifilm:
      case CameraBrand.hasselblad:
      case CameraBrand.generic:
        final diag = '${brand.displayName} 暂无公开验证的 BLE 唤醒指令，请先在机身手动开启相机 Wi-Fi 热点';
        _appendLog(
          direction: 'INFO',
          uuid: PowerOffWakeupCatalog.forBrand(brand).wakeupCharacteristicUuid,
          payload: Uint8List(0),
          note: diag,
        );
        notifyListeners();
        return BleWakeupOutcome(
          succeeded: false,
          diagnosticNote: diag,
        );
    }
  }

  /// Writes the brand-specific BLE Wi-Fi wakeup sequence to the camera's
  /// wakeup GATT characteristic so a powered-off camera raises its Wi-Fi AP.
  Future<bool> triggerWifiWakeup({
    CameraBrand? brand,
    String? serviceUuid,
    String? characteristicUuid,
    List<int>? payloadBytes,
  }) async {
    if (serviceUuid == null &&
        characteristicUuid == null &&
        payloadBytes == null) {
      final resolvedBrand = brand ??
          _inferBrandForDevice(
            deviceId: _connectedDeviceId,
            deviceName: _connectedDeviceName,
          );
      final outcome = await wakeupCameraWifi(
        brand: resolvedBrand,
        savedCameras: _savedCameras,
      );
      return outcome.succeeded;
    }

    final targetService = serviceUuid ?? NikonBleUuids.smartDeviceService;
    final targetChar =
        characteristicUuid ?? NikonBleUuids.connectionEstablishmentCharacteristic;
    final bytes = Uint8List.fromList(
      (payloadBytes != null && payloadBytes.isNotEmpty)
          ? payloadBytes
          : const <int>[0x01],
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
          ? 'BLE Wi-Fi high-speed wakeup pulse sent'
          : 'BLE Wi-Fi wakeup write did not acknowledge',
    );
    notifyListeners();
    return ok;
  }

  /// Honestly writes the verified remote sleep payload over BLE ONLY when
  /// connected and the brand has a verified sleep opcode (`[0x80]` on Nikon
  /// `00002005`, `[0x00]` on Canon `00020002`). Returns `false` if BLE is
  /// disconnected or the brand lacks a verified sleep command.
  Future<bool> triggerRemoteSleep({
    CameraBrand? brand,
    SavedCameraStore? savedCameras,
    String? serviceUuid,
    String? characteristicUuid,
    List<int>? payloadBytes,
  }) async {
    final resolvedBrand = brand ??
        _inferBrandForDevice(
          deviceId: _connectedDeviceId,
          deviceName: _connectedDeviceName,
          serviceUuid: serviceUuid,
        );

    final String targetService;
    final String targetChar;
    final Uint8List bytes;

    if (serviceUuid != null &&
        characteristicUuid != null &&
        payloadBytes != null &&
        payloadBytes.isNotEmpty) {
      targetService = serviceUuid;
      targetChar = characteristicUuid;
      bytes = Uint8List.fromList(payloadBytes);
    } else if (resolvedBrand == CameraBrand.nikon) {
      targetService = NikonBleUuids.smartDeviceService;
      targetChar = NikonBleUuids.connectionEstablishmentCharacteristic;
      bytes = Uint8List.fromList(const <int>[0x80]);
    } else if (resolvedBrand == CameraBrand.canon) {
      targetService = CanonBleUuids.wifiService;
      targetChar = CanonBleUuids.wifiCommandCharacteristic;
      bytes = CanonBleCodec.stopWifiCommand;
    } else if (_simulatedBle) {
      final profile = PowerOffWakeupCatalog.forBrand(resolvedBrand);
      targetService = profile.bleServiceUuid;
      targetChar = profile.wakeupCharacteristicUuid;
      bytes = Uint8List.fromList(
        profile.sleepPayloadBytes.isNotEmpty
            ? profile.sleepPayloadBytes
            : const <int>[0x00],
      );
    } else {
      return false;
    }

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

    if (resolvedBrand == CameraBrand.nikon &&
        _nikonAuthenticatedDeviceId != _connectedDeviceId) {
      try {
        final authRes = await _runNikonBlowfishAuth(
          savedCameras: savedCameras ?? _savedCameras,
        );
        if (!authRes.authenticated) {
          return false;
        }
      } catch (_) {
        return false;
      }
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

  void _appendLog({
    required String direction,
    required String uuid,
    required Uint8List payload,
    required String note,
  }) {
    final entry = GattLogEntry(
      timestamp: DateTime.now(),
      direction: direction,
      characteristicUuid: uuid,
      payload: payload,
      note: note,
    );
    _logs.insert(0, entry);
    if (kDebugMode) {
      debugPrint('[BLE-GATT] $direction $uuid | ${entry.hexPayload} | $note');
    }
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
    _disposed = true;
    _sub?.cancel();
    _failPendingCharWaiters('BleGpsController disposed');
    _charChanges.close();
    super.dispose();
  }
}
