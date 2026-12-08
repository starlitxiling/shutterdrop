import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'models.dart';

class ShutterDropNative {
  ShutterDropNative._();

  static final ShutterDropNative instance = ShutterDropNative._();

  static const MethodChannel _method = MethodChannel('dev.shutterdrop.app/camera');
  static const EventChannel _events = EventChannel('dev.shutterdrop.app/events');

  StreamController<NativeEvent>? _eventController;
  StreamSubscription<Object?>? _platformEventSub;
  Future<void>? _pendingCancel;
  int _listenGeneration = 0;

  Stream<NativeEvent> get nativeEvents {
    if (kIsWeb) {
      return const Stream<NativeEvent>.empty();
    }
    _eventController ??= StreamController<NativeEvent>.broadcast(
      onListen: _startPlatformEvents,
      onCancel: _stopPlatformEvents,
    );
    return _eventController!.stream;
  }

  Future<void> _startPlatformEvents() async {
    final gen = ++_listenGeneration;
    final pendingCancel = _pendingCancel;
    if (pendingCancel != null) {
      await pendingCancel;
      if (gen != _listenGeneration) return;
    }
    final Map<Object?, Object?>? caps;
    try {
      caps = await _invokeSafe<Map<Object?, Object?>>('getCapabilities');
    } on Object catch (e) {
      debugPrint('ShutterDropNative nativeEvents init failed: $e');
      return;
    }
    final controller = _eventController;
    if (caps == null ||
        gen != _listenGeneration ||
        controller == null ||
        !controller.hasListener ||
        controller.isClosed) {
      return;
    }
    _platformEventSub = _events.receiveBroadcastStream().listen(
      (event) {
        if (event is Map<Object?, Object?>) {
          final activeController = _eventController;
          if (activeController != null && !activeController.isClosed) {
            activeController.add(NativeEvent.fromMap(event));
          }
        }
      },
      onError: (Object error) {
        debugPrint('ShutterDropNative nativeEvents error: $error');
      },
      onDone: () {
        _platformEventSub = null;
      },
    );
  }

  void _stopPlatformEvents() {
    ++_listenGeneration;
    final sub = _platformEventSub;
    _platformEventSub = null;
    if (sub != null) {
      final cancelFuture = sub.cancel().catchError((Object _) {});
      _pendingCancel = cancelFuture;
      unawaited(
        cancelFuture.whenComplete(() {
          if (identical(_pendingCancel, cancelFuture)) {
            _pendingCancel = null;
          }
        }),
      );
    }
  }

  @visibleForTesting
  Future<void> resetEventStreamForTesting() async {
    ++_listenGeneration;
    final pending = _pendingCancel;
    _pendingCancel = null;
    if (pending != null) {
      await pending;
    }
    final sub = _platformEventSub;
    _platformEventSub = null;
    if (sub != null) {
      await sub.cancel();
    }
    final controller = _eventController;
    _eventController = null;
    if (controller != null && !controller.isClosed) {
      await controller.close();
    }
  }

  Future<T?> _invokeSafe<T>(
    String methodName, [
    Map<String, Object?>? arguments,
  ]) async {
    if (kIsWeb) return null;
    try {
      return await _method.invokeMethod<T>(methodName, arguments);
    } on MissingPluginException {
      return null;
    }
  }

  Future<PlatformCapabilities> getCapabilities() async {
    if (kIsWeb) return PlatformCapabilities.webFallback;
    final map = await _invokeSafe<Map<Object?, Object?>>('getCapabilities');
    if (map == null) {
      return PlatformCapabilities(
        platform: defaultTargetPlatform.name,
        supportsUsbHostPtp: false,
        supportsWifiNetworkBinding: false,
        supportsBleGatt: false,
        supportsNativeGallerySave: false,
        supportsNativeShare: false,
      );
    }
    return PlatformCapabilities.fromMap(map);
  }

