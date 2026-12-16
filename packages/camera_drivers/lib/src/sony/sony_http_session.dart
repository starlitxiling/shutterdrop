import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

typedef HttpRequestHandler = Future<({int statusCode, Uint8List body})> Function({
  required String method,
  required Uri uri,
  Uint8List? body,
});

/// Streaming HTTP handler used by Wi-Fi HTTP/CCAPI drivers so multi-gigabyte
/// videos and RAWs stream directly to disk without buffering the entire body
/// in Dart memory. Returns the HTTP status code.
typedef HttpStreamRequestHandler = Future<int> Function({
  required String method,
  required Uri uri,
  required FutureOr<void> Function(Uint8List chunk, int? contentLength) onChunk,
  CancelToken? cancelToken,
  Duration? chunkIdleTimeout,
});

/// Sony Camera Remote / Content Transfer HTTP+JSON-RPC driver (`CameraSession`).
///
/// Works identically against a real `dart:io` HTTP server or an in-memory mock
/// router via [requestHandler] (so Web demos and widget tests need no sockets).
class SonyHttpSession implements CameraSession {
  SonyHttpSession({
    required this.baseUri,
    required this.requestHandler,
    this.streamRequestHandler,
    this.connectionKind = CameraConnectionKind.wifiHttp,
    String? customModel,
    String? customTransportLabel,
  })  : _cameraModel = customModel ?? 'Sony α7R V',
        _transportLabel = customTransportLabel ?? 'Sony Wi-Fi HTTP ($baseUri)';

  final Uri baseUri;
  final HttpRequestHandler requestHandler;
  final HttpStreamRequestHandler? streamRequestHandler;
  @override
  final CameraConnectionKind connectionKind;

  String _cameraModel;
  final String _transportLabel;
  bool _connected = false;
  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();

  final Map<String, ({String thumbUrl, String largeUrl, String origUrl, CameraMediaItem item})>
      _catalogIndex = {};

  @override
  CameraBrand get brand => CameraBrand.sony;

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

  Future<void> connect() async {
    final res = await _rpc('sony/system', 'getApplicationInfo', const []);
    final result = res['result'] as List<dynamic>?;
    if (result != null && result.isNotEmpty) {
      _cameraModel = result.first.toString();
    }
    _connected = true;
  }

  Future<Map<String, dynamic>> _rpc(
    String servicePath,
    String method,
    List<dynamic> params, {
    String version = '1.0',
  }) async {
    final uri = baseUri.resolve(servicePath);
    final payload = utf8.encode(
      jsonEncode({
        'method': method,
        'params': params,
        'id': 1,
        'version': version,
      }),
    );
    final resp = await requestHandler(
      method: 'POST',
      uri: uri,
      body: Uint8List.fromList(payload),
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw StateError('Sony HTTP RPC failed (${resp.statusCode}) at $uri');
    }
    return jsonDecode(utf8.decode(resp.body)) as Map<String, dynamic>;
  }

  @override
  Future<List<CameraStorage>> listStorages() async {
    final res = await _rpc('sony/avContent', 'getSchemeList', const []);
    final list = (res['result'] as List<dynamic>? ?? const [])
        .expand((e) => e is List ? e : [e]);
    final storages = <CameraStorage>[];
    var idx = 1;
    for (final entry in list) {
      if (entry is Map) {
        final id = entry['storageId']?.toString() ?? 'slot$idx';
        final label = entry['label']?.toString() ?? 'CFexpress / SD $idx';
        storages.add(
          CameraStorage(
            id: id,
            label: label,
            slotIndex: idx++,
          ),
        );
      }
    }
    return storages.isEmpty
        ? const [
            CameraStorage(
              id: 'storage:cfexpress_a',
              label: 'Slot 1 (CFexpress Type A)',
              slotIndex: 1,
            ),
          ]
        : storages;
  }

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    final res = await _rpc(
      'sony/avContent',
      'getContentList',
      [
        {
          'uri': storageId ?? 'storage:all',
          'stIdx': offset,
          'cnt': limit,
          'view': 'flat',
          'sort': 'descending',
        },
      ],
      version: '1.3',
    );

    final results = res['result'] as List<dynamic>? ?? const [];
    final entries = results.isNotEmpty && results.first is List
        ? results.first as List<dynamic>
        : const <dynamic>[];

