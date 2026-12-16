import 'dart:async';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

import 'virtual_camera_catalog.dart';

/// Wraps [PtpEngine] (over TCP PTP/IP, Fujifilm 55740, or in-memory transport)
/// into the unified brand-agnostic [CameraSession] contract.
class PtpCameraSession
    implements
        CameraSession,
        CameraExifHeaderProvider,
        CameraResumableDownloader,
        CameraSingleItemFetcher {
  PtpCameraSession({
    required this.engine,
    required CameraBrand brand,
    required this.connectionKind,
    required this.capabilities,
    String? fallbackModel,
    String? customTransportLabel,
    this.virtualCatalog,
    Duration? idleKeepaliveInterval,
  })  : _brand = brand,
        _cameraModel = fallbackModel ?? brand.displayName,
        _customTransportLabel = customTransportLabel,
        _idleKeepaliveInterval = idleKeepaliveInterval ??
            (connectionKind == CameraConnectionKind.wifiPtpIp
                ? const Duration(seconds: 15)
                : null);

  final PtpEngine engine;
  final CameraBrand _brand;
  @override
  final CameraConnectionKind connectionKind;
  @override
  final CameraCapabilities capabilities;
  final VirtualCameraCatalog? virtualCatalog;
  final String? _customTransportLabel;
  final Duration? _idleKeepaliveInterval;

  /// Preferred `GetPartialObject` chunk size; controller bumps this to 8 MiB on
  /// verified 5 GHz Wi-Fi links and keeps 4 MiB on 2.4 GHz / unknown links.
  int preferredPartialChunkSize = 4 * 1024 * 1024;

  String _cameraModel;
  CameraBrand _resolvedBrand = CameraBrand.generic;
  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();
  StreamSubscription<PtpEvent>? _ptpEventSub;
  Timer? _idleKeepaliveTimer;
  int _activePtpOps = 0;
  DateTime _lastPtpActivityAt = DateTime.now();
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

  Future<T> _trackOp<T>(Future<T> Function() action) async {
    _activePtpOps++;
    _lastPtpActivityAt = DateTime.now();
    try {
      return await action();
    } finally {
      _activePtpOps = (_activePtpOps - 1).clamp(0, 1 << 20);
      _lastPtpActivityAt = DateTime.now();
    }
  }

  void _startIdleKeepalive() {
    _idleKeepaliveTimer?.cancel();
    _idleKeepaliveTimer = null;
    final interval = _idleKeepaliveInterval;
    if (interval == null) return;
    _idleKeepaliveTimer = Timer.periodic(interval, (_) {
      if (!isConnected || _activePtpOps > 0) return;
      if (DateTime.now().difference(_lastPtpActivityAt) < interval) return;
      // Lightweight PTP transaction (GetStorageIDs) refreshes Nikon Z5 SoftAP
      // idle standby timers while the user browses or selects videos.
      unawaited(_trackOp(() async {
        try {
          await engine.getStorageIds();
        } catch (_) {}
      }));
    });
  }

  Future<void> connect() async {
    final info = await _trackOp(() => engine.connectAndOpenSession());
    _cameraModel = info.model.isNotEmpty
        ? '${info.manufacturer.split(' ').first} ${info.model}'.trim()
        : _cameraModel;
    final detected = CameraBrand.fromManufacturerOrModel(
      '${info.manufacturer} ${info.model}',
    );
    _resolvedBrand = detected == CameraBrand.generic ? _brand : detected;

    final transport = engine.transport;
    if (transport is PtpDisconnectNotifiable) {
      transport.onUnexpectedDisconnect = (String reason) {
        _idleKeepaliveTimer?.cancel();
        _idleKeepaliveTimer = null;
        if (!_events.isClosed) {
          _events.add(DisconnectedEvent(reason));
        }
      };
    }

    _ptpEventSub ??= engine.events.listen((ev) {
      if (ev.eventCode == PtpEventCodes.objectAdded && ev.firstParam != null) {
        engine.invalidateCatalogCache();
        final id = PtpEngine.formatHandleId(ev.firstParam!);
        _events.add(MediaAddedEvent(mediaId: id));
      } else if (ev.eventCode == PtpEventCodes.objectRemoved) {
        engine.invalidateCatalogCache();
      }
    });
    _startIdleKeepalive();
  }

  @override
  Future<List<CameraStorage>> listStorages() =>
      _trackOp(() => engine.listCameraStorages());

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    final numericSid = storageId != null
        ? PtpEngine.parseHandleId(storageId)
        : CameraProtocolConstants.allStorages;
    final items = await _trackOp(
      () => engine.listMediaPage(
        storageId: numericSid,
        offset: offset,
        limit: limit,
        newestFirst: true,
      ),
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

  static const List<Duration> _liveObjectBusyBackoffs = <Duration>[
    Duration.zero,
    Duration(milliseconds: 120),
    Duration(milliseconds: 280),
    Duration(milliseconds: 600),
  ];

  @override
  Future<CameraMediaItem?> fetchMediaItem(String mediaId) => _trackOp(() async {
        final handle = PtpEngine.parseHandleId(mediaId);
        CameraMediaItem? item;
        for (var attempt = 0; attempt < _liveObjectBusyBackoffs.length; attempt++) {
          final delay = _liveObjectBusyBackoffs[attempt];
          if (delay > Duration.zero) {
            await Future<void>.delayed(delay);
          }
          if (!isConnected) return null;
          try {
            item = await engine.loadMediaItem(handle, forceRefresh: true);
            break;
          } on PtpException catch (e) {
            final retryable =
                e.responseCode == PtpResponseCodes.deviceBusy ||
                e.responseCode == PtpResponseCodes.invalidObjectHandle ||
                e.responseCode == PtpResponseCodes.noThumbnailPresent;
            if (!retryable || attempt == _liveObjectBusyBackoffs.length - 1) {
              rethrow;
            }
          }
        }
        if (item == null) return null;
        _itemCache[item.id] = item;
        return item;
      });

  @override
  Future<void> downloadMediaFromOffset(
    String mediaId, {
    required int startOffset,
    int? expectedSize,
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) {
    if (startOffset <= 0) {
      return downloadMedia(
        mediaId,
        onChunk: onChunk,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }
    return _trackOp(() async {
      final handle = PtpEngine.parseHandleId(mediaId);
      final totalSize = expectedSize ?? _itemCache[mediaId]?.sizeBytes ?? 0;
      if (totalSize <= 0 || totalSize == 0xFFFFFFFF) {
        throw PtpException(
          'Cannot resume transfer without known exact total object size '
          '(size=$totalSize)',
          opcode: PtpOpcodes.getPartialObject,
        );
      }
      if (startOffset >= totalSize) return;
      // Standard 32-bit GetPartialObject (0x101B) supports unsigned offsets up to 4 GiB.
      const max32BitPartialSize = 0x100000000;
      final requires64Bit = totalSize >= max32BitPartialSize || startOffset > 0xFFFFFFFF;
      if (!engine.supportsGetPartialObject ||
          (requires64Bit && !engine.supportsGetPartialObject64)) {
        throw PtpException(
          'Camera does not support resumable partial read at offset $startOffset',
          responseCode: PtpResponseCodes.operationNotSupported,
          opcode: PtpOpcodes.getPartialObject,
        );
      }
      await engine.downloadObjectResumable(
        handle,
        totalSize: totalSize,
        startOffset: startOffset,
        chunkSize: preferredPartialChunkSize,
        onChunk: onChunk,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    });
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async {
    final handle = PtpEngine.parseHandleId(mediaId);
    final raw = await _trackOp(() => engine.getThumbnail(handle));
    final extracted = RawPreviewExtractor.extract(
      raw,
      filename: _itemCache[mediaId]?.filename,
    );
    return extracted?.jpegBytes ?? raw;
  }

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async {
    if (_itemCache[mediaId]?.mediaKind == MediaKind.video) {
      return getThumbnail(mediaId);
    }
    final handle = PtpEngine.parseHandleId(mediaId);
    final raw = await _trackOp(() => engine.getLargePreview(handle));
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
    if (_itemCache[mediaId]?.mediaKind == MediaKind.video) {
      _exifHeaderCache[mediaId] = null;
      return null;
    }
    final handle = PtpEngine.parseHandleId(mediaId);
    final header = await _trackOp(
      () => engine.getObjectHeaderBytes(handle, maxBytes: 131072),
    );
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
  }) =>
      _trackOp(() async {
        final handle = PtpEngine.parseHandleId(mediaId);
        final item = _itemCache[mediaId];
        final expectedSize = item?.sizeBytes ?? 0;
        final isVideo = item?.mediaKind == MediaKind.video;

        // For videos (.MOV/.MP4) and large files (>=64 MiB), prefer bounded
        // streaming GetPartialObject chunks just like Nikon SnapBridge &
        // libgphoto2. However, never use 32-bit GetPartialObject (0x101B) when
        // expectedSize >= 4 GiB (or unresolved 0xFFFFFFFF sentinel) without
        // 64-bit 0x95C1 support — stream via GetObject (0x1009) instead so
        // 32-bit offsets can never wrap around to byte 0.
        const largeChunkedThresholdBytes = 64 * 1024 * 1024;
        final isUnresolvedSentinel = expectedSize == 0xFFFFFFFF;
        final requires64BitPartial = expectedSize >= 0x100000000;
        final canSafelyPartial = !isUnresolvedSentinel &&
            engine.supportsGetPartialObject &&
            (!requires64BitPartial || engine.supportsGetPartialObject64);
        final preferChunkedPartial = expectedSize > 0 &&
            canSafelyPartial &&
            (isVideo || expectedSize >= largeChunkedThresholdBytes);

        if (preferChunkedPartial) {
          var emittedBytes = 0;
          try {
            await engine.downloadObjectResumable(
              handle,
              totalSize: expectedSize,
              chunkSize: preferredPartialChunkSize,
              onChunk: (chunk) async {
                emittedBytes += chunk.length;
                await onChunk(chunk);
              },
              onProgress: onProgress,
              cancelToken: cancelToken,
            );
            return;
          } on PtpException catch (e) {
            // Fall back to streaming GetObject only if the camera rejected
            // GetPartialObject before sending any bytes.
            if (emittedBytes == 0 &&
                e.responseCode != null &&
                cancelToken?.isCancelled != true) {
              await engine.downloadObject(
                handle,
                expectedSize: item?.sizeBytes,
                onChunk: onChunk,
                onProgress: onProgress,
                cancelToken: cancelToken,
              );
              return;
            }
            rethrow;
          }
        }

        var emittedBytes = 0;
        try {
          await engine.downloadObject(
            handle,
            expectedSize: item?.sizeBytes,
            onChunk: (chunk) async {
              emittedBytes += chunk.length;
              await onChunk(chunk);
            },
            onProgress: onProgress,
            cancelToken: cancelToken,
          );
        } on PtpException catch (e) {
          // Fallback if a camera rejects GetObject before sending any bytes.
          if (emittedBytes == 0 &&
              e.responseCode != null &&
              expectedSize > 0 &&
              canSafelyPartial &&
              cancelToken?.isCancelled != true) {
            await engine.downloadObjectResumable(
              handle,
              totalSize: expectedSize,
              chunkSize: preferredPartialChunkSize,
              onChunk: onChunk,
              onProgress: onProgress,
              cancelToken: cancelToken,
            );
            return;
          }
          rethrow;
        }
      });

  @override
  Future<void> disconnect() async {
    _idleKeepaliveTimer?.cancel();
    _idleKeepaliveTimer = null;
    await _ptpEventSub?.cancel();
    _ptpEventSub = null;
    await engine.disconnectAndClose();
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}
