import 'dart:async';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

import 'virtual_camera_catalog.dart';

/// Wraps [PtpEngine] (over TCP PTP/IP, Fujifilm 55740, or in-memory transport)
/// into the unified brand-agnostic [CameraSession] contract.
class PtpCameraSession implements CameraSession, CameraExifHeaderProvider {
  PtpCameraSession({
    required this.engine,
    required CameraBrand brand,
    required this.connectionKind,
    required this.capabilities,
    String? fallbackModel,
    String? customTransportLabel,
    this.virtualCatalog,
  })  : _brand = brand,
        _cameraModel = fallbackModel ?? brand.displayName,
        _customTransportLabel = customTransportLabel;

  final PtpEngine engine;
  final CameraBrand _brand;
  @override
  final CameraConnectionKind connectionKind;
  @override
  final CameraCapabilities capabilities;
  final VirtualCameraCatalog? virtualCatalog;
  final String? _customTransportLabel;

  String _cameraModel;
  CameraBrand _resolvedBrand = CameraBrand.generic;
  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();
  StreamSubscription<PtpEvent>? _ptpEventSub;
  final Map<String, CameraMediaItem> _itemCache = {};
  final Map<String, CameraExifInfo?> _exifHeaderCache = {};

  @override
  CameraBrand get brand =>
      _resolvedBrand == CameraBrand.generic ? _brand : _resolvedBrand;

  @override
  String get cameraModel => _cameraModel;

  @override
  String get transportLabel =>
      _customTransportLabel ?? engine.transport.transportLabel;

  @override
  bool get isConnected => engine.transport.isConnected;

  @override
  Stream<CameraSessionEvent> get events => _events.stream;

  Future<void> connect() async {
    final info = await engine.connectAndOpenSession();
    _cameraModel = info.model.isNotEmpty
        ? '${info.manufacturer.split(' ').first} ${info.model}'.trim()
        : _cameraModel;
    final detected = CameraBrand.fromManufacturerOrModel(
      '${info.manufacturer} ${info.model}',
    );
    _resolvedBrand = detected == CameraBrand.generic ? _brand : detected;

    _ptpEventSub ??= engine.events.listen((ev) {
      if (ev.eventCode == PtpEventCodes.objectAdded && ev.firstParam != null) {
        engine.invalidateCatalogCache();
        final id = PtpEngine.formatHandleId(ev.firstParam!);
        _events.add(MediaAddedEvent(mediaId: id));
      } else if (ev.eventCode == PtpEventCodes.objectRemoved) {
        engine.invalidateCatalogCache();
      }
    });
  }

  @override
  Future<List<CameraStorage>> listStorages() => engine.listCameraStorages();

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    final numericSid = storageId != null
        ? PtpEngine.parseHandleId(storageId)
        : CameraProtocolConstants.allStorages;
    final items = await engine.listMediaPage(
      storageId: numericSid,
      offset: offset,
      limit: limit,
      newestFirst: true,
    );

    final enriched = items.map((item) {
      final virtual = virtualCatalog?.getObjectById(item.id);
      if (virtual != null && virtual.item.exif != null) {
        return CameraMediaItem(
          id: item.id,
          storageId: item.storageId,
          storageLabel: item.storageLabel,
          filename: item.filename,
          mediaKind: item.mediaKind,
          formatTag: item.formatTag,
          sizeBytes: item.sizeBytes,
          width: virtual.item.width > 0 ? virtual.item.width : item.width,
          height: virtual.item.height > 0 ? virtual.item.height : item.height,
          captureDate: item.captureDate,
          isProtected: item.isProtected,
          exif: virtual.item.exif,
        );
      }
      return item;
    }).toList(growable: false);

    for (final item in enriched) {
      _itemCache[item.id] = item;
    }
    return enriched;
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async {
    final handle = PtpEngine.parseHandleId(mediaId);
    final raw = await engine.getThumbnail(handle);
    final extracted = RawPreviewExtractor.extract(
      raw,
      filename: _itemCache[mediaId]?.filename,
    );
    return extracted?.jpegBytes ?? raw;
  }

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async {
    final handle = PtpEngine.parseHandleId(mediaId);
    final raw = await engine.getLargePreview(handle);
    final extracted = RawPreviewExtractor.extract(
      raw,
      filename: _itemCache[mediaId]?.filename,
    );
    return extracted?.jpegBytes ?? raw;
  }

  @override
  Future<CameraExifInfo?> fetchExifHeader(String mediaId) async {
    if (_exifHeaderCache.containsKey(mediaId)) {
      return _exifHeaderCache[mediaId];
    }
    final handle = PtpEngine.parseHandleId(mediaId);
    final header = await engine.getObjectHeaderBytes(handle, maxBytes: 131072);
    if (header == null || header.isEmpty) {
      _exifHeaderCache[mediaId] = null;
      return null;
    }
    final parsed = ExifParser.parse(header) ?? ExifParser.parseTiff(header);
    _exifHeaderCache[mediaId] = parsed;
    return parsed;
  }

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final handle = PtpEngine.parseHandleId(mediaId);
    final item = _itemCache[mediaId];
    await engine.downloadObject(
      handle,
      expectedSize: item?.sizeBytes,
      onChunk: onChunk,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<void> disconnect() async {
    await _ptpEventSub?.cancel();
    _ptpEventSub = null;
    await engine.disconnectAndClose();
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}
