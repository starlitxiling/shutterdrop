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
  Map<int, CameraMediaItem>? _bulkPropListCache;

  void invalidateCatalogCache() {
    _bulkPropListCache = null;
  }

  bool get isSessionOpen => _sessionOpen;
  PtpDeviceInfo? get deviceInfo => _cachedDeviceInfo;
  Stream<PtpEvent> get events => transport.events;

  static String formatHandleId(int handle) =>
      '0x${handle.toRadixString(16).padLeft(8, '0')}';

  static int parseHandleId(String id) {
    final trimmed = id.trim();
    if (trimmed.startsWith('0x') || trimmed.startsWith('0X')) {
      return int.parse(trimmed.substring(2), radix: 16);
    }
    return int.parse(trimmed);
  }

  static String formatStorageId(int storageId) =>
      '0x${storageId.toRadixString(16).padLeft(8, '0')}';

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
    _bulkPropListCache = null;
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
    _bulkPropListCache = null;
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

  Future<List<CameraMediaItem>> listMediaPage({
    int storageId = CameraProtocolConstants.allStorages,
    int offset = 0,
    int limit = 60,
    bool newestFirst = true,
  }) async {
    if (_storageLabelCache.isEmpty) {
      try {
        await getStorages();
      } catch (_) {}
    }

    var handles = await getObjectHandles(storageId: storageId);
    if (newestFirst) {
      handles = handles.reversed.toList(growable: false);
    }
    if (offset >= handles.length || limit <= 0) {
      return const [];
    }
    final end = (offset + limit).clamp(0, handles.length);
    final pageHandles = handles.sublist(offset, end);

    // Real Nikon Z bodies (e.g. Z 5 V1.50) omit 0x9805 from GetDeviceInfo
    // operationsSupported yet still serve the full catalog in one 0x9805 call.
    // Probe optimistically once per session for modest catalogs, but avoid
    // whole-card 0x9805 dumps on large cards (>150 objects) so the camera's
    // storage lamp isn't saturated on initial connect.
    const maxHandlesForWholeCardBulkPropList = 150;
    if (_bulkPropListSupported != false &&
        (_bulkPropListCache != null ||
            handles.length <= maxHandlesForWholeCardBulkPropList)) {
      final bulk = await _tryBulkPropList(
        storageId: storageId,
        targetHandles: pageHandles,
      );
      if (bulk != null && bulk.isNotEmpty) {
        return bulk;
      }
    }

    final items = <CameraMediaItem>[];
    for (final handle in pageHandles) {
      final info = await getObjectInfo(handle);
      if (info.objectFormat == PtpObjectFormats.association) {
        continue;
      }
      var sizeBytes = info.objectCompressedSize;
      if (sizeBytes == 0xFFFFFFFF) {
        sizeBytes = await _tryRead64BitSize(handle) ?? sizeBytes;
      }
      final kind = CameraMediaItem.classifyMediaKind(
        info.filename,
        info.objectFormat,
      );
      items.add(
        CameraMediaItem(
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
        ),
      );
    }
    return items;
  }

  Future<int?> _tryRead64BitSize(int handle) async {
    final supportsPropVal = _cachedDeviceInfo?.supportsOperation(
          PtpOpcodes.getObjectPropValue,
        ) ??
        false;
    if (!supportsPropVal) return null;
    try {
      final res = await transport.sendCommand(
        PtpOpcodes.getObjectPropValue,
        params: [handle, PtpObjectPropCodes.objectCompressedSize],
      );
      if (res.responseCode == PtpResponseCodes.ok && res.data.length >= 8) {
        return PtpReader(res.data).readUint64();
      }
    } catch (_) {}
    return null;
  }

  Future<List<CameraMediaItem>?> _tryBulkPropList({
    required int storageId,
    required List<int> targetHandles,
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
        _bulkPropListCache = cached;
        _bulkPropListSupported = true;
      }

      final filterSid = storageId == CameraProtocolConstants.allStorages
          ? null
          : formatStorageId(storageId);
      final ordered = <CameraMediaItem>[];
      for (final h in targetHandles) {
        final item = cached[h];
        if (item != null &&
            (filterSid == null || item.storageId == filterSid)) {
          ordered.add(item);
        }
      }
      return ordered;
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
      if (res.responseCode != PtpResponseCodes.operationNotSupported &&
          res.responseCode != PtpResponseCodes.parameterNotSupported) {
        _assertOk(res, opcode);
      }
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

  Future<void> downloadObject(
    int handle, {
    int? expectedSize,
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final sw = Stopwatch()..start();
    var received = 0;

    final res = await transport.sendCommandStreaming(
      PtpOpcodes.getObject,
      params: [handle],
      cancelToken: cancelToken,
      onDataChunk: (chunk, totalFromHeader) async {
        await onChunk(chunk);
        received += chunk.length;
        final total = totalFromHeader ?? expectedSize ?? received;
        final elapsedSec = sw.elapsedMicroseconds / 1e6;
        final bps = elapsedSec > 0 ? received / elapsedSec : 0.0;
        onProgress?.call(
          TransferProgress(
            bytesReceived: received,
            totalBytes: total,
            bytesPerSecond: bps,
          ),
        );
      },
    );
    _assertOk(res, PtpOpcodes.getObject);
  }

  Future<void> downloadObjectResumable(
    int handle, {
    required int totalSize,
    int startOffset = 0,
    int chunkSize = 512 * 1024,
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final sw = Stopwatch()..start();
    var offset = startOffset;

    while (offset < totalSize) {
      if (cancelToken?.isCancelled == true) {
        throw PtpException(
          'Download cancelled',
          opcode: PtpOpcodes.getPartialObject,
        );
      }
      final remaining = totalSize - offset;
      final toRead = remaining < chunkSize ? remaining : chunkSize;
      final res = await transport.sendCommand(
        PtpOpcodes.getPartialObject,
        params: [handle, offset, toRead],
      );
      _assertOk(res, PtpOpcodes.getPartialObject);
      if (res.data.isEmpty) {
        throw PtpException(
          'Camera returned 0 bytes at offset $offset',
          opcode: PtpOpcodes.getPartialObject,
        );
      }
      await onChunk(res.data);
      offset += res.data.length;

      final transferredThisRun = offset - startOffset;
      final elapsedSec = sw.elapsedMicroseconds / 1e6;
      final bps = elapsedSec > 0 ? transferredThisRun / elapsedSec : 0.0;
      onProgress?.call(
        TransferProgress(
          bytesReceived: offset,
          totalBytes: totalSize,
          bytesPerSecond: bps,
        ),
      );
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
