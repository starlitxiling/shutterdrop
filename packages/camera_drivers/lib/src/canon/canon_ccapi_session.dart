import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

import '../sony/sony_http_session.dart';

/// Canon Camera Control API (CCAPI) HTTP REST driver implementing [CameraSession].
class CanonCcapiSession implements CameraSession {
  CanonCcapiSession({
    required this.baseUri,
    required this.requestHandler,
    this.connectionKind = CameraConnectionKind.wifiHttp,
    String? customModel,
    String? customTransportLabel,
  })  : _cameraModel = customModel ?? 'Canon EOS R5',
        _transportLabel = customTransportLabel ?? 'Canon CCAPI ($baseUri)';

  final Uri baseUri;
  final HttpRequestHandler requestHandler;
  @override
  final CameraConnectionKind connectionKind;

  String _cameraModel;
  final String _transportLabel;
  bool _connected = false;
  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();

  final Map<String, ({String contentPath, CameraMediaItem item})> _items = {};

  @override
  CameraBrand get brand => CameraBrand.canon;

  @override
  String get cameraModel => _cameraModel;

  @override
  String get transportLabel => _transportLabel;

  @override
  CameraCapabilities get capabilities => const CameraCapabilities(
        supportsMultiStorage: true,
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

  Future<Map<String, dynamic>> _getJson(String path) async {
    final uri = baseUri.resolve(path);
    final resp = await requestHandler(method: 'GET', uri: uri);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw StateError('Canon CCAPI error (${resp.statusCode}) at $uri');
    }
    return jsonDecode(utf8.decode(resp.body)) as Map<String, dynamic>;
  }

  Future<void> connect() async {
    final dev = await _getJson('ccapi/ver100/deviceinformation');
    final productName = dev['productname']?.toString();
    if (productName != null && productName.isNotEmpty) {
      _cameraModel = productName;
    }
    _connected = true;
  }

  @override
  Future<List<CameraStorage>> listStorages() async {
    final res = await _getJson('ccapi/ver110/contents');
    final list = res['storagelist'] as List<dynamic>? ?? const [];
    final storages = <CameraStorage>[];
    var idx = 1;
    for (final raw in list) {
      if (raw is Map) {
        final name = raw['name']?.toString() ?? 'Storage $idx';
        final path = raw['path']?.toString() ?? name;
        storages.add(
          CameraStorage(
            id: path,
            label: name,
            slotIndex: idx++,
          ),
        );
      }
    }
    return storages;
  }

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    final storages = await listStorages();
    final targetStorages = storageId == null
        ? storages
        : storages.where((s) => s.id == storageId).toList(growable: false);

    final allItems = <CameraMediaItem>[];
    for (final st in targetStorages) {
      final path = st.id.startsWith('/') ? st.id.substring(1) : st.id;
      final res = await _getJson(path);
      final entries = res['contents'] as List<dynamic>? ?? const [];
      for (final raw in entries) {
        if (raw is! Map) continue;
        final contentUrl = raw['url']?.toString() ?? '';
        final filename = raw['filename']?.toString() ?? 'IMG_0001.CR3';
        final sizeBytes = (raw['filesize'] as num?)?.toInt() ?? 0;
        final width = (raw['width'] as num?)?.toInt() ?? 0;
        final height = (raw['height'] as num?)?.toInt() ?? 0;
        final dateStr = raw['createdate']?.toString();
        final exifMap = raw['exif'] as Map?;
        final exif = exifMap == null
            ? null
            : CameraExifInfo(
                make: exifMap['make']?.toString(),
                model: exifMap['model']?.toString(),
                lensModel: exifMap['lensModel']?.toString(),
                focalLength: exifMap['focalLength']?.toString(),
                aperture: exifMap['aperture']?.toString(),
                shutterSpeed: exifMap['shutterSpeed']?.toString(),
                iso: (exifMap['iso'] as num?)?.toInt(),
                dateTaken: dateStr != null ? DateTime.tryParse(dateStr) : null,
              );
        final kind = CameraMediaItem.classifyMediaKind(filename);
        final item = CameraMediaItem(
          id: contentUrl,
          storageId: st.id,
          storageLabel: st.label,
          filename: filename,
          mediaKind: kind,
          formatTag: CameraMediaItem.extractFormatTag(filename, kind),
          sizeBytes: sizeBytes,
          width: width,
          height: height,
          captureDate: dateStr != null ? DateTime.tryParse(dateStr) : null,
          exif: exif,
        );
        _items[item.id] = (contentPath: contentUrl, item: item);
        allItems.add(item);
      }
    }

    if (offset >= allItems.length) return const [];
    final end = math.min(offset + limit, allItems.length);
    return allItems.sublist(offset, end);
  }

  Future<Uint8List?> _fetchKind(String mediaId, String? kind) async {
    final entry = _items[mediaId];
    if (entry == null) return null;
    final rel = entry.contentPath.startsWith('/')
        ? entry.contentPath.substring(1)
        : entry.contentPath;
    final path = kind == null ? rel : '$rel?kind=$kind';
    final resp = await requestHandler(method: 'GET', uri: baseUri.resolve(path));
    if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
    return resp.body;
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) =>
      _fetchKind(mediaId, 'thumbnail');

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async {
    final bytes = await _fetchKind(mediaId, 'display');
    if (bytes == null) return null;
    return RawPreviewExtractor.extract(
          bytes,
          filename: _items[mediaId]?.item.filename,
        )?.jpegBytes ??
        bytes;
  }

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final sw = Stopwatch()..start();
    final bytes = await _fetchKind(mediaId, null);
    if (bytes == null) {
      throw StateError('Failed downloading Canon CCAPI media $mediaId');
    }
    const chunkSize = 64 * 1024;
    var received = 0;
    for (var off = 0; off < bytes.length; off += chunkSize) {
      if (cancelToken?.isCancelled == true) {
        throw StateError('Cancelled');
      }
      final end = math.min(off + chunkSize, bytes.length);
      final slice = Uint8List.sublistView(bytes, off, end);
      await onChunk(slice);
      received += slice.length;
      final elapsedSec = sw.elapsedMicroseconds / 1e6;
      onProgress?.call(
        TransferProgress(
          bytesReceived: received,
          totalBytes: bytes.length,
          bytesPerSecond: elapsedSec > 0 ? received / elapsedSec : 0.0,
        ),
      );
    }
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}
