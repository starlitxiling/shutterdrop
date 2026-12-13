import 'dart:typed_data';

class NativeUsbCamera {
  const NativeUsbCamera({
    required this.deviceId,
    required this.vendorId,
    required this.productId,
    required this.productName,
    required this.manufacturerName,
    required this.hasPermission,
  });

  final String deviceId;
  final int vendorId;
  final int productId;
  final String productName;
  final String manufacturerName;
  final bool hasPermission;

  factory NativeUsbCamera.fromMap(Map<Object?, Object?> map) {
    return NativeUsbCamera(
      deviceId: (map['deviceId'] ?? '').toString(),
      vendorId: (map['vendorId'] as num?)?.toInt() ?? 0,
      productId: (map['productId'] as num?)?.toInt() ?? 0,
      productName: (map['productName'] ?? 'USB Camera').toString(),
      manufacturerName: (map['manufacturerName'] ?? 'Camera').toString(),
      hasPermission: map['hasPermission'] == true,
    );
  }
}

class NativeUsbStorage {
  const NativeUsbStorage({
    required this.storageId,
    required this.label,
    required this.maxCapacityBytes,
    required this.freeSpaceBytes,
  });

  final int storageId;
  final String label;
  final int maxCapacityBytes;
  final int freeSpaceBytes;

  factory NativeUsbStorage.fromMap(Map<Object?, Object?> map) {
    return NativeUsbStorage(
      storageId: (map['storageId'] as num?)?.toInt() ?? 0x00010001,
      label: (map['label'] ?? '存储槽 1').toString(),
      maxCapacityBytes: (map['maxCapacityBytes'] as num?)?.toInt() ?? 0,
      freeSpaceBytes: (map['freeSpaceBytes'] as num?)?.toInt() ?? 0,
    );
  }
}

class NativeUsbMediaEntry {
  const NativeUsbMediaEntry({
    required this.handle,
    required this.storageId,
    required this.filename,
    required this.formatCode,
    required this.sizeBytes,
    this.width = 0,
    this.height = 0,
    this.captureTimestampMs,
  });

  final int handle;
  final int storageId;
  final String filename;
  final int formatCode;
  final int sizeBytes;
  final int width;
  final int height;
  final int? captureTimestampMs;

  factory NativeUsbMediaEntry.fromMap(Map<Object?, Object?> map) {
    return NativeUsbMediaEntry(
      handle: (map['handle'] as num?)?.toInt() ?? 0,
      storageId: (map['storageId'] as num?)?.toInt() ?? 0x00010001,
      filename: (map['filename'] ?? '').toString(),
      formatCode: (map['formatCode'] as num?)?.toInt() ?? 0x3801,
      sizeBytes: (map['sizeBytes'] as num?)?.toInt() ?? 0,
      width: (map['width'] as num?)?.toInt() ?? 0,
      height: (map['height'] as num?)?.toInt() ?? 0,
      captureTimestampMs: (map['captureTimestampMs'] as num?)?.toInt(),
    );
  }
}

class NativeBleDevice {
  const NativeBleDevice({
    required this.deviceId,
    required this.name,
    required this.rssi,
    this.bonded = false,
    this.isCamera = false,
    this.fromLiveScan = false,
    this.manufacturerCompanyId,
    this.manufacturerData = const [],
  });

  final String deviceId;
  final String name;
  final int rssi;
  final bool bonded;
  final bool isCamera;
  final bool fromLiveScan;
  final int? manufacturerCompanyId;
  final List<int> manufacturerData;

  factory NativeBleDevice.fromMap(Map<Object?, Object?> map) {
    final rawMfg = map['manufacturerData'];
    final List<int> manufacturerData;
    if (rawMfg is List) {
      manufacturerData = rawMfg
          .whereType<num>()
          .map((e) => e.toInt() & 0xFF)
          .toList(growable: false);
    } else {
      manufacturerData = const [];
    }
    return NativeBleDevice(
      deviceId: (map['deviceId'] ?? '').toString(),
      name: (map['name'] ?? 'Camera BLE').toString(),
      rssi: (map['rssi'] as num?)?.toInt() ?? -60,
      bonded: map['bonded'] == true,
      isCamera: map['isCamera'] == true,
      fromLiveScan: map['fromLiveScan'] == true,
      manufacturerCompanyId: (map['manufacturerCompanyId'] as num?)?.toInt(),
      manufacturerData: manufacturerData,
    );
  }
}