  // --- USB-C Multi-Brand Camera Bridge ---

  Future<List<NativeUsbCamera>> listUsbCameras() async {
    final list = await _invokeSafe<List<Object?>>('listUsbCameras');
    if (list == null) return const [];
    return list
        .whereType<Map<Object?, Object?>>()
        .map(NativeUsbCamera.fromMap)
        .toList(growable: false);
  }

  Future<bool> openUsbSession(String deviceId) async {
    final ok = await _invokeSafe<bool>('openUsbSession', {'deviceId': deviceId});
    return ok == true;
  }

  Future<void> closeUsbSession() async {
    await _invokeSafe<void>('closeUsbSession');
  }

  Future<List<NativeUsbStorage>> usbListStorages() async {
    final list = await _invokeSafe<List<Object?>>('usbListStorages');
    if (list == null) return const [];
    return list
        .whereType<Map<Object?, Object?>>()
        .map(NativeUsbStorage.fromMap)
        .toList(growable: false);
  }

  Future<List<NativeUsbMediaEntry>> usbListMedia({
    int storageId = 0xFFFFFFFF,
    int offset = 0,
    int limit = 120,
  }) async {
    final list = await _invokeSafe<List<Object?>>('usbListMedia', {
      'storageId': storageId,
      'offset': offset,
      'limit': limit,
    });
    if (list == null) return const [];
    return list
        .whereType<Map<Object?, Object?>>()
        .map(NativeUsbMediaEntry.fromMap)
        .toList(growable: false);
  }

  Future<Uint8List?> usbGetThumbnail(int handle) async {
    return _invokeSafe<Uint8List>('usbGetThumbnail', {'handle': handle});
  }

  Future<Uint8List?> usbGetLargePreview(int handle) async {
    return _invokeSafe<Uint8List>('usbGetLargePreview', {'handle': handle});
  }

  Future<bool> usbDownloadToFile({
    required int handle,
    required String targetPath,
  }) async {
    final ok = await _invokeSafe<bool>('usbDownloadToFile', {
      'handle': handle,
      'targetPath': targetPath,
    });
    return ok == true;
  }

  // --- Wi-Fi OS Binding, Network IP, Gallery Saver & Native Share ---

  Future<bool> bindToCameraWifi({
    required String ssid,
    required String passphrase,
    String? bssid,
  }) async {
    final normalizedBssid = bssid?.trim();
    final ok = await _invokeSafe<bool>('bindToCameraWifi', {
      'ssid': ssid,
      'passphrase': passphrase,
      if (normalizedBssid != null && normalizedBssid.isNotEmpty)
        'bssid': normalizedBssid,
    });
    return ok == true;
  }

  Future<WifiBindResult> bindToCameraWifiDetailed({
    required String ssid,
    required String passphrase,
    String? bssid,
  }) async {
    final normalizedBssid = bssid?.trim();
    final map = await _invokeSafe<Map<Object?, Object?>>(
      'bindToCameraWifiDetailed',
      {
        'ssid': ssid,
        'passphrase': passphrase,
        if (normalizedBssid != null && normalizedBssid.isNotEmpty)
          'bssid': normalizedBssid,
      },
    );
    if (map == null) return WifiBindResult.failed;
    return WifiBindResult.fromMap(map);
  }

  Future<WifiBindResult> bindToCameraWifiByPrefix({
    required String ssidPrefix,
    String passphrase = '',
  }) async {
    final map = await _invokeSafe<Map<Object?, Object?>>(
      'bindToCameraWifiByPrefix',
      {
        'ssidPrefix': ssidPrefix,
        'passphrase': passphrase,
      },
    );
    if (map == null) return WifiBindResult.failed;
    return WifiBindResult.fromMap(map);
  }

  Future<WifiBindResult> bindToCurrentCameraWifi() async {
    final map = await _invokeSafe<Map<Object?, Object?>>(
      'bindToCurrentCameraWifi',
    );
    if (map == null) return WifiBindResult.failed;
    return WifiBindResult.fromMap(map);
  }

