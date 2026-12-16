import 'dart:async';
import 'dart:typed_data';

/// Supported camera brands across USB-C, Wi-Fi PTP/IP, HTTP/CCAPI, and FTP.
enum CameraBrand {
  hasselblad(
    displayName: '哈苏 Hasselblad',
    englishName: 'HASSELBLAD',
    accentHex: 0xFFFF5A1F,
    primaryRawExt: '3FR',
    defaultProtocolLabel: 'USB-C MTP / SSD',
  ),
  sony(
    displayName: '索尼 Sony',
    englishName: 'SONY',
    accentHex: 0xFFF26522,
    primaryRawExt: 'ARW',
    defaultProtocolLabel: 'FTP 推图 / HTTP',
  ),
  nikon(
    displayName: '尼康 Nikon',
    englishName: 'NIKON',
    accentHex: 0xFFFFE600,
    primaryRawExt: 'NEF',
    defaultProtocolLabel: 'PTP/IP + BLE',
  ),
  canon(
    displayName: '佳能 Canon',
    englishName: 'CANON',
    accentHex: 0xFFE01E26,
    primaryRawExt: 'CR3',
    defaultProtocolLabel: 'CCAPI REST',
  ),
  fujifilm(
    displayName: '富士 Fujifilm',
    englishName: 'FUJIFILM',
    accentHex: 0xFF00A86B,
    primaryRawExt: 'RAF',
    defaultProtocolLabel: 'PTP/IP 55740',
  ),
  generic(
    displayName: '通用相机',
    englishName: 'CAMERA',
    accentHex: 0xFF38BDF8,
    primaryRawExt: 'RAW',
    defaultProtocolLabel: 'USB / FTP',
  );

  const CameraBrand({
    required this.displayName,
    required this.englishName,
    required this.accentHex,
    required this.primaryRawExt,
    required this.defaultProtocolLabel,
  });

  final String displayName;
  final String englishName;
  final int accentHex;
  final String primaryRawExt;
  final String defaultProtocolLabel;

  static CameraBrand fromVendorId(int vendorId) {
    return switch (vendorId) {
      0x1D5C || 0x2C70 || 0x0525 => CameraBrand.hasselblad,
      0x054C => CameraBrand.sony,
      0x04B0 => CameraBrand.nikon,
      0x04A9 => CameraBrand.canon,
      0x04CB => CameraBrand.fujifilm,
      _ => CameraBrand.generic,
    };
  }

  static CameraBrand fromManufacturerOrModel(String text) {
    final lower = text.toLowerCase();
    if (lower.contains('hasselblad') || lower.contains('x2d') || lower.contains('907x')) {
      return CameraBrand.hasselblad;
    }
    if (lower.contains('sony') || lower.contains('ilce') || lower.contains('a7')) {
      return CameraBrand.sony;
    }
    if (lower.contains('nikon') ||
        lower.contains('z 5') ||
        lower.contains('z5') ||
        lower.contains('z 6') ||
        lower.contains('z6') ||
        lower.contains('z 7') ||
        lower.contains('z7') ||
        lower.contains('z 8') ||
        lower.contains('z8') ||
        lower.contains('z 9') ||
        lower.contains('z9') ||
        lower.contains('z f') ||
        lower.contains('z fc') ||
        lower.contains('d850') ||
        lower.contains('d780')) {
      return CameraBrand.nikon;
    }
    if (lower.contains('canon') || lower.contains('eos')) {
      return CameraBrand.canon;
    }
    if (lower.contains('fuji') || lower.contains('x-t') || lower.contains('gfx')) {
      return CameraBrand.fujifilm;
    }
    return CameraBrand.generic;
  }
}

enum CameraConnectionKind {
  usb,
  wifiPtpIp,
  wifiHttp,
  ftpReceiver,
  simulator,
}

enum MediaKind {
  jpeg,
  raw,
  video,
  other,
}

class CameraCapabilities {
  const CameraCapabilities({
    this.supportsMultiStorage = true,
    this.supportsLargePreview = true,
    this.supportsResumableDownload = false,
    this.supportsBleGps = false,
    this.supportsLivePush = false,
    this.supportsRawEmbeddedPreview = true,
    this.supports64BitObjects = true,
  });