class NativeEvent {
  const NativeEvent({
    required this.type,
    required this.payload,
  });

  final String type;
  final Map<String, Object?> payload;

  factory NativeEvent.fromMap(Map<Object?, Object?> raw) {
    final type = (raw['type'] ?? 'unknown').toString();
    final mapped = <String, Object?>{};
    for (final entry in raw.entries) {
      if (entry.key != null) {
        mapped[entry.key.toString()] = entry.value;
      }
    }
    return NativeEvent(type: type, payload: mapped);
  }
}

class PlatformCapabilities {
  const PlatformCapabilities({
    required this.platform,
    required this.supportsUsbHostPtp,
    required this.supportsWifiNetworkBinding,
    required this.supportsBleGatt,
    required this.supportsNativeGallerySave,
    this.supportsNativeShare = false,
    this.deviceName = '',
  });

  final String platform;
  final bool supportsUsbHostPtp;
  final bool supportsWifiNetworkBinding;
  final bool supportsBleGatt;
  final bool supportsNativeGallerySave;
  final bool supportsNativeShare;
  final String deviceName;

  factory PlatformCapabilities.fromMap(Map<Object?, Object?> map) {
    return PlatformCapabilities(
      platform: (map['platform'] ?? 'unknown').toString(),
      supportsUsbHostPtp: map['supportsUsbHostPtp'] == true,
      supportsWifiNetworkBinding: map['supportsWifiNetworkBinding'] == true,
      supportsBleGatt: map['supportsBleGatt'] == true,
      supportsNativeGallerySave: map['supportsNativeGallerySave'] == true,
      supportsNativeShare: map['supportsNativeShare'] == true,
      deviceName: (map['deviceName'] ?? '').toString().trim(),
    );
  }

  static const PlatformCapabilities webFallback = PlatformCapabilities(
    platform: 'web',
    supportsUsbHostPtp: false,
    supportsWifiNetworkBinding: false,
    supportsBleGatt: false,
    supportsNativeGallerySave: false,
    supportsNativeShare: false,
  );
}

class BleDiagnosticLog {
  const BleDiagnosticLog({
    required this.direction,
    required this.characteristicUuid,
    required this.bytes,
    required this.message,
  });

  final String direction;
  final String characteristicUuid;
  final Uint8List bytes;
  final String message;
}

class PickedTextFile {
  const PickedTextFile({
    required this.filename,
    required this.content,
  });

  final String filename;
  final String content;

  factory PickedTextFile.fromMap(Map<Object?, Object?> map) {
    return PickedTextFile(
      filename: (map['filename'] ?? 'custom.cube').toString(),
      content: (map['content'] ?? '').toString(),
    );
  }
}

class PickedBinaryFile {
  const PickedBinaryFile({
    required this.filename,
    required this.bytes,
  });

  final String filename;
  final Uint8List bytes;

  factory PickedBinaryFile.fromMap(Map<Object?, Object?> map) {
    final raw = map['bytes'];
    final Uint8List bytes;
    if (raw is Uint8List) {
      bytes = raw;
    } else if (raw is List) {
      bytes = Uint8List.fromList(raw.whereType<num>().map((e) => e.toInt()).toList());
    } else {
      bytes = Uint8List(0);
    }
    return PickedBinaryFile(
      filename: (map['filename'] ?? 'custom.np3').toString(),
      bytes: bytes,
    );
  }
}

class PickedLocalFile {
  const PickedLocalFile({
    required this.filePath,
    required this.filename,
    required this.sizeBytes,
  });

  final String filePath;
  final String filename;
  final int sizeBytes;