  Future<bool> isVpnActive() async {
    final active = await _invokeSafe<bool>('isVpnActive');
    return active == true;
  }

  Future<bool> openVpnSettings() async {
    final ok = await _invokeSafe<bool>('openVpnSettings');
    return ok == true;
  }

  Future<bool> bindToCellularInternet() async {
    final ok = await _invokeSafe<bool>('bindToCellularInternet');
    return ok == true;
  }

  Future<void> unbindCellularInternet() async {
    await _invokeSafe<void>('unbindCellularInternet');
  }

  Future<bool> openWifiSettingsPanel() async {
    final ok = await _invokeSafe<bool>('openWifiSettingsPanel');
    return ok == true;
  }

  Future<void> cancelWifiBind() async {
    await _invokeSafe<void>('cancelWifiBind');
  }

  Future<void> unbindCameraWifi() async {
    await _invokeSafe<void>('unbindCameraWifi');
  }

  Future<String?> getLocalIpAddress() async {
    return _invokeSafe<String>('getLocalIpAddress');
  }

  Future<String?> getSystemHttpProxy() async {
    return _invokeSafe<String>('getSystemHttpProxy');
  }

  Future<LocalNetworkInfo> getLocalNetworkInfo() async {
    final map = await _invokeSafe<Map<Object?, Object?>>('getLocalNetworkInfo');
    if (map == null) return LocalNetworkInfo.empty;
    return LocalNetworkInfo.fromMap(map);
  }

  Future<bool> openHotspotSettings() async {
    final ok = await _invokeSafe<bool>('openHotspotSettings');
    return ok == true;
  }

  Future<bool> saveToGallery({
    required String filePath,
    required String filename,
    required String mimeType,
    String albumName = 'ShutterDrop',
  }) async {
    final ok = await _invokeSafe<bool>('saveToGallery', {
      'filePath': filePath,
      'filename': filename,
      'mimeType': mimeType,
      'albumName': albumName,
    });
    return ok == true;
  }

  Future<bool> shareFile({
    required String filePath,
    required String mimeType,
    String? text,
  }) async {
    final ok = await _invokeSafe<bool>('shareFile', {
      'filePath': filePath,
      'mimeType': mimeType,
      if (text != null) 'text': text,
    });
    return ok == true;
  }

  // --- Generic BLE Companion & GPS ---

  Future<bool> requestBlePermissions() async {
    final ok = await _invokeSafe<bool>('requestBlePermissions');
    return ok == true;
  }

  Future<bool> requestLocationPermission() async {
    final ok = await _invokeSafe<bool>('requestLocationPermission');
    return ok == true;
  }

  // --- Foreground Service, Notifications & Auto-Sleep on App Close ---

  Future<bool> requestNotificationPermission() async {
    final ok = await _invokeSafe<bool>('requestNotificationPermission');
    return ok == true;
  }

  Future<bool> getAutoSleepOnClose() async {
    final enabled = await _invokeSafe<bool>('getAutoSleepOnClose');
    return enabled ?? true;
  }

  Future<void> setAutoSleepOnClose({
    required bool enabled,
    String? sleepCharacteristicUuid,
    Uint8List? sleepPayload,
  }) async {
    await _invokeSafe<void>('setAutoSleepOnClose', {
      'enabled': enabled,
      if (sleepCharacteristicUuid != null &&
          sleepCharacteristicUuid.trim().isNotEmpty)
        'sleepCharacteristicUuid': sleepCharacteristicUuid.trim(),
      if (sleepPayload != null && sleepPayload.isNotEmpty)
        'sleepPayload': sleepPayload,
    });
  }

