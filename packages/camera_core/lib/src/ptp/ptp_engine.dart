import 'dart:async';
import 'dart:typed_data';

import '../camera_contract.dart';
import 'ptp_buffer.dart';
import 'ptp_constants.dart';
import 'ptp_models.dart';
import 'ptp_transport.dart';

/// Shared PTP/MTP engine operating over any [PtpTransport] (Wi-Fi PTP/IP,
/// Fujifilm 55740, USB-C bulk channel, or in-memory simulator).
class PtpEngine {
  PtpEngine(
    this.transport, {
    this.largePreviewOpcode = PtpOpcodes.nikonGetLargeThumb,
  });

  final PtpTransport transport;
  final int? largePreviewOpcode;

  int _sessionId = 1;
  bool _sessionOpen = false;
  PtpDeviceInfo? _cachedDeviceInfo;
  Map<int, String> _storageLabelCache = {};
  bool? _bulkPropListSupported;
  bool? _propValue64Supported;
  Map<int, CameraMediaItem>? _bulkPropListCache;
  final Map<int, CameraMediaItem> _objectItemCache = {};
  final Map<int, List<int>> _handlesByStorageCache = {};
  final Set<int> _associationHandles = {};

  void invalidateCatalogCache() {
    _bulkPropListCache = null;
    _objectItemCache.clear();
    _handlesByStorageCache.clear();
    _associationHandles.clear();
  }

  bool get isSessionOpen => _sessionOpen;
  PtpDeviceInfo? get deviceInfo => _cachedDeviceInfo;
  bool get supportsGetPartialObject =>
      _cachedDeviceInfo?.supportsOperation(PtpOpcodes.getPartialObject) ?? true;
  bool get supportsNikonGetPartialObjectEx =>
      _cachedDeviceInfo?.supportsOperation(
        PtpOpcodes.nikonGetPartialObjectEx,
      ) ??
      false;
  bool get supportsAndroidGetPartialObject64 =>
      _cachedDeviceInfo?.supportsOperation(PtpOpcodes.getPartialObject64) ??
      false;
  bool get supportsGetPartialObject64 =>
      supportsNikonGetPartialObjectEx || supportsAndroidGetPartialObject64;
  Stream<PtpEvent> get events => transport.events;