  final bool supportsMultiStorage;
  final bool supportsLargePreview;
  final bool supportsResumableDownload;
  final bool supportsBleGps;
  final bool supportsLivePush;
  final bool supportsRawEmbeddedPreview;
  final bool supports64BitObjects;
}

class CameraStorage {
  const CameraStorage({
    required this.id,
    required this.label,
    this.maxCapacityBytes = 0,
    this.freeSpaceBytes = 0,
    this.slotIndex = 1,
  });

  final String id;
  final String label;
  final int maxCapacityBytes;
  final int freeSpaceBytes;
  final int slotIndex;
}

class CameraExifInfo {
  const CameraExifInfo({
    this.make,
    this.model,
    this.lensModel,
    this.focalLength,
    this.aperture,
    this.shutterSpeed,
    this.iso,
    this.dateTaken,
  });

  final String? make;
  final String? model;
  final String? lensModel;
  final String? focalLength;
  final String? aperture;
  final String? shutterSpeed;
  final int? iso;
  final DateTime? dateTaken;

  String get exposureSummary {
    final parts = <String>[
      if (focalLength != null && focalLength!.isNotEmpty) focalLength!,
      if (aperture != null && aperture!.isNotEmpty) aperture!,
      if (shutterSpeed != null && shutterSpeed!.isNotEmpty) shutterSpeed!,
      if (iso != null && iso! > 0) 'ISO $iso',
    ];
    return parts.join('  ·  ');
  }

  String get cameraAndLensSummary {
    final parts = <String>[
      if (model != null && model!.isNotEmpty) model!,
      if (lensModel != null && lensModel!.isNotEmpty) lensModel!,
    ];
    return parts.join(' · ');
  }

  bool get hasExposureInfo =>
      (focalLength != null && focalLength!.isNotEmpty) ||
      (aperture != null && aperture!.isNotEmpty) ||
      (shutterSpeed != null && shutterSpeed!.isNotEmpty) ||
      (iso != null && iso! > 0);
}

class CameraMediaItem {
  const CameraMediaItem({
    required this.id,
    required this.storageId,
    required this.storageLabel,
    required this.filename,
    required this.mediaKind,
    required this.formatTag,
    required this.sizeBytes,
    this.width = 0,
    this.height = 0,
    this.captureDate,
    this.isProtected = false,
    this.exif,
  });

  /// Opaque driver-specific media identifier (e.g. `0x00010001`, HTTP path, FTP key).
  final String id;
  final String storageId;
  final String storageLabel;
  final String filename;
  final MediaKind mediaKind;
  final String formatTag;
  final int sizeBytes;
  final int width;
  final int height;
  final DateTime? captureDate;
  final bool isProtected;
  final CameraExifInfo? exif;

  bool get isRaw => mediaKind == MediaKind.raw;

  String get mimeType => mimeTypeForFilename(filename, mediaKind);

  /// Stable deduplication key across reconnects when driver IDs shift.
  String get dedupKey => '$storageId:$filename:$sizeBytes';

  static String extractFormatTag(String filename, MediaKind kind) {
    final dot = filename.lastIndexOf('.');
    if (dot >= 0 && dot < filename.length - 1) {
      return filename.substring(dot + 1).toUpperCase();
    }
    return switch (kind) {
      MediaKind.jpeg => 'JPG',
      MediaKind.raw => 'RAW',
      MediaKind.video => 'MP4',
      MediaKind.other => 'FILE',
    };
  }

  static const Set<String> _rawExtensions = <String>{
    'nef',
    'nrw',
    'arw',
    'srf',
    'sr2',
    'cr3',
    'cr2',
    'crw',
    'raf',
    '3fr',
    'fff',
    'dng',
    'rw2',
    'orf',
    'pef',
    'rwl',
    'srw',
    'x3f',
    'iiq',
    'gpr',
  };