  Future<bool> updateForegroundService({
    required String mode,
    required String title,
    required String text,
    String? bigText,
    String? subText,
    int? progress,
    int? maxProgress,
    String? cameraModel,
    int? completedCount,
    int? totalCount,
    bool? autoSleepOnClose,
    String? sleepCharacteristicUuid,
    Uint8List? sleepPayload,
    bool stopForegroundOnAlert = false,
  }) async {
    final ok = await _invokeSafe<bool>('updateForegroundService', {
      'mode': mode,
      'title': title,
      'text': text,
      if (bigText != null) 'bigText': bigText,
      if (subText != null) 'subText': subText,
      if (progress != null) 'progress': progress,
      if (maxProgress != null) 'maxProgress': maxProgress,
      if (cameraModel != null) 'cameraModel': cameraModel,
      if (completedCount != null) 'completedCount': completedCount,
      if (totalCount != null) 'totalCount': totalCount,
      if (autoSleepOnClose != null) 'autoSleepOnClose': autoSleepOnClose,
      if (sleepCharacteristicUuid != null &&
          sleepCharacteristicUuid.trim().isNotEmpty)
        'sleepCharacteristicUuid': sleepCharacteristicUuid.trim(),
      if (sleepPayload != null && sleepPayload.isNotEmpty)
        'sleepPayload': sleepPayload,
      if (stopForegroundOnAlert) 'stopForegroundOnAlert': true,
    });
    return ok == true;
  }

  Future<void> stopForegroundService({bool cancelAlerts = false}) async {
    await _invokeSafe<void>('stopForegroundService', {
      if (cancelAlerts) 'cancelAlerts': true,
    });
  }

  Future<void> bleStartScan({String? serviceUuid}) async {
    await _invokeSafe<void>('bleStartScan', {
      if (serviceUuid != null) 'serviceUuid': serviceUuid,
    });
  }

  Future<void> bleStopScan() async {
    await _invokeSafe<void>('bleStopScan');
  }

  Future<bool> bleConnect(String deviceId, {String? serviceUuid}) async {
    final ok = await _invokeSafe<bool>('bleConnect', {
      'deviceId': deviceId,
      if (serviceUuid != null) 'serviceUuid': serviceUuid,
    });
    return ok == true;
  }

  Future<void> bleDisconnect() async {
    await _invokeSafe<void>('bleDisconnect');
  }

  Future<bool> bleWriteCharacteristic({
    required String serviceUuid,
    required String characteristicUuid,
    required Uint8List bytes,
  }) async {
    final ok = await _invokeSafe<bool>('bleWriteCharacteristic', {
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
      'bytes': bytes,
    });
    return ok == true;
  }

  Future<Uint8List?> bleReadCharacteristic({
    required String serviceUuid,
    required String characteristicUuid,
  }) async {
    return _invokeSafe<Uint8List>('bleReadCharacteristic', {
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
    });
  }

  Future<void> bleSetGpsSyncEnabled(bool enabled) async {
    await _invokeSafe<void>('bleSetGpsSyncEnabled', {'enabled': enabled});
  }

  Future<bool> bleTriggerWifiWakeup({
    String? characteristicUuid,
    Uint8List? bytes,
  }) async {
    final ok = await _invokeSafe<bool>('bleTriggerWifiWakeup', {
      if (characteristicUuid != null) 'characteristicUuid': characteristicUuid,
      if (bytes != null) 'bytes': bytes,
    });
    return ok == true;
  }

  Future<bool> bleEnableSubscription({
    required String characteristicUuid,
    bool indication = false,
  }) async {
    final ok = await _invokeSafe<bool>('bleEnableSubscription', {
      'characteristicUuid': characteristicUuid,
      'indication': indication,
    });
    return ok == true;
  }

  Future<bool> bleCreateBond(String deviceId) async {
    final ok = await _invokeSafe<bool>('bleCreateBond', {
      'deviceId': deviceId,
    });
    return ok == true;
  }

