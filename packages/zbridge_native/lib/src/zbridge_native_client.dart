import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'models.dart';

class ZBridgeNative {
  ZBridgeNative._();

  static final ZBridgeNative instance = ZBridgeNative._();

  static const MethodChannel _method = MethodChannel('dev.zbridge.app/camera');
  static const EventChannel _events = EventChannel('dev.zbridge.app/events');

  Stream<NativeEvent>? _eventStream;

  Stream<NativeEvent> get nativeEvents {
    if (kIsWeb) {
      return const Stream<NativeEvent>.empty();
    }
    _eventStream ??= _events
        .receiveBroadcastStream()
        .where((event) => event is Map<Object?, Object?>)
        .map((event) => NativeEvent.fromMap(event as Map<Object?, Object?>))
        .handleError((Object _) {
          // Handled safely if native platform listener detaches.
        });
    return _eventStream!;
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
      );
    }
    return PlatformCapabilities.fromMap(map);
  }

  // --- USB-C Camera Bridge ---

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

  Future<List<NativeUsbMediaEntry>> usbListMedia({
    int storageId = 0xFFFFFFFF,
    int offset = 0,
    int limit = 60,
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

  // --- Wi-Fi OS Binding & Gallery Saver ---

  Future<bool> bindToCameraWifi({
    required String ssid,
    required String passphrase,
  }) async {
    final ok = await _invokeSafe<bool>('bindToCameraWifi', {
      'ssid': ssid,
      'passphrase': passphrase,
    });
    return ok == true;
  }

  Future<void> unbindCameraWifi() async {
    await _invokeSafe<void>('unbindCameraWifi');
  }

  Future<bool> saveToGallery({
    required String filePath,
    required String filename,
    required String mimeType,
    String albumName = 'Z-Bridge',
  }) async {
    final ok = await _invokeSafe<bool>('saveToGallery', {
      'filePath': filePath,
      'filename': filename,
      'mimeType': mimeType,
      'albumName': albumName,
    });
    return ok == true;
  }

  // --- BLE Smart-Device & GPS ---

  Future<void> bleStartScan() async {
    await _invokeSafe<void>('bleStartScan');
  }

  Future<void> bleStopScan() async {
    await _invokeSafe<void>('bleStopScan');
  }

  Future<bool> bleConnect(String deviceId) async {
    final ok = await _invokeSafe<bool>('bleConnect', {'deviceId': deviceId});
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

  Future<bool> bleTriggerWifiWakeup() async {
    final ok = await _invokeSafe<bool>('bleTriggerWifiWakeup');
    return ok == true;
  }

  // --- Lightweight Cache & Ledger Persistence (avoids external JNI plugins) ---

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
}