  factory PickedLocalFile.fromMap(Map<Object?, Object?> map) {
    final filePath = (map['filePath'] ?? '').toString().trim();
    final rawFilename = (map['filename'] ?? '').toString().trim();
    final filename = rawFilename.isNotEmpty
        ? rawFilename
        : _basenameFromPath(filePath);
    final rawSize = (map['sizeBytes'] as num?)?.toInt() ?? 0;
    return PickedLocalFile(
      filePath: filePath,
      filename: filename,
      sizeBytes: rawSize < 0 ? 0 : rawSize,
    );
  }

  static String _basenameFromPath(String path) {
    if (path.isEmpty) return '';
    final normalized = path.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    return slash >= 0 ? normalized.substring(slash + 1) : normalized;
  }
}

class WifiBindResult {
  const WifiBindResult({
    required this.bound,
    this.gatewayIp,
    this.localIp,
    this.ssid,
    this.bssid,
    this.frequencyMhz,
    this.linkSpeedMbps,
  });

  final bool bound;
  final String? gatewayIp;
  final String? localIp;
  final String? ssid;
  final String? bssid;
  final int? frequencyMhz;
  final int? linkSpeedMbps;

  bool get is24Ghz =>
      frequencyMhz != null && frequencyMhz! >= 2400 && frequencyMhz! < 3000;
  bool get is5Ghz => frequencyMhz != null && frequencyMhz! >= 4900;

  static const WifiBindResult failed = WifiBindResult(bound: false);

  static int? _positiveInt(Object? value) {
    if (value is num) {
      final v = value.toInt();
      return v > 0 ? v : null;
    }
    return null;
  }

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    return value.trim().isEmpty ? null : value;
  }

  static String? _normalizeBssid(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower == '02:00:00:00:00:00' || lower == '00:00:00:00:00:00') {
      return null;
    }
    return trimmed;
  }

  factory WifiBindResult.fromMap(Map<Object?, Object?> map) {
    return WifiBindResult(
      bound: map['bound'] == true,
      gatewayIp: _nonEmptyString(map['gatewayIp']),
      localIp: _nonEmptyString(map['localIp']),
      ssid: _nonEmptyString(map['ssid']),
      bssid: _normalizeBssid(map['bssid']),
      frequencyMhz: _positiveInt(map['frequencyMhz']),
      linkSpeedMbps: _positiveInt(map['linkSpeedMbps']),
    );
  }
}

class PendingMediaStoreWrite {
  const PendingMediaStoreWrite({
    required this.uri,
    required this.fd,
    this.isRaw = false,
  });

  final String uri;
  final int fd;
  final bool isRaw;

  factory PendingMediaStoreWrite.fromMap(Map<Object?, Object?> map) {
    return PendingMediaStoreWrite(
      uri: (map['uri'] ?? '').toString(),
      fd: (map['fd'] as num?)?.toInt() ?? -1,
      isRaw: map['isRaw'] == true,
    );
  }
}

class LocalNetworkInfo {
  const LocalNetworkInfo({
    this.ip,
    this.interfaceName,
    this.kind = 'other',
  });

  final String? ip;
  final String? interfaceName;
  final String kind;

  bool get isHotspot => kind == 'hotspot';
  bool get isWifi => kind == 'wifi';
  bool get isCellular => kind == 'cellular';
  bool get hasIp => ip != null && ip!.trim().isNotEmpty;

  static const LocalNetworkInfo empty = LocalNetworkInfo();

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String _normalizeKind(Object? value) {
    final raw = (value ?? '').toString().trim().toLowerCase();
    return switch (raw) {
      'hotspot' || 'wifi' || 'cellular' || 'other' => raw,
      _ => 'other',
    };
  }

  factory LocalNetworkInfo.fromMap(Map<Object?, Object?> map) {
    return LocalNetworkInfo(
      ip: _nonEmptyString(map['ip']),
      interfaceName: _nonEmptyString(map['interfaceName']),
      kind: _normalizeKind(map['kind']),
    );
  }
}