  static MediaKind classifyMediaKind(String filename, [int formatCode = 0]) {
    final lower = filename.toLowerCase();
    final dot = lower.lastIndexOf('.');
    final ext = (dot >= 0 && dot < lower.length - 1) ? lower.substring(dot + 1) : '';

    if (ext == 'jpg' || ext == 'jpeg' || ext == 'hif' || ext == 'heif') {
      return MediaKind.jpeg;
    }
    if (_rawExtensions.contains(ext)) {
      return MediaKind.raw;
    }
    if (ext == 'mov' || ext == 'mp4') {
      return MediaKind.video;
    }

    if (formatCode == 0x3801 || formatCode == 0x3812) {
      return MediaKind.jpeg;
    }
    if (formatCode == 0x3800 ||
        formatCode == 0x3000 ||
        formatCode == 0xB101 ||
        formatCode == 0xB102 ||
        formatCode == 0xB108 ||
        formatCode == 0x3811) {
      return MediaKind.raw;
    }
    if (formatCode == 0x300D || formatCode == 0xB982) {
      return MediaKind.video;
    }
    return MediaKind.other;
  }

  static String mimeTypeForFilename(String filename, [MediaKind? kind]) {
    final ext = extractFormatTag(filename, kind ?? MediaKind.other);
    return switch (ext) {
      'JPG' || 'JPEG' => 'image/jpeg',
      'HIF' || 'HEIF' => 'image/heif',
      'PNG' => 'image/png',
      '3FR' || 'FFF' => 'image/x-hasselblad-3fr',
      'ARW' => 'image/x-sony-arw',
      'SRF' => 'image/x-sony-srf',
      'SR2' => 'image/x-sony-sr2',
      'NEF' || 'NRW' => 'image/x-nikon-nef',
      'CR3' || 'CR2' => 'image/x-canon-cr3',
      'CRW' => 'image/x-canon-crw',
      'RAF' => 'image/x-fuji-raf',
      'DNG' => 'image/x-adobe-dng',
      'RW2' => 'image/x-panasonic-rw2',
      'ORF' => 'image/x-olympus-orf',
      'PEF' => 'image/x-pentax-pef',
      'RWL' => 'image/x-leica-rwl',
      'SRW' => 'image/x-samsung-srw',
      'X3F' => 'image/x-sigma-x3f',
      'IIQ' => 'image/x-phaseone-iiq',
      'GPR' => 'image/x-gopro-gpr',
      'MOV' => 'video/quicktime',
      'MP4' => 'video/mp4',
      _ => 'application/octet-stream',
    };
  }

  static String describeRawFormat(String filename) {
    final ext = extractFormatTag(filename, MediaKind.raw);
    return switch (ext) {
      'NEF' => 'Nikon NEF',
      'NRW' => 'Nikon NRW',
      'ARW' => 'Sony ARW',
      'SRF' => 'Sony SRF',
      'SR2' => 'Sony SR2',
      'CR3' => 'Canon CR3',
      'CR2' => 'Canon CR2',
      'CRW' => 'Canon CRW',
      'RAF' => 'Fujifilm RAF',
      '3FR' => 'Hasselblad 3FR',
      'FFF' => 'Hasselblad FFF',
      'RW2' => 'Lumix RW2',
      'ORF' => 'OM System ORF',
      'RWL' => 'Leica RWL',
      'PEF' => 'Pentax PEF',
      'DNG' => 'DNG RAW',
      'SRW' => 'Samsung SRW',
      'X3F' => 'Sigma X3F',
      'IIQ' => 'Phase One IIQ',
      'GPR' => 'GoPro GPR',
      _ => '$ext RAW',
    };
  }

  static CameraBrand? inferBrandFromRawExtension(String filename) {
    final dot = filename.lastIndexOf('.');
    if (dot < 0 || dot >= filename.length - 1) return null;
    final ext = filename.substring(dot + 1).toLowerCase();
    return switch (ext) {
      'nef' || 'nrw' => CameraBrand.nikon,
      'arw' || 'srf' || 'sr2' => CameraBrand.sony,
      'cr3' || 'cr2' || 'crw' => CameraBrand.canon,
      'raf' => CameraBrand.fujifilm,
      '3fr' || 'fff' => CameraBrand.hasselblad,
      _ => null,
    };
  }

