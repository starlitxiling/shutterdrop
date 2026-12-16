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

  Future<List<int>> usbGetObjectHandles({int storageId = 0xFFFFFFFF}) async {
    final list = await _invokeSafe<List<Object?>>('usbGetObjectHandles', {
      'storageId': storageId,
    });
    if (list == null) return const [];
    return list.whereType<num>().map((e) => e.toInt()).toList(growable: false);
  }

  Future<NativeUsbMediaEntry?> usbGetObjectInfo(int handle) async {
    final map = await _invokeSafe<Map<Object?, Object?>>('usbGetObjectInfo', {
      'handle': handle,
    });
    if (map == null) return null;
    return NativeUsbMediaEntry.fromMap(map);
  }

  Future<void> usbCancelTransfer() async {
    await _invokeSafe<bool>('usbCancelTransfer');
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
    int startOffset = 0,
    int? totalSize,
    bool append = false,
  }) async {
    final ok = await _invokeSafe<bool>('usbDownloadToFile', {
      'handle': handle,
      'targetPath': targetPath,
      if (startOffset > 0) 'startOffset': startOffset,
      if (totalSize != null && totalSize > 0) 'totalSize': totalSize,
      if (append || startOffset > 0) 'append': true,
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
    Duration? timeout,
  }) async {
    final normalizedBssid = bssid?.trim();
    final map = await _invokeSafe<Map<Object?, Object?>>(
      'bindToCameraWifiDetailed',
      {
        'ssid': ssid,
        'passphrase': passphrase,
        if (normalizedBssid != null && normalizedBssid.isNotEmpty)
          'bssid': normalizedBssid,
        if (timeout != null && timeout.inMilliseconds > 0)
          'timeoutMs': timeout.inMilliseconds,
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

  Future<bool> isWifiEnabled() async {
    final enabled = await _invokeSafe<bool>('isWifiEnabled');
    // Default true when plugin is absent (web/desktop/unit tests).
    return enabled ?? true;
  }

  Future<bool> ensureWifiEnabled({
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final enabled = await _invokeSafe<bool>('ensureWifiEnabled', {
      'timeoutMs': timeout.inMilliseconds,
    });
    return enabled ?? true;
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

  /// Saves [filePath] into the OS photo gallery and distinguishes real native
  /// failures (`false`) from missing native plugin / desktop test fallbacks
  /// (`null`).
  Future<bool?> saveToGalleryOrNull({
    required String filePath,
    required String filename,
    required String mimeType,
    String albumName = 'ShutterDrop',
    int? capturedAtMillis,
  }) {
    return _invokeSafe<bool>('saveToGallery', {
      'filePath': filePath,
      'filename': filename,
      'mimeType': mimeType,
      'albumName': albumName,
      if (capturedAtMillis != null && capturedAtMillis > 0)
        'capturedAtMillis': capturedAtMillis,
    });
  }

  Future<bool> saveToGallery({
    required String filePath,
    required String filename,
    required String mimeType,
    String albumName = 'ShutterDrop',
    int? capturedAtMillis,
  }) async {
    final ok = await saveToGalleryOrNull(
      filePath: filePath,
      filename: filename,
      mimeType: mimeType,
      albumName: albumName,
      capturedAtMillis: capturedAtMillis,
    );
    return ok == true;
  }

  Future<PendingMediaStoreWrite?> openPendingMediaStoreWrite({
    required String filename,
    required String mimeType,
    String albumName = 'ShutterDrop',
    int? capturedAtMillis,
  }) async {
    final map = await _invokeSafe<Map<Object?, Object?>>(
      'openPendingMediaStoreWrite',
      {
        'filename': filename,
        'mimeType': mimeType,
        'albumName': albumName,
        if (capturedAtMillis != null && capturedAtMillis > 0)
          'capturedAtMillis': capturedAtMillis,
      },
    );
    if (map == null) return null;
    final handle = PendingMediaStoreWrite.fromMap(map);
    if (handle.uri.isEmpty || handle.fd < 0) return null;
    return handle;
  }

  Future<bool> commitPendingMediaStoreWrite({
    required String uri,
    int? capturedAtMillis,
    bool isRaw = false,
  }) async {
    final ok = await _invokeSafe<bool>('commitPendingMediaStoreWrite', {
      'uri': uri,
      if (capturedAtMillis != null && capturedAtMillis > 0)
        'capturedAtMillis': capturedAtMillis,
      'isRaw': isRaw,
    });
    return ok == true;
  }

  Future<void> abortPendingMediaStoreWrite({required String uri}) async {
    if (uri.isEmpty) return;
    await _invokeSafe<void>('abortPendingMediaStoreWrite', {'uri': uri});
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
    bool includeLocation = false,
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
      if (includeLocation) 'includeLocation': true,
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

  Future<bool> bleConnect(
    String deviceId, {
    String? serviceUuid,
    bool deepSleepWakePulse = false,
  }) async {
    final ok = await _invokeSafe<bool>('bleConnect', {
      'deviceId': deviceId,
      if (serviceUuid != null) 'serviceUuid': serviceUuid,
      if (deepSleepWakePulse) 'deepSleepWakePulse': true,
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

  Future<int?> getAvailableStorageBytes() async {
    final raw = await _invokeSafe<num>('getAvailableStorageBytes');
    return raw?.toInt();
  }

  Future<Map<String, Object?>> getDevicePlatformInfo() async {
    final raw = await _invokeSafe<Map<Object?, Object?>>(
      'getDevicePlatformInfo',
    );
    if (raw == null) return const {};
    return {
      for (final entry in raw.entries) entry.key.toString(): entry.value,
    };
  }

  Future<bool> stampJpegExif({
    required String filePath,
    String? dateTimeOriginal,
    String? make,
    String? model,
    String? lensModel,
    String? focalLength,
    String? aperture,
    String? shutterSpeed,
    int? iso,
    bool stripGps = false,
  }) async {
    if (filePath.trim().isEmpty) return false;
    final ok = await _invokeSafe<bool>('stampJpegExif', {
      'filePath': filePath,
      if (dateTimeOriginal != null && dateTimeOriginal.trim().isNotEmpty)
        'dateTimeOriginal': dateTimeOriginal.trim(),
      if (make != null && make.trim().isNotEmpty) 'make': make.trim(),
      if (model != null && model.trim().isNotEmpty) 'model': model.trim(),
      if (lensModel != null && lensModel.trim().isNotEmpty)
        'lensModel': lensModel.trim(),
      if (focalLength != null && focalLength.trim().isNotEmpty)
        'focalLength': focalLength.trim(),
      if (aperture != null && aperture.trim().isNotEmpty)
        'aperture': aperture.trim(),
      if (shutterSpeed != null && shutterSpeed.trim().isNotEmpty)
        'shutterSpeed': shutterSpeed.trim(),
      if (iso != null && iso > 0) 'iso': iso,
      if (stripGps) 'stripGps': true,
    });
    return ok == true;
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

  /// Strict variant of [getStringList] that catches [MissingPluginException]
  /// only (returning `const []` in unit tests without a native channel) while
  /// letting [PlatformException] and other native channel errors propagate.
  Future<List<String>> getStringListStrict(String key) async {
    if (kIsWeb) return const [];
    try {
      final list = await _method.invokeMethod<List<Object?>>(
        'getStringList',
        {'key': key},
      );
      if (list == null) return const [];
      return list.map((e) => e.toString()).toList(growable: false);
    } on MissingPluginException {
      return const [];
    }
  }

  /// Strict variant of [setStringList] that catches [MissingPluginException]
  /// only (no-op in unit tests without a native channel) while letting
  /// [PlatformException] and other native channel errors propagate.
  Future<void> setStringListStrict(String key, List<String> values) async {
    if (kIsWeb) return;
    try {
      await _method.invokeMethod<void>('setStringList', {
        'key': key,
        'values': values,
      });
    } on MissingPluginException {
      return;
    }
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
  /// By default strips GPS coordinates while preserving safe camera/lens EXIF.
  Future<Uint8List?> encodeJpeg({
    required Uint8List bytes,
    int maxEdge = 2048,
    int quality = 88,
    int skipReencodeMaxBytes = 550 * 1024,
    bool stripGps = true,
    bool preserveSafeExif = true,
  }) async {
    if (bytes.isEmpty) return null;
    return _invokeSafe<Uint8List>('encodeJpeg', {
      'bytes': bytes,
      'maxEdge': maxEdge,
      'quality': quality,
      'skipReencodeMaxBytes': skipReencodeMaxBytes,
      'stripGps': stripGps,
      'preserveSafeExif': preserveSafeExif,
    });
  }

  /// File-to-file native JPEG encoder/downscaler (avoids crossing JNI with
  /// large uncompressed byte buffers). Returns `true` when [outputPath] was written.
  Future<bool> encodeJpegFile({
    required String inputPath,
    required String outputPath,
    int maxEdge = 2048,
    int quality = 88,
    int skipReencodeMaxBytes = 550 * 1024,
    bool stripGps = true,
    bool preserveSafeExif = true,
  }) async {
    if (inputPath.trim().isEmpty || outputPath.trim().isEmpty) return false;
    final ok = await _invokeSafe<bool>('encodeJpegFile', {
      'inputPath': inputPath,
      'outputPath': outputPath,
      'maxEdge': maxEdge,
      'quality': quality,
      'skipReencodeMaxBytes': skipReencodeMaxBytes,
      'stripGps': stripGps,
      'preserveSafeExif': preserveSafeExif,
    });
    return ok == true;
  }

  // --- Multi-File Native Share (Nearby Share / Quick Share / OS Sheet) ---

  Future<bool> shareFiles({
    required List<String> filePaths,
    String mimeType = 'image/*',
    String? text,
  }) async {
    if (filePaths.isEmpty) return false;
    final ok = await _invokeSafe<bool>('shareFiles', {
      'filePaths': filePaths,
      'mimeType': mimeType,
      if (text != null) 'text': text,
    });
    return ok == true;
  }

  // --- Camera Wi-Fi State, Keep-Screen-On & LocalOnlyHotspot ---

  Future<bool> isCameraWifiBound() async {
    final bound = await _invokeSafe<bool>('isCameraWifiBound');
    return bound == true;
  }

  Future<void> unbindCameraWifiAndWait({
    Duration timeout = const Duration(milliseconds: 800),
  }) async {
    final handled = await _invokeSafe<bool>('unbindCameraWifiAndWait', {
      'timeoutMs': timeout.inMilliseconds,
    });
    if (handled != true) {
      await unbindCameraWifi();
    }
  }

  Future<void> setKeepScreenOn(bool enabled) async {
    await _invokeSafe<bool>('setKeepScreenOn', {'enabled': enabled});
  }

  Future<HotspotPermissionStatus> hasHotspotPermission() async {
    final map = await _invokeSafe<Map<Object?, Object?>>('hasHotspotPermission');
    if (map == null) {
      return const HotspotPermissionStatus(
        granted: false,
        locationEnabled: true,
        sdkInt: 0,
      );
    }
    return HotspotPermissionStatus(
      granted: map['granted'] == true,
      locationEnabled: map['locationEnabled'] != false,
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
    );
  }

  Future<bool> requestHotspotPermission() async {
    final ok = await _invokeSafe<bool>('requestHotspotPermission');
    return ok == true;
  }

  Future<LocalOnlyHotspotStartResult> startLocalOnlyHotspot() async {
    final map = await _invokeSafe<Map<Object?, Object?>>('startLocalOnlyHotspot');
    if (map == null) {
      return const LocalOnlyHotspotStartResult(
        ok: false,
        reason: 'platform_unavailable',
      );
    }
    return LocalOnlyHotspotStartResult(
      ok: map['ok'] == true,
      ssid: (map['ssid'] as String?)?.trim() ?? '',
      passphrase: (map['passphrase'] as String?)?.trim() ?? '',
      ip: (map['ip'] as String?)?.trim(),
      interfaceName: (map['interfaceName'] as String?)?.trim(),
      reusedExisting: map['reusedExisting'] == true,
      reason: (map['reason'] as String?)?.trim(),
      needsLocationService: map['needsLocationService'] == true,
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> stopLocalOnlyHotspot() async {
    await _invokeSafe<void>('stopLocalOnlyHotspot');
  }

  Future<String?> detectHotspotGatewayIp() async {
    final map = await _invokeSafe<Map<Object?, Object?>>('detectHotspotGatewayIp');
    final ip = (map?['ip'] as String?)?.trim();
    return (ip != null && ip.isNotEmpty) ? ip : null;
  }

  // --- Per-Network Native Streaming Multipart Upload (Cellular Isolation) ---

  Future<NativeMultipartUploadResult?> nativeMultipartUpload({
    required String uploadId,
    required String url,
    required String filePath,
    String fieldName = 'file',
    required String filename,
    required String mimeType,
    Map<String, String> extraFields = const <String, String>{},
    bool preferCellular = false,
    Duration connectTimeout = const Duration(seconds: 6),
    Duration readTimeout = const Duration(seconds: 60),
  }) async {
    final map = await _invokeSafe<Map<Object?, Object?>>('nativeMultipartUpload', {
      'uploadId': uploadId,
      'url': url,
      'filePath': filePath,
      'fieldName': fieldName,
      'filename': filename,
      'mimeType': mimeType,
      'extraFields': extraFields,
      'preferCellular': preferCellular,
      'connectTimeoutMs': connectTimeout.inMilliseconds,
      'readTimeoutMs': readTimeout.inMilliseconds,
    });
    if (map == null) return null;
    return NativeMultipartUploadResult(
      ok: map['ok'] == true,
      statusCode: (map['statusCode'] as num?)?.toInt() ?? 0,
      body: (map['body'] as String?) ?? '',
      errorKind: (map['errorKind'] as String?)?.trim(),
      errorMessage: (map['errorMessage'] as String?)?.trim(),
    );
  }

  Future<void> cancelNativeUpload(String uploadId) async {
    if (uploadId.isEmpty) return;
    await _invokeSafe<void>('cancelNativeUpload', {'uploadId': uploadId});
  }
}

class HotspotPermissionStatus {
  const HotspotPermissionStatus({
    required this.granted,
    required this.locationEnabled,
    required this.sdkInt,
  });

  final bool granted;
  final bool locationEnabled;
  final int sdkInt;
}

class LocalOnlyHotspotStartResult {
  const LocalOnlyHotspotStartResult({
    required this.ok,
    this.ssid = '',
    this.passphrase = '',
    this.ip,
    this.interfaceName,
    this.reusedExisting = false,
    this.reason,
    this.needsLocationService = false,
    this.sdkInt = 0,
  });

  final bool ok;
  final String ssid;
  final String passphrase;
  final String? ip;
  final String? interfaceName;
  final bool reusedExisting;
  final String? reason;
  final bool needsLocationService;
  final int sdkInt;
}

class NativeMultipartUploadResult {
  const NativeMultipartUploadResult({
    required this.ok,
    required this.statusCode,
    required this.body,
    this.errorKind,
    this.errorMessage,
  });

  final bool ok;
  final int statusCode;
  final String body;
  final String? errorKind;
  final String? errorMessage;
}