  Future<bool> bleHasClassicCameraBond({
    required String cameraName,
    String? serverDeviceName,
    String? fallbackName,
  }) async {
    final ok = await _invokeSafe<bool>('bleHasClassicCameraBond', {
      'cameraName': cameraName,
      if (serverDeviceName != null) 'serverDeviceName': serverDeviceName,
      if (fallbackName != null) 'fallbackName': fallbackName,
    });
    return ok == true;
  }

  Future<bool> blePairClassicCamera({
    required String cameraName,
    String? serverDeviceName,
    Duration timeout = const Duration(seconds: 45),
    bool forceRebond = false,
  }) async {
    final ok = await _invokeSafe<bool>('blePairClassicCamera', {
      'cameraName': cameraName,
      if (serverDeviceName != null) 'serverDeviceName': serverDeviceName,
      'timeoutMs': timeout.inMilliseconds,
      if (forceRebond) 'forceRebond': true,
    });
    return ok == true;
  }

  // --- Lightweight Cache & Ledger Persistence ---

  Future<PickedTextFile?> pickTextFile({
    List<String> extensions = const ['cube'],
  }) async {
    final map = await _invokeSafe<Map<Object?, Object?>>(
      'pickTextFile',
      {'extensions': extensions},
    );
    if (map == null) return null;
    return PickedTextFile.fromMap(map);
  }

  Future<PickedBinaryFile?> pickBinaryFile({
    List<String> extensions = const ['np3', 'cube'],
  }) async {
    final map = await _invokeSafe<Map<Object?, Object?>>(
      'pickBinaryFile',
      {'extensions': extensions},
    );
    if (map == null) return null;
    return PickedBinaryFile.fromMap(map);
  }

  Future<PickedLocalFile?> pickLocalMediaFile({
    bool preferGallery = true,
  }) async {
    final map = await _invokeSafe<Map<Object?, Object?>>(
      'pickLocalMediaFile',
      {'preferGallery': preferGallery},
    );
    if (map == null) return null;
    final picked = PickedLocalFile.fromMap(map);
    if (picked.filePath.isEmpty) return null;
    return picked;
  }

  Future<String?> getTempDirectory() async {
    return _invokeSafe<String>('getTempDirectory');
  }

  Future<List<String>> getStringList(String key) async {
    final list = await _invokeSafe<List<Object?>>('getStringList', {'key': key});
    if (list == null) return const [];
    return list.map((e) => e.toString()).toList(growable: false);
  }

  Future<void> setStringList(String key, List<String> values) async {
    await _invokeSafe<void>('setStringList', {
      'key': key,
      'values': values,
    });
  }

  // --- App Version & External Browser ---

  Future<String?> getAppVersion() async {
    final version = await _invokeSafe<String>('getAppVersion');
    if (version == null || version.trim().isEmpty) return null;
    return version.trim();
  }

  Future<bool> openExternalUrl(String url) async {
    final trimmed = url.trim();
    if (!trimmed.startsWith('https://') && !trimmed.startsWith('http://')) {
      return false;
    }
    final ok = await _invokeSafe<bool>('openExternalUrl', {'url': trimmed});
    return ok == true;
  }

  // --- Fast Native Image Compression (Guest Drop) ---

  /// Re-encodes [bytes] (PNG or oversized JPEG) to a crisp JPEG scaled to
  /// [maxEdge] on a native background thread. Returns `null` on unsupported
  /// platforms (Web / unit tests), allowing safe fallback to original bytes.
  Future<Uint8List?> encodeJpeg({
    required Uint8List bytes,
    int maxEdge = 2048,
    int quality = 88,
    int skipReencodeMaxBytes = 550 * 1024,
  }) async {
    if (bytes.isEmpty) return null;
    return _invokeSafe<Uint8List>('encodeJpeg', {
      'bytes': bytes,
      'maxEdge': maxEdge,
      'quality': quality,
      'skipReencodeMaxBytes': skipReencodeMaxBytes,
    });
  }
}