  static DateTime? parsePtpDateTime(String raw) {
    final trimmed = raw.trim();
    if (trimmed.length < 15) return null;
    final match = RegExp(
      r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})',
    ).firstMatch(trimmed);
    if (match == null) return null;
    final y = int.parse(match.group(1)!);
    final m = int.parse(match.group(2)!);
    final d = int.parse(match.group(3)!);
    final hh = int.parse(match.group(4)!);
    final mm = int.parse(match.group(5)!);
    final ss = int.parse(match.group(6)!);
    return DateTime(y, m, d, hh, mm, ss);
  }

  static String formatPtpDateTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    final y = dt.year.toString().padLeft(4, '0');
    return '$y${two(dt.month)}${two(dt.day)}T${two(dt.hour)}${two(dt.minute)}${two(dt.second)}';
  }
}

sealed class CameraSessionEvent {
  const CameraSessionEvent();
}

class MediaAddedEvent extends CameraSessionEvent {
  const MediaAddedEvent({this.item, this.mediaId});

  final CameraMediaItem? item;
  final String? mediaId;
}

class DisconnectedEvent extends CameraSessionEvent {
  const DisconnectedEvent(this.reason);

  final String reason;
}

class InfoEvent extends CameraSessionEvent {
  const InfoEvent(this.message);

  final String message;
}

class TransferProgress {
  const TransferProgress({
    required this.bytesReceived,
    required this.totalBytes,
    required this.bytesPerSecond,
  });

  final int bytesReceived;
  final int totalBytes;
  final double bytesPerSecond;

  double get fraction =>
      totalBytes > 0 ? (bytesReceived / totalBytes).clamp(0.0, 1.0) : 0.0;
}

class CancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List<void Function()>.from(_listeners)) {
      listener();
    }
    _listeners.clear();
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

/// Brand-agnostic camera session implemented by USB, PTP/IP, CCAPI, Sony HTTP,
/// built-in FTP push receiver, and offline camera simulators.
abstract class CameraSession {
  CameraBrand get brand;
  String get cameraModel;
  String get transportLabel;
  CameraConnectionKind get connectionKind;
  CameraCapabilities get capabilities;
  bool get isConnected;
  Stream<CameraSessionEvent> get events;

  Future<List<CameraStorage>> listStorages();

  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  });

  Future<Uint8List?> getThumbnail(String mediaId);

  Future<Uint8List?> getLargePreview(String mediaId);

  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  });

  Future<void> disconnect();
}

/// Optional capability for sessions whose preview thumbnails (e.g. Nikon Z5
/// `0x90C4` large thumb) strip EXIF APP1, allowing fast partial header reads
/// (`GetPartialObject 0x101B`) to recover full shooting metadata.
abstract interface class CameraExifHeaderProvider {
  Future<CameraExifInfo?> fetchExifHeader(String mediaId);
}

/// Optional capability for sessions that support resuming a partial transfer
/// starting at a verified byte [startOffset] via `GetPartialObject`.
abstract interface class CameraResumableDownloader {
  Future<void> downloadMediaFromOffset(
    String mediaId, {
    required int startOffset,
    int? expectedSize,
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  });
}

/// Optional capability for sessions that can fetch a single [CameraMediaItem]
/// incrementally (e.g. on PTP `ObjectAdded 0x4002`) without reloading the full
/// media catalog.
abstract interface class CameraSingleItemFetcher {
  Future<CameraMediaItem?> fetchMediaItem(String mediaId);
}

/// Optional BLE companion codec abstraction per camera brand.
abstract class CameraBleCompanion {
  CameraBrand get brand;
  String get serviceUuid;
  String get timeCharacteristicUuid;
  String get geoCharacteristicUuid;

  Uint8List encodeTime(
    DateTime localTime, {
    Duration? utcOffset,
    bool dst = false,
  });

  Uint8List encodeGps({
    required double latitude,
    required double longitude,
    double altitudeMeters = 0.0,
    required DateTime utcTime,
    bool validFix = true,
  });
}
