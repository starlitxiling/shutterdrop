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
    this.streamRequestHandler,
    this.connectionKind = CameraConnectionKind.wifiHttp,
    String? customModel,
    String? customTransportLabel,
  })  : _cameraModel = customModel ?? 'Canon EOS R5',
        _transportLabel = customTransportLabel ?? 'Canon CCAPI ($baseUri)';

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

  Uri _resolveContentUri(
    String pathOrUrl, {
    Map<String, String>? queryParameters,
  }) {
    final resolved = baseUri.resolve(pathOrUrl);
    if (queryParameters == null || queryParameters.isEmpty) {
      return resolved;
    }
    return resolved.replace(
      queryParameters: <String, String>{
        ...resolved.queryParameters,
        ...queryParameters,
      },
    );
  }

  Future<Map<String, dynamic>> _getJson(
    String pathOrUrl, {
    Map<String, String>? queryParameters,
  }) async {
    final uri = _resolveContentUri(pathOrUrl, queryParameters: queryParameters);
    final resp = await requestHandler(method: 'GET', uri: uri);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw StateError('Canon CCAPI error (${resp.statusCode}) at $uri');
    }
    return jsonDecode(utf8.decode(resp.body)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>?> _tryGetJson(
    String pathOrUrl, {
    Map<String, String>? queryParameters,
  }) async {
    try {
      final uri =
          _resolveContentUri(pathOrUrl, queryParameters: queryParameters);
      final resp = await requestHandler(method: 'GET', uri: uri);
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final decoded = jsonDecode(utf8.decode(resp.body));
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  static List<String> _extractPathOrUrlStrings(Map<String, dynamic> json) {
    final rawPath = json['path'];
    final rawUrl = json['url'];
    final rawList = rawPath is List
        ? rawPath
        : rawUrl is List
            ? rawUrl
            : const <dynamic>[];
    return [
      for (final entry in rawList)
        if (entry is String && entry.trim().isNotEmpty) entry.trim(),
    ];
  }

  static String _lastPathSegment(String pathOrUrl) {
    final uri = Uri.tryParse(pathOrUrl);
    final segments = uri?.pathSegments
            .where((s) => s.isNotEmpty)
            .toList(growable: false) ??
        const <String>[];
    if (segments.isEmpty) return pathOrUrl;
    return Uri.decodeComponent(segments.last);
  }

  static String _formatStorageLabel(String rawName, int slotIndex) {
    final clean = rawName.trim();
    if (clean.isEmpty) return 'Storage $slotIndex';
    final lower = clean.toLowerCase();
    if (lower == 'cfexpress') return 'CFexpress';
    if (lower == 'sd') return 'SD';
    if (lower == 'card1') return 'Card 1';
    if (lower == 'card2') return 'Card 2';
    return clean;
  }

  static final RegExp _fileExtensionPattern = RegExp(r'\.[A-Za-z0-9]{2,5}$');

  static bool _looksLikeFileEntry(String pathOrUrl) {
    final seg = _lastPathSegment(pathOrUrl);
    return _fileExtensionPattern.hasMatch(seg);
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
    // 1. Official Canon CCAPI v1.10/v1.00 storage status endpoint (includes capacity & paths).
    for (final statusPath in const [
      'ccapi/ver110/devicestatus/storage',
      'ccapi/ver100/devicestatus/storage',
    ]) {
      final status = await _tryGetJson(statusPath);
      final rawList = status?['storagelist'];
      if (rawList is List && rawList.isNotEmpty) {
        final storages = <CameraStorage>[];
        var idx = 1;
        for (final raw in rawList) {
          if (raw is! Map) continue;
          final rawName = raw['name']?.toString().trim() ?? '';
          final pathOrUrl = raw['path']?.toString().trim() ??
              raw['url']?.toString().trim() ??
              (rawName.isNotEmpty ? '/ccapi/ver110/contents/$rawName' : '');
          if (pathOrUrl.isEmpty) continue;
          storages.add(
            CameraStorage(
              id: pathOrUrl,
              label: _formatStorageLabel(
                rawName.isNotEmpty ? rawName : _lastPathSegment(pathOrUrl),
                idx,
              ),
              maxCapacityBytes: (raw['maxsize'] as num?)?.toInt() ?? 0,
              freeSpaceBytes: (raw['spacesize'] as num?)?.toInt() ?? 0,
              slotIndex: idx++,
            ),
          );
        }
        if (storages.isNotEmpty) return storages;
      }
    }

    // 2. Fallback to /ccapi/ver110/contents (or ver100): supports both
    //    simulator `storagelist` maps and official CCAPI `path` / `url` string lists.
    final res = await _tryGetJson('ccapi/ver110/contents') ??
        await _getJson('ccapi/ver100/contents');
    final storages = <CameraStorage>[];
    var idx = 1;
    final list = res['storagelist'];
    if (list is List && list.isNotEmpty) {
      for (final raw in list) {
        if (raw is Map) {
          final name = raw['name']?.toString() ?? 'Storage $idx';
          final path = raw['path']?.toString() ??
              raw['url']?.toString() ??
              name;
          storages.add(
            CameraStorage(
              id: path,
              label: name,
              maxCapacityBytes: (raw['maxsize'] as num?)?.toInt() ?? 0,
              freeSpaceBytes: (raw['spacesize'] as num?)?.toInt() ?? 0,
              slotIndex: idx++,
            ),
          );
        } else if (raw is String && raw.trim().isNotEmpty) {
          final path = raw.trim();
          storages.add(
            CameraStorage(
              id: path,
              label: _formatStorageLabel(_lastPathSegment(path), idx),
              slotIndex: idx++,
            ),
          );
        }
      }
      return storages;
    }

    for (final path in _extractPathOrUrlStrings(res)) {
      storages.add(
        CameraStorage(
          id: path,
          label: _formatStorageLabel(_lastPathSegment(path), idx),
          slotIndex: idx++,
        ),
      );
    }
    return storages;
  }

  void _addOfficialFileItem(
    CameraStorage st,
    String filePathOrUrl,
    List<CameraMediaItem> out,
  ) {
    final filename = _lastPathSegment(filePathOrUrl);
    if (filename.isEmpty) return;
    final kind = CameraMediaItem.classifyMediaKind(filename);
    final item = CameraMediaItem(
      id: filePathOrUrl,
      storageId: st.id,
      storageLabel: st.label,
      filename: filename,
      mediaKind: kind,
      formatTag: CameraMediaItem.extractFormatTag(filename, kind),
      sizeBytes: 0,
    );
    _items[item.id] = (contentPath: filePathOrUrl, item: item);
    out.add(item);
  }

  Future<void> _collectOfficialDirectoryContents(
    CameraStorage st,
    String dirPathOrUrl,
    List<CameraMediaItem> out, {
    required Set<String> visitedDirs,
    required Set<String> seenFiles,
    int depth = 0,
  }) async {
    const maxVisitedDirs = 256;
    final normalizedDirKey = _resolveContentUri(dirPathOrUrl)
        .path
        .replaceFirst(RegExp(r'/+$'), '');
    if (depth > 4 ||
        visitedDirs.length >= maxVisitedDirs ||
        !visitedDirs.add(normalizedDirKey)) {
      return;
    }

    // Official Canon CCAPI v1.10 paginates directory file lists via ?page=1..N.
    // Try ?page=1 first, falling back to plain GET if the endpoint rejects paging.
    const maxPages = 200;
    for (var page = 1; page <= maxPages; page++) {
      Map<String, dynamic>? res;
      var usedUnpagedFallback = false;
      res = await _tryGetJson(
        dirPathOrUrl,
        queryParameters: {'page': '$page'},
      );
      if (res == null && page == 1) {
        res = await _tryGetJson(dirPathOrUrl);
        usedUnpagedFallback = true;
      }
      if (res == null) break;

      final entries = _extractPathOrUrlStrings(res);
      if (entries.isEmpty) break;

      var addedOnThisPage = 0;
      var sawSubdirectory = false;
      for (final entry in entries) {
        if (_looksLikeFileEntry(entry)) {
          if (seenFiles.add(entry)) {
            _addOfficialFileItem(st, entry, out);
            addedOnThisPage++;
          }
        } else {
          sawSubdirectory = true;
          await _collectOfficialDirectoryContents(
            st,
            entry,
            out,
            visitedDirs: visitedDirs,
            seenFiles: seenFiles,
            depth: depth + 1,
          );
        }
      }
      // Stop paging if unpaged fallback was used, directories were listed, or
      // the server ignored ?page=N and returned only already-seen file URLs.
      if (usedUnpagedFallback || sawSubdirectory || addedOnThisPage == 0) {
        break;
      }
    }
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
    final visitedDirs = <String>{};
    final seenFiles = <String>{};
    for (final st in targetStorages) {
      final res = await _tryGetJson(st.id);
      if (res == null) continue;
      final mapEntries = res['contents'];
      if (mapEntries is List && mapEntries.isNotEmpty) {
        for (final raw in mapEntries) {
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
                  dateTaken:
                      dateStr != null ? DateTime.tryParse(dateStr) : null,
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
        continue;
      }

      // Official Canon CCAPI: storage root returns `path` or `url` directory/file string list.
      for (final entry in _extractPathOrUrlStrings(res)) {
        if (_looksLikeFileEntry(entry)) {
          if (seenFiles.add(entry)) {
            _addOfficialFileItem(st, entry, allItems);
          }
        } else {
          await _collectOfficialDirectoryContents(
            st,
            entry,
            allItems,
            visitedDirs: visitedDirs,
            seenFiles: seenFiles,
            depth: 1,
          );
        }
      }
    }

    // Return newest captures first across multi-folder / dual-card Canon bodies.
    final indexed = <(CameraMediaItem item, int index)>[
      for (var i = 0; i < allItems.length; i++) (allItems[i], i),
    ];
    indexed.sort((a, b) {
      final ad = a.$1.captureDate ?? a.$1.exif?.dateTaken;
      final bd = b.$1.captureDate ?? b.$1.exif?.dateTaken;
      if (ad != null && bd != null) {
        final cmp = bd.compareTo(ad);
        if (cmp != 0) return cmp;
      }
      return b.$2.compareTo(a.$2);
    });
    final sorted = [for (final e in indexed) e.$1];

    if (offset >= sorted.length) return const [];
    final end = math.min(offset + limit, sorted.length);
    return sorted.sublist(offset, end);
  }

  Future<Uint8List?> _fetchKind(String mediaId, String? kind) async {
    final entry = _items[mediaId];
    if (entry == null) return null;
    final uri = _resolveContentUri(
      entry.contentPath,
      queryParameters: kind == null ? null : {'kind': kind},
    );
    final resp = await requestHandler(method: 'GET', uri: uri);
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
    final entry = _items[mediaId];
    if (entry == null) {
      throw StateError('Failed downloading Canon CCAPI media $mediaId');
    }
    if (cancelToken?.isCancelled == true) {
      throw StateError('Cancelled');
    }
    final sw = Stopwatch()..start();
    final streamHandler = streamRequestHandler;
    if (streamHandler != null) {
      final uri = _resolveContentUri(entry.contentPath);
      var received = 0;
      final statusCode = await streamHandler(
        method: 'GET',
        uri: uri,
        cancelToken: cancelToken,
        onChunk: (chunk, contentLength) async {
          if (cancelToken?.isCancelled == true) {
            throw StateError('Cancelled');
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
        throw StateError(
          'Failed downloading Canon CCAPI media $mediaId (HTTP $statusCode)',
        );
      }
      return;
    }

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