  static String formatHandleId(int handle) =>
      '0x${(handle & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0')}';

  static int parseHandleId(String id) {
    final trimmed = id.trim();
    if (trimmed.startsWith('0x') || trimmed.startsWith('0X')) {
      return int.parse(trimmed.substring(2), radix: 16);
    }
    return int.parse(trimmed);
  }

  static String formatStorageId(int storageId) =>
      '0x${(storageId & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0')}';

  Future<PtpDeviceInfo> connectAndOpenSession() async {
    await transport.connect();
    final info = await getDeviceInfo();
    await openSession();
    return info;
  }

  Future<void> disconnectAndClose() async {
    if (_sessionOpen && transport.isConnected) {
      try {
        await closeSession();
      } catch (_) {}
    }
    _sessionOpen = false;
    _bulkPropListSupported = null;
    _propValue64Supported = null;
    _bulkPropListCache = null;
    _objectItemCache.clear();
    _handlesByStorageCache.clear();
    _associationHandles.clear();
    await transport.disconnect();
  }

  Future<PtpDeviceInfo> getDeviceInfo() async {
    final res = await transport.sendCommand(PtpOpcodes.getDeviceInfo);
    _assertOk(res, PtpOpcodes.getDeviceInfo);
    final info = PtpDeviceInfo.fromPtpBytes(PtpReader(res.data));
    _cachedDeviceInfo = info;
    return info;
  }

  Future<void> openSession({int sessionId = 1}) async {
    _sessionId = sessionId;
    _bulkPropListSupported = null;
    _propValue64Supported = null;
    _bulkPropListCache = null;
    _objectItemCache.clear();
    _handlesByStorageCache.clear();
    _associationHandles.clear();
    final res = await transport.sendCommand(
      PtpOpcodes.openSession,
      params: [_sessionId],
    );
    if (res.responseCode == PtpResponseCodes.sessionAlreadyOpen) {
      _sessionOpen = true;
      return;
    }
    _assertOk(res, PtpOpcodes.openSession);
    _sessionOpen = true;
  }

  Future<void> closeSession() async {
    final res = await transport.sendCommand(PtpOpcodes.closeSession);
    _sessionOpen = false;
    if (res.responseCode != PtpResponseCodes.sessionNotOpen) {
      _assertOk(res, PtpOpcodes.closeSession);
    }
  }

  Future<List<int>> getStorageIds() async {
    final res = await transport.sendCommand(PtpOpcodes.getStorageIds);
    _assertOk(res, PtpOpcodes.getStorageIds);
    return PtpReader(res.data).readUint32Array();
  }

  Future<List<PtpStorageInfo>> getStorages() async {
    final ids = await getStorageIds();
    final storages = <PtpStorageInfo>[];
    final nextLabels = <int, String>{};
    for (final id in ids) {
      final res = await transport.sendCommand(
        PtpOpcodes.getStorageInfo,
        params: [id],
      );
      _assertOk(res, PtpOpcodes.getStorageInfo);
      final info = PtpStorageInfo.fromPtpBytes(id, PtpReader(res.data));
      storages.add(info);
      nextLabels[id] = info.displayLabel;
    }
    _storageLabelCache = nextLabels;
    return storages;
  }

  Future<List<CameraStorage>> listCameraStorages() async {
    final raw = await getStorages();
    return [
      for (var i = 0; i < raw.length; i++)
        CameraStorage(
          id: formatStorageId(raw[i].storageId),
          label: raw[i].displayLabel,
          maxCapacityBytes: raw[i].maxCapacityBytes,
          freeSpaceBytes: raw[i].freeSpaceBytes,
          slotIndex: i + 1,
        ),
    ];
  }

  Future<List<int>> getObjectHandles({
    int storageId = CameraProtocolConstants.allStorages,
    int formatCode = CameraProtocolConstants.allFormats,
    int associationHandle = 0x00000000,
  }) async {
    final res = await transport.sendCommand(
      PtpOpcodes.getObjectHandles,
      params: [storageId, formatCode, associationHandle],
    );
    _assertOk(res, PtpOpcodes.getObjectHandles);
    return PtpReader(res.data).readUint32Array();
  }

  Future<List<int>> _getCachedOrLoadHandles({
    required int storageId,
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh) {
      final cached = _handlesByStorageCache[storageId];
      if (cached != null) return cached;
    }
    final fresh = await getObjectHandles(storageId: storageId);
    _handlesByStorageCache[storageId] = fresh;
    return fresh;
  }

  Future<List<CameraMediaItem>> listMediaPage({
    int storageId = CameraProtocolConstants.allStorages,
    int offset = 0,
    int limit = 60,
    bool newestFirst = true,
  }) async {
    if (limit <= 0) return const [];
    if (offset == 0) {
      _handlesByStorageCache.clear();
    }
    if (_storageLabelCache.isEmpty) {
      try {
        await getStorages();
      } catch (_) {}
    }

    var handles = await _getCachedOrLoadHandles(
      storageId: storageId,
      forceRefresh: offset == 0,
    );
    if (newestFirst) {
      handles = handles.reversed.toList(growable: false);
    }
    if (offset >= handles.length) {
      return const [];
    }

    // Real Nikon Z bodies (e.g. Z 5 V1.50) omit 0x9805 from GetDeviceInfo
    // operationsSupported yet still serve the full catalog in one 0x9805 call.
    // Probe optimistically once per session for modest catalogs, but avoid
    // whole-card 0x9805 dumps on large cards (>150 objects) so the camera's
    // storage lamp isn't saturated on initial connect.
    const maxHandlesForWholeCardBulkPropList = 150;
    if (offset == 0 && handles.length > maxHandlesForWholeCardBulkPropList) {
      _bulkPropListCache = null;
    }
    if (_bulkPropListSupported != false &&
        (_bulkPropListCache != null ||
            handles.length <= maxHandlesForWholeCardBulkPropList)) {
      final bulk = await _tryBulkPropList(
        storageId: storageId,
        allHandles: handles,
        offset: offset,
        limit: limit,
        newestFirst: newestFirst,
        forceRefresh: offset == 0,
      );
      if (bulk != null) {
        return bulk;
      }
    }

    // Dual-slot large cards (>150 handles): GetObjectHandles(allStorages) lists
    // Slot 1 completely before Slot 2, so raw reversal pushes older Slot 2 files
    // ahead of today's Slot 1 captures. Merge per-slot newest slices sorted by
    // captureDate descending so newest captures always appear on top.
    if (storageId == CameraProtocolConstants.allStorages &&
        newestFirst &&
        _storageLabelCache.length > 1) {
      final merged = await _listMergedMultiStoragePage(
        offset: offset,
        limit: limit,
        forceRefreshHandles: offset == 0,
      );
      if (merged != null) {
        return merged;
      }
    }

    // Count offset and limit strictly in valid non-association media items so
    // DCIM / 100NCZ_5 folder handles (0x3001) never return a short page (< limit)
    // that prematurely terminates lazy pagination or shifts item offsets.
    final items = <CameraMediaItem>[];
    var validSeen = 0;
    for (final handle in handles) {
      if (_associationHandles.contains(handle)) continue;
      if (validSeen < offset && _objectItemCache.containsKey(handle)) {
        validSeen++;
        continue;
      }
      final item = await _loadObjectItem(handle);
      if (item == null) continue;
      if (validSeen < offset) {
        validSeen++;
        continue;
      }
      items.add(item);
      validSeen++;
      if (items.length >= limit) break;
    }
    return items;
  }

  /// Loads a single [CameraMediaItem] by PTP handle (bypassing any stale entry
  /// when [forceRefresh] is true), including 64-bit size fallback (`0x9803`/`0x9421`).
  Future<CameraMediaItem?> loadMediaItem(
    int handle, {
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) {
      _objectItemCache.remove(handle);
      _associationHandles.remove(handle);
      _handlesByStorageCache.clear();
    }
    return _loadObjectItem(handle);
  }

  Future<CameraMediaItem?> _loadObjectItem(int handle) async {
    if (_associationHandles.contains(handle)) return null;
    final cached = _objectItemCache[handle];
    if (cached != null) return cached;
    final info = await getObjectInfo(handle);
    if (info.objectFormat == PtpObjectFormats.association) {
      _associationHandles.add(handle);
      return null;
    }
    var sizeBytes = info.objectCompressedSize;
    if (sizeBytes == 0xFFFFFFFF) {
      sizeBytes = await _tryRead64BitSize(handle) ?? sizeBytes;
    }
    final kind = CameraMediaItem.classifyMediaKind(
      info.filename,
      info.objectFormat,
    );
    final item = CameraMediaItem(
      id: formatHandleId(handle),
      storageId: formatStorageId(info.storageId),
      storageLabel: _storageLabelCache[info.storageId] ??
          '存储槽 ${((info.storageId >> 16) & 0xFFFF).clamp(1, 9)}',
      filename: info.filename,
      mediaKind: kind,
      formatTag: CameraMediaItem.extractFormatTag(info.filename, kind),
      sizeBytes: sizeBytes,
      width: info.imagePixWidth,
      height: info.imagePixHeight,
      captureDate: CameraMediaItem.parsePtpDateTime(info.captureDate),
      isProtected: info.protectionStatus != 0,
    );
    _objectItemCache[handle] = item;
    return item;
  }

  Future<List<CameraMediaItem>?> _listMergedMultiStoragePage({
    required int offset,
    required int limit,
    bool forceRefreshHandles = false,
  }) async {
    final windowSize = offset + limit;
    if (windowSize <= 0) return const [];
    final candidates = <CameraMediaItem>[];
    final seenHandles = <int>{};
    var activeSlots = 0;
    for (final sid in _storageLabelCache.keys) {
      final slotHandles = await _getCachedOrLoadHandles(
        storageId: sid,
        forceRefresh: forceRefreshHandles,
      );
      if (slotHandles.isEmpty) continue;
      activeSlots++;
      final rev = slotHandles.reversed;
      var slotCollected = 0;
      for (final h in rev) {
        if (!seenHandles.add(h)) continue;
        final item = await _loadObjectItem(h);
        if (item != null) {
          candidates.add(item);
          slotCollected++;
          if (slotCollected >= windowSize) break;
        }
      }
    }
    if (activeSlots <= 1) return null;
    candidates.sort((a, b) {
      final ad = a.captureDate;
      final bd = b.captureDate;
      if (ad != null && bd != null) {
        final cmp = bd.compareTo(ad);
        if (cmp != 0) return cmp;
      } else if (ad != null) {
        return -1;
      } else if (bd != null) {
        return 1;
      }
      return b.filename.compareTo(a.filename);
    });
    if (offset >= candidates.length) return const [];
    final end = (offset + limit).clamp(0, candidates.length);
    return candidates.sublist(offset, end);
  }

  Future<int?> _tryRead64BitSize(int handle) async {
    // 1) Optimistically probe MTP 0x9803 (GetObjectPropValue) even if
    // GetDeviceInfo omitted it (Nikon Z bodies frequently omit MTP 0x98xx).
    if (_propValue64Supported != false) {
      try {
        final res = await transport.sendCommand(
          PtpOpcodes.getObjectPropValue,
          params: [handle, PtpObjectPropCodes.objectCompressedSize],
        );
        if (res.responseCode == PtpResponseCodes.ok && res.data.length >= 8) {
          _propValue64Supported = true;
          return PtpReader(res.data).readUint64();
        }
        if (res.responseCode == PtpResponseCodes.operationNotSupported) {
          _propValue64Supported = false;
        }
      } catch (_) {}
    }
    // 2) Nikon vendor 64-bit object size query (0x9421 PTP_OC_NIKON_GetObjectSize).
    final supportsNikonSize = _cachedDeviceInfo?.supportsOperation(
          PtpOpcodes.nikonGetObjectSize,
        ) ??
        false;
    if (supportsNikonSize) {
      try {
        final res = await transport.sendCommand(
          PtpOpcodes.nikonGetObjectSize,
          params: [handle],
        );
        if (res.responseCode == PtpResponseCodes.ok && res.data.length >= 8) {
          return PtpReader(res.data).readUint64();
        }
      } catch (_) {}
    }
    return null;
  }

  Future<List<CameraMediaItem>?> _tryBulkPropList({
    required int storageId,
    required List<int> allHandles,
    required int offset,
    required int limit,
    required bool newestFirst,
    bool forceRefresh = false,
  }) async {
    try {
      var cached = _bulkPropListCache;
      if (cached == null || forceRefresh) {
        final res = await transport.sendCommand(
          PtpOpcodes.getObjectPropList,
          params: [
            0xFFFFFFFF,
            0x00000000,
            0xFFFFFFFF,
            0x00000000,
            0xFFFFFFFF,
          ],
        );

        if (res.responseCode != PtpResponseCodes.ok) {
          if (res.responseCode == PtpResponseCodes.operationNotSupported ||
              res.responseCode == PtpResponseCodes.parameterNotSupported) {
            _bulkPropListSupported = false;
          }
          return null;
        }

        final parsed = parseObjectPropList(
          res.data,
          storageLabels: _storageLabelCache,
        );
        cached = <int, CameraMediaItem>{
          for (final item in parsed) parseHandleId(item.id): item,
        };
        if (cached.isEmpty && allHandles.isNotEmpty) {
          _bulkPropListSupported = false;
          _bulkPropListCache = null;
          return null;
        }
        _bulkPropListCache = cached;
        _bulkPropListSupported = true;
      }

      final filterSid = storageId == CameraProtocolConstants.allStorages
          ? null
          : formatStorageId(storageId);
      final indexed = <(CameraMediaItem item, int order)>[];
      var hasCaptureDates = false;
      for (var i = 0; i < allHandles.length; i++) {
        final item = cached[allHandles[i]];
        if (item != null &&
            (filterSid == null || item.storageId == filterSid)) {
          if (item.captureDate != null) hasCaptureDates = true;
          indexed.add((item, i));
        }
      }
      // Sort chronologically across multi-folder / dual-slot cards whenever
      // capture timestamps exist, preserving handle order as tie-breaker.
      if (hasCaptureDates && indexed.length > 1) {
        indexed.sort((a, b) {
          final da = a.$1.captureDate;
          final db = b.$1.captureDate;
          if (da != null && db != null && da != db) {
            return newestFirst ? db.compareTo(da) : da.compareTo(db);
          }
          return a.$2.compareTo(b.$2);
        });
      }
      if (offset >= indexed.length || limit <= 0) {
        return const [];
      }
      final end = (offset + limit).clamp(0, indexed.length);
      return [
        for (var i = offset; i < end; i++) indexed[i].$1,
      ];
    } catch (_) {
      _bulkPropListSupported = false;
      _bulkPropListCache = null;
      return null;
    }
  }

  static List<CameraMediaItem> parseObjectPropList(
    Uint8List data, {
    Map<int, String> storageLabels = const {},
  }) {
    if (data.length < 4) return const [];
    final r = PtpReader(data);
    final elementCount = r.readUint32();

    final propsByHandle = <int, _MutableObjectProps>{};
    for (var i = 0; i < elementCount && !r.isAtEnd; i++) {
      final handle = r.readUint32();
      final propCode = r.readUint16();
      final dataType = r.readUint16();
      final value = _readPropValue(r, dataType);

      final entry = propsByHandle.putIfAbsent(handle, _MutableObjectProps.new);
      switch (propCode) {
        case PtpObjectPropCodes.storageId:
          if (value is int) entry.storageId = value;
        case PtpObjectPropCodes.objectFormat:
          if (value is int) entry.formatCode = value;
        case PtpObjectPropCodes.protectionStatus:
          if (value is int) entry.isProtected = value != 0;
        case PtpObjectPropCodes.objectCompressedSize:
          if (value is int) entry.sizeBytes = value;
        case PtpObjectPropCodes.objectFileName:
          if (value is String) entry.filename = value;
        case PtpObjectPropCodes.dateCreated:
          if (value is String) {
            entry.captureDate = CameraMediaItem.parsePtpDateTime(value);
          }
        case PtpObjectPropCodes.imagePixWidth:
          if (value is int) entry.width = value;
        case PtpObjectPropCodes.imagePixHeight:
          if (value is int) entry.height = value;
      }
    }

    return propsByHandle.entries
        .where(
          (e) =>
              e.value.filename.isNotEmpty &&
              e.value.formatCode != PtpObjectFormats.association,
        )
        .map((e) {
          final kind = CameraMediaItem.classifyMediaKind(
            e.value.filename,
            e.value.formatCode,
          );
          final label = storageLabels[e.value.storageId] ??
              '存储槽 ${((e.value.storageId >> 16) & 0xFFFF).clamp(1, 9)}';
          return CameraMediaItem(
            id: formatHandleId(e.key),
            storageId: formatStorageId(e.value.storageId),
            storageLabel: label,
            filename: e.value.filename,
            mediaKind: kind,
            formatTag: CameraMediaItem.extractFormatTag(e.value.filename, kind),
            sizeBytes: e.value.sizeBytes,
            width: e.value.width,
            height: e.value.height,
            captureDate: e.value.captureDate,
            isProtected: e.value.isProtected,
          );
        })
        .toList(growable: false);
  }

  static Object _readPropValue(PtpReader r, int dataType) {
    return switch (dataType) {
      0x0001 || 0x0002 => r.readUint8(),
      0x0003 => r.readInt16(),
      PtpDataTypes.uint16 => r.readUint16(),
      0x0005 => r.readInt32(),
      PtpDataTypes.uint32 => r.readUint32(),
      0x0007 => _readInt64(r),
      PtpDataTypes.uint64 => r.readUint64(),
      0x0009 || 0x000A => r.readBytes(16),
      0x4001 || 0x4002 => _skipMtpArray(r, 1),
      0x4003 || 0x4004 => _skipMtpArray(r, 2),
      0x4005 || 0x4006 => _skipMtpArray(r, 4),
      0x4007 || 0x4008 => _skipMtpArray(r, 8),
      0x4009 || 0x400A => _skipMtpArray(r, 16),
      PtpDataTypes.string => r.readPtpString(),
      _ => throw PtpProtocolException(
          'Unsupported MTP property dataType 0x${dataType.toRadixString(16)}',
        ),
    };
  }

  static int _readInt64(PtpReader r) {
    final low = r.readUint32();
    final high = r.readInt32();
    return low + high * 0x100000000;
  }

  static int _skipMtpArray(PtpReader r, int elemSize) {
    final count = r.readUint32();
    final maxCount = r.remaining ~/ elemSize;
    if (count > maxCount) {
      throw PtpProtocolException(
        'MTP array count $count (elemSize=$elemSize) exceeds remaining ${r.remaining} bytes',
      );
    }
    r.skip(count * elemSize);
    return count;
  }

  Future<PtpObjectInfo> getObjectInfo(int handle) async {
    final res = await transport.sendCommand(
      PtpOpcodes.getObjectInfo,
      params: [handle],
    );
    _assertOk(res, PtpOpcodes.getObjectInfo);
    return PtpObjectInfo.fromPtpBytes(PtpReader(res.data));
  }

  Future<Uint8List> getThumbnail(int handle) async {
    final res = await transport.sendCommand(
      PtpOpcodes.getThumb,
      params: [handle],
    );
    _assertOk(res, PtpOpcodes.getThumb);
    return res.data;
  }

  Future<Uint8List> getLargePreview(int handle) async {
    final opcode = largePreviewOpcode;
    final supports = opcode != null &&
        (_cachedDeviceInfo?.supportsOperation(opcode) ?? true);
    if (supports) {
      final res = await transport.sendCommand(opcode, params: [handle]);
      if (res.responseCode == PtpResponseCodes.ok) {
        return res.data;
      }
      // Nikon bodies return vendor/object-specific codes (e.g. 0xA004 / 0x200A)
      // on video or non-still handles; fall back cleanly to standard GetThumb.
    }
    return getThumbnail(handle);
  }

  /// Reads the leading [maxBytes] of an object via `GetPartialObject (0x101B)`
  /// so EXIF/TIFF headers can be parsed without downloading the full file.
  Future<Uint8List?> getObjectHeaderBytes(
    int handle, {
    int maxBytes = 65536,
  }) async {
    final supports = _cachedDeviceInfo?.supportsOperation(
          PtpOpcodes.getPartialObject,
        ) ??
        true;
    if (!supports || maxBytes <= 0) return null;
    try {
      final res = await transport.sendCommand(
        PtpOpcodes.getPartialObject,
        params: [handle, 0, maxBytes],
      );
      if (res.responseCode == PtpResponseCodes.ok && res.data.isNotEmpty) {
        return res.data;
      }
    } catch (_) {}
    return null;
  }

  Future<Uint8List> downloadObjectBytes(
    int handle, {
    int? expectedSize,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final builder = BytesBuilder(copy: false);
    await downloadObject(
      handle,
      expectedSize: expectedSize,
      onChunk: (chunk) => builder.add(chunk),
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    return builder.takeBytes();
  }

  static const List<Duration> _deviceBusyBackoffs = <Duration>[
    Duration(milliseconds: 200),
    Duration(milliseconds: 400),
    Duration(milliseconds: 800),
    Duration(milliseconds: 1200),
    Duration(milliseconds: 1600),
  ];

  Future<void> downloadObject(
    int handle, {
    int? expectedSize,
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final sw = Stopwatch()..start();
    var received = 0;
    var windowStartUs = 0;
    var windowBytes = 0;
    var smoothedBps = 0.0;

    for (var attempt = 0;; attempt++) {
      final res = await transport.sendCommandStreaming(
        PtpOpcodes.getObject,
        params: [handle],
        cancelToken: cancelToken,
        onDataChunk: (chunk, totalFromHeader) async {
          await onChunk(chunk);
          received += chunk.length;
          windowBytes += chunk.length;
          final total = totalFromHeader ?? expectedSize ?? received;
          final nowUs = sw.elapsedMicroseconds;
          final windowUs = nowUs - windowStartUs;
          if (windowUs >= 500000) {
            final instantBps = windowBytes / (windowUs / 1e6);
            smoothedBps = smoothedBps <= 0
                ? instantBps
                : (smoothedBps * 0.55 + instantBps * 0.45);
            windowStartUs = nowUs;
            windowBytes = 0;
          }
          final elapsedSec = nowUs / 1e6;
          final bps = smoothedBps > 0
              ? smoothedBps
              : (elapsedSec > 0 ? received / elapsedSec : 0.0);
          onProgress?.call(
            TransferProgress(
              bytesReceived: received,
              totalBytes: total,
              bytesPerSecond: bps,
            ),
          );
        },
      );
      if (res.responseCode == PtpResponseCodes.deviceBusy &&
          received == 0 &&
          attempt < _deviceBusyBackoffs.length &&
          cancelToken?.isCancelled != true) {
        await Future<void>.delayed(_deviceBusyBackoffs[attempt]);
        continue;
      }
      _assertOk(res, PtpOpcodes.getObject);
      return;
    }
  }

  Future<void> downloadObjectResumable(
    int handle, {
    required int totalSize,
    int startOffset = 0,
    int chunkSize = 4 * 1024 * 1024,
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final sw = Stopwatch()..start();
    var offset = startOffset;
    var activeChunkSize = chunkSize;
    var steppedDownChunk = false;
    var windowStartUs = 0;
    var windowBytes = 0;
    var smoothedBps = 0.0;
    final supportsNikon64 = supportsNikonGetPartialObjectEx;
    final supportsAndroid64 = supportsAndroidGetPartialObject64;
    final supportsPartial64 = supportsNikon64 || supportsAndroid64;

    while (offset < totalSize) {
      if (cancelToken?.isCancelled == true) {
        throw PtpException(
          'Download cancelled',
          opcode: PtpOpcodes.getPartialObject,
        );
      }
      final remaining = totalSize - offset;
      final toRead = remaining < activeChunkSize ? remaining : activeChunkSize;
      final exceeds4GiB = offset > 0xFFFFFFFF || (offset + toRead) > 0x100000000;
      if (exceeds4GiB && !supportsPartial64) {
        throw PtpException(
          'Camera does not support 64-bit GetPartialObject beyond 4 GiB',
          responseCode: PtpResponseCodes.operationNotSupported,
          opcode: PtpOpcodes.getPartialObject64,
        );
      }
      // When a 64-bit partial opcode is available (Nikon 0x9431 or Android
      // 0x95C1), switch above 2 GiB (0x7FFFFFFF) to avoid signed int32 lseek
      // rejections as well as 4 GiB uint32 wraparound.
      final use64 = supportsPartial64 &&
          (offset > 0x7FFFFFFF || (offset + toRead) > 0x7FFFFFFF);
      final int opcode;
      final List<int> params;
      if (use64 && supportsNikon64) {
        opcode = PtpOpcodes.nikonGetPartialObjectEx;
        params = <int>[
          handle,
          offset & 0xFFFFFFFF,
          (offset ~/ 0x100000000) & 0xFFFFFFFF,
          toRead & 0xFFFFFFFF,
          (toRead ~/ 0x100000000) & 0xFFFFFFFF,
        ];
      } else if (use64 && supportsAndroid64) {
        opcode = PtpOpcodes.getPartialObject64;
        params = <int>[
          handle,
          offset & 0xFFFFFFFF,
          (offset ~/ 0x100000000) & 0xFFFFFFFF,
          toRead,
        ];
      } else {
        opcode = PtpOpcodes.getPartialObject;
        params = <int>[handle, offset, toRead];
      }

      var chunkReceived = 0;
      var retrySmallerChunk = false;
      for (var attempt = 0;; attempt++) {
        chunkReceived = 0;
        final res = await transport.sendCommandStreaming(
          opcode,
          params: params,
          cancelToken: cancelToken,
          timeout: const Duration(seconds: 60),
          onDataChunk: (chunk, _) async {
            if (chunk.isEmpty) return;
            await onChunk(chunk);
            chunkReceived += chunk.length;
            offset += chunk.length;
            windowBytes += chunk.length;

            final nowUs = sw.elapsedMicroseconds;
            final windowUs = nowUs - windowStartUs;
            if (windowUs >= 500000) {
              final instantBps = windowBytes / (windowUs / 1e6);
              smoothedBps = smoothedBps <= 0
                  ? instantBps
                  : (smoothedBps * 0.55 + instantBps * 0.45);
              windowStartUs = nowUs;
              windowBytes = 0;
            }
            final transferredThisRun = offset - startOffset;
            final elapsedSec = nowUs / 1e6;
            final bps = smoothedBps > 0
                ? smoothedBps
                : (elapsedSec > 0 ? transferredThisRun / elapsedSec : 0.0);
            onProgress?.call(
              TransferProgress(
                bytesReceived: offset,
                totalBytes: totalSize,
                bytesPerSecond: bps,
              ),
            );
          },
        );
        if (res.responseCode == PtpResponseCodes.deviceBusy &&
            chunkReceived == 0 &&
            attempt < _deviceBusyBackoffs.length &&
            cancelToken?.isCancelled != true) {
          await Future<void>.delayed(_deviceBusyBackoffs[attempt]);
          continue;
        }
        // If a camera rejects >1 MiB GetPartialObject requests before sending
        // chunk bytes (e.g. 0x201D InvalidParameter / 0x2002 GeneralError /
        // 0x2007 IncompleteTransfer), step down to 1 MiB once and retry.
        if (chunkReceived == 0 &&
            !steppedDownChunk &&
            activeChunkSize > 1024 * 1024 &&
            (res.responseCode == PtpResponseCodes.invalidParameter ||
                res.responseCode == PtpResponseCodes.parameterNotSupported ||
                res.responseCode == PtpResponseCodes.generalError ||
                res.responseCode == PtpResponseCodes.incompleteTransfer)) {
          steppedDownChunk = true;
          activeChunkSize = 1024 * 1024;
          retrySmallerChunk = true;
          break;
        }
        _assertOk(res, opcode);
        break;
      }
      if (retrySmallerChunk) {
        continue;
      }
      if (chunkReceived == 0) {
        throw PtpException(
          'Camera returned 0 bytes at offset $offset/$totalSize',
          opcode: opcode,
        );
      }
      // Learn the camera's natural max partial chunk size if it intentionally
      // capped a full request (not EOF) to a smaller boundary (e.g. 1–2 MiB).
      if (chunkReceived < toRead &&
          offset < totalSize &&
          chunkReceived >= 256 * 1024) {
        activeChunkSize = chunkReceived;
      }
    }
  }

  void _assertOk(PtpCommandResult res, int opcode) {
    if (res.responseCode != PtpResponseCodes.ok) {
      throw PtpException(
        'PTP command failed',
        responseCode: res.responseCode,
        opcode: opcode,
      );
    }
  }
}

class _MutableObjectProps {
  int storageId = CameraProtocolConstants.slot1StorageId;
  int formatCode = 0;
  int sizeBytes = 0;
  int width = 0;
  int height = 0;
  String filename = '';
  DateTime? captureDate;
  bool isProtected = false;
}
