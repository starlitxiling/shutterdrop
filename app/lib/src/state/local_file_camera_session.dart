import 'dart:async';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import 'platform_bridge.dart';

class _LocalMediaEntry {
  const _LocalMediaEntry({
    required this.item,
    required this.filePath,
    this.previewBytes,
    this.fallbackRawBytes,
  });

  final CameraMediaItem item;
  final String filePath;
  final Uint8List? previewBytes;
  final Uint8List? fallbackRawBytes;
}

/// [CameraSession] backed by local RAW / image files on disk (`.NEF`, `.ARW`,
/// `.CR3`, `.CR2`, `.RAF`, `.3FR`, `.FFF`, `.DNG`, `.RW2`, `.ORF`, `.PEF`,
/// `.RWL`, `.JPG`, `.HIF`, etc.).
///
/// Reads files directly via Dart IO (zero Android Binder size limit), caches
/// only the extracted embedded JPEG preview + EXIF metadata in memory, and
/// streams the full original file from disk during [downloadMedia].
class LocalFileCameraSession implements CameraSession {
  LocalFileCameraSession();

  static const String localStorageId = 'local_raw';
  static const String localStorageLabel = '本机文件';

  final List<_LocalMediaEntry> _entries = [];
  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();

  bool _connected = true;
  int _nextId = 1;
  CameraBrand _brand = CameraBrand.generic;
  String _cameraModel = '本地 RAW 影棚';

  @override
  CameraBrand get brand => _brand;

  @override
  String get cameraModel => _cameraModel;

  @override
  String get transportLabel => '本地原片';

  @override
  CameraConnectionKind get connectionKind => CameraConnectionKind.simulator;

  @override
  CameraCapabilities get capabilities => const CameraCapabilities(
        supportsMultiStorage: false,
        supportsLargePreview: true,
        supportsResumableDownload: false,
        supportsBleGps: false,
        supportsLivePush: false,
        supportsRawEmbeddedPreview: true,
        supports64BitObjects: true,
      );

  @override
  bool get isConnected => _connected;

  @override
  Stream<CameraSessionEvent> get events => _events.stream;

  /// Loads a picked local file into this session (appending or refreshing if
  /// the same path is already present).
  Future<CameraMediaItem> addLocalFile(
    PickedLocalFile picked, {
    Uint8List? preloadedBytes,
  }) async {
    final filePath = picked.filePath.trim();
    if (filePath.isEmpty && preloadedBytes == null) {
      throw StateError('本地文件路径为空');
    }

    final bytes = preloadedBytes ?? await readLocalFileBytes(filePath);
    if (bytes == null || bytes.isEmpty) {
      throw StateError('无法读取本地文件：${picked.filename}');
    }

    final filename = picked.filename.trim().isNotEmpty
        ? picked.filename.trim()
        : _basename(filePath);
    final hasExtension = _hasFileExtension(filename);
    final isJpegMagic = bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF;
    final isPngMagic = bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47;

    var kind = CameraMediaItem.classifyMediaKind(filename);
    var formatTag = CameraMediaItem.extractFormatTag(filename, kind);
    if (!hasExtension) {
      if (isJpegMagic) {
        kind = MediaKind.jpeg;
        formatTag = 'JPG';
      } else if (isPngMagic) {
        kind = MediaKind.jpeg;
        formatTag = 'PNG';
      }
    }

    final extracted = RawPreviewExtractor.extract(bytes, filename: filename);
    final directExif = ExifParser.parse(bytes);
    final mergedExif = ExifParser.merge(extracted?.exif, directExif);

    Uint8List? previewBytes = extracted?.jpegBytes;
    if (previewBytes == null &&
        (kind == MediaKind.jpeg ||
            filename.toLowerCase().endsWith('.png') ||
            isJpegMagic ||
            isPngMagic)) {
      previewBytes = Uint8List.fromList(bytes);
    }

    final resolvedBrand = _inferBrand(mergedExif, filename);
    if (resolvedBrand != CameraBrand.generic || _entries.isEmpty) {
      _brand = resolvedBrand;
    }

    final modelFromExif = mergedExif?.model?.trim();
    if (modelFromExif != null && modelFromExif.isNotEmpty) {
      _cameraModel = modelFromExif;
    } else if (_brand != CameraBrand.generic && _entries.isEmpty) {
      _cameraModel = '${_brand.displayName} 本地原片';
    } else if (_entries.isEmpty) {
      _cameraModel = '本地 RAW 影棚';
    }

    final diskSize =
        filePath.isNotEmpty ? await getLocalFileSize(filePath) : null;
    final sizeBytes = (diskSize != null && diskSize > 0)
        ? diskSize
        : (picked.sizeBytes > 0 ? picked.sizeBytes : bytes.length);

    final existingIdx = filePath.isNotEmpty
        ? _entries.indexWhere((e) => e.filePath == filePath)
        : -1;
    final id = existingIdx >= 0
        ? _entries[existingIdx].item.id
        : 'local_${_nextId++}';

    final item = CameraMediaItem(
      id: id,
      storageId: localStorageId,
      storageLabel: localStorageLabel,
      filename: filename,
      mediaKind: kind,
      formatTag: formatTag,
      sizeBytes: sizeBytes,
      captureDate: mergedExif?.dateTaken ?? DateTime.now(),
      exif: mergedExif,
    );

    final entry = _LocalMediaEntry(
      item: item,
      filePath: filePath,
      previewBytes: previewBytes,
      fallbackRawBytes: filePath.isEmpty ? Uint8List.fromList(bytes) : null,
    );

    if (existingIdx >= 0) {
      _entries.removeAt(existingIdx);
    }
    _entries.insert(0, entry);
    _connected = true;
    return item;
  }