    final out = <CameraMediaItem>[];
    for (final raw in entries) {
      if (raw is! Map) continue;
      final id = raw['uri']?.toString() ?? '';
      final filename = raw['title']?.toString() ?? 'DSC00001.JPG';
      final sid = raw['storageId']?.toString() ?? 'storage:slot1';
      final sLabel = raw['storageLabel']?.toString() ?? 'Slot 1';
      final sizeBytes = (raw['fileSize'] as num?)?.toInt() ?? 0;
      final width = (raw['width'] as num?)?.toInt() ?? 0;
      final height = (raw['height'] as num?)?.toInt() ?? 0;
      final dateStr = raw['createdTime']?.toString();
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
        id: id,
        storageId: sid,
        storageLabel: sLabel,
        filename: filename,
        mediaKind: kind,
        formatTag: CameraMediaItem.extractFormatTag(filename, kind),
        sizeBytes: sizeBytes,
        width: width,
        height: height,
        captureDate: dateStr != null ? DateTime.tryParse(dateStr) : null,
        exif: exif,
      );

      final content = raw['content'] as Map?;
      final originals = content?['original'] as List?;
      final origUrl = originals != null && originals.isNotEmpty
          ? (originals.first as Map)['url']?.toString() ?? ''
          : '';
      _catalogIndex[id] = (
        thumbUrl: content?['thumbnailUrl']?.toString() ?? '',
        largeUrl: content?['largeUrl']?.toString() ?? '',
        origUrl: origUrl,
        item: item,
      );
      out.add(item);
    }
    return out;
  }

  Future<Uint8List?> _getUrlBytes(String urlStr) async {
    if (urlStr.isEmpty) return null;
    final uri = baseUri.resolve(urlStr);
    final resp = await requestHandler(method: 'GET', uri: uri);
    if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
    return resp.body;
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async {
    final entry = _catalogIndex[mediaId];
    if (entry == null) return null;
    return _getUrlBytes(entry.thumbUrl);
  }

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async {
    final entry = _catalogIndex[mediaId];
    if (entry == null) return null;
    final raw = await _getUrlBytes(
      entry.largeUrl.isNotEmpty ? entry.largeUrl : entry.thumbUrl,
    );
    if (raw == null) return null;
    return RawPreviewExtractor.extract(raw, filename: entry.item.filename)
            ?.jpegBytes ??
        raw;
  }

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final entry = _catalogIndex[mediaId];
    if (entry == null) {
      throw StateError('Unknown Sony mediaId: $mediaId');
    }
    if (cancelToken?.isCancelled == true) {
      throw StateError('Download cancelled');
    }
    final sw = Stopwatch()..start();
    final streamHandler = streamRequestHandler;
    if (streamHandler != null) {
      if (entry.origUrl.isEmpty) {
        throw StateError('Failed downloading empty Sony URL for $mediaId');
      }
      final uri = baseUri.resolve(entry.origUrl);
      var received = 0;
      final statusCode = await streamHandler(
        method: 'GET',
        uri: uri,
        cancelToken: cancelToken,
        onChunk: (chunk, contentLength) async {
          if (cancelToken?.isCancelled == true) {
            throw StateError('Download cancelled');
          }
          await onChunk(chunk);
          received += chunk.length;
          final elapsedSec = sw.elapsedMicroseconds / 1e6;
          final total = contentLength ??
              (entry.item.sizeBytes > 0 ? entry.item.sizeBytes : received);
          onProgress?.call(
            TransferProgress(
              bytesReceived: received,
              totalBytes: total,
              bytesPerSecond: elapsedSec > 0 ? received / elapsedSec : 0.0,
            ),
          );
        },
      );
      if (statusCode < 200 || statusCode >= 300) {
        throw StateError('Failed downloading ${entry.origUrl} (HTTP $statusCode)');
      }
      return;
    }

    final bytes = await _getUrlBytes(entry.origUrl);
    if (bytes == null) {
      throw StateError('Failed downloading ${entry.origUrl}');
    }
    const chunkSize = 64 * 1024;
    var received = 0;
    for (var off = 0; off < bytes.length; off += chunkSize) {
      if (cancelToken?.isCancelled == true) {
        throw StateError('Download cancelled');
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