  static CameraBrand _inferBrand(CameraExifInfo? exif, String filename) {
    final makeModel = '${exif?.make ?? ''} ${exif?.model ?? ''}'.trim();
    if (makeModel.isNotEmpty) {
      final fromExif = CameraBrand.fromManufacturerOrModel(makeModel);
      if (fromExif != CameraBrand.generic) {
        return fromExif;
      }
    }
    return CameraMediaItem.inferBrandFromRawExtension(filename) ??
        CameraBrand.generic;
  }

  static String _basename(String path) {
    final normalized = path.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    return slash >= 0 ? normalized.substring(slash + 1) : normalized;
  }

  static bool _hasFileExtension(String filename) {
    final base = _basename(filename).trim();
    final dot = base.lastIndexOf('.');
    return dot > 0 && dot < base.length - 1;
  }

  _LocalMediaEntry? _findEntry(String mediaId) {
    for (final entry in _entries) {
      if (entry.item.id == mediaId) return entry;
    }
    return null;
  }

  @override
  Future<List<CameraStorage>> listStorages() async {
    return const [
      CameraStorage(
        id: localStorageId,
        label: localStorageLabel,
        slotIndex: 1,
      ),
    ];
  }

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    if (storageId != null && storageId != localStorageId) {
      return const [];
    }
    if (offset >= _entries.length || limit <= 0) {
      return const [];
    }
    final end =
        (offset + limit) > _entries.length ? _entries.length : (offset + limit);
    return _entries
        .sublist(offset, end)
        .map((e) => e.item)
        .toList(growable: false);
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async {
    return _findEntry(mediaId)?.previewBytes;
  }

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async {
    return _findEntry(mediaId)?.previewBytes;
  }

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final entry = _findEntry(mediaId);
    if (entry == null) {
      throw StateError('未找到本地媒体文件: $mediaId');
    }

    final totalBytes = entry.item.sizeBytes;
    var received = 0;
    final sw = Stopwatch()..start();

    if (entry.filePath.isNotEmpty) {
      await streamFileInChunks(
        entry.filePath,
        cancelToken: cancelToken,
        onChunk: (chunk) async {
          await onChunk(chunk);
          received += chunk.length;
          final elapsedSec = sw.elapsedMicroseconds / 1e6;
          onProgress?.call(
            TransferProgress(
              bytesReceived: received,
              totalBytes: totalBytes > 0 ? totalBytes : received,
              bytesPerSecond: elapsedSec > 0 ? received / elapsedSec : 0.0,
            ),
          );
        },
      );
      return;
    }

    final fallback = entry.fallbackRawBytes;
    if (fallback == null) {
      throw StateError('本地文件不可用: ${entry.item.filename}');
    }
    const chunkSize = 256 * 1024;
    for (var offset = 0; offset < fallback.length; offset += chunkSize) {
      if (cancelToken?.isCancelled == true) {
        throw StateError('Cancelled');
      }
      final end = (offset + chunkSize) > fallback.length
          ? fallback.length
          : (offset + chunkSize);
      final chunk = Uint8List.sublistView(fallback, offset, end);
      await onChunk(chunk);
      received += chunk.length;
      final elapsedSec = sw.elapsedMicroseconds / 1e6;
      onProgress?.call(
        TransferProgress(
          bytesReceived: received,
          totalBytes: fallback.length,
          bytesPerSecond: elapsedSec > 0 ? received / elapsedSec : 0.0,
        ),
      );
    }
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    final pathsToClean = _entries
        .map((e) => e.filePath.trim())
        .where((p) => p.isNotEmpty)
        .toList(growable: false);
    _entries.clear();
    for (final path in pathsToClean) {
      try {
        await deleteLocalPickedTempFileIfOwned(path);
      } catch (_) {
        // Safe best-effort cleanup.
      }
    }
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}
