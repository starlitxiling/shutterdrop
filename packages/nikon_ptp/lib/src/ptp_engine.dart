import 'dart:async';
import 'dart:typed_data';

import 'ptp_buffer.dart';
import 'ptp_constants.dart';
import 'ptp_models.dart';
import 'ptp_transport.dart';

/// High-level Nikon Z5 PTP/MTP engine operating uniformly over any [PtpTransport]
/// (Wi-Fi PTP/IP TCP, native USB-C bulk channel, or in-memory simulator).
class PtpEngine {
  PtpEngine(this.transport);

  final PtpTransport transport;
  int _sessionId = 1;
  bool _sessionOpen = false;
  PtpDeviceInfo? _cachedDeviceInfo;

  bool get isSessionOpen => _sessionOpen;
  PtpDeviceInfo? get deviceInfo => _cachedDeviceInfo;
  Stream<PtpEvent> get events => transport.events;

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
    for (final id in ids) {
      final res = await transport.sendCommand(
        PtpOpcodes.getStorageInfo,
        params: [id],
      );
      _assertOk(res, PtpOpcodes.getStorageInfo);
      storages.add(PtpStorageInfo.fromPtpBytes(id, PtpReader(res.data)));
    }
    return storages;
  }

  Future<List<int>> getObjectHandles({
    int storageId = NikonConstants.allStorages,
    int formatCode = NikonConstants.allFormats,
    int associationHandle = 0x00000000,
  }) async {
    final res = await transport.sendCommand(
      PtpOpcodes.getObjectHandles,
      params: [storageId, formatCode, associationHandle],
    );
    _assertOk(res, PtpOpcodes.getObjectHandles);
    return PtpReader(res.data).readUint32Array();
  }

  /// Lists media items newest-first using fast bulk `GetObjectPropList (0x9805)`
  /// when supported, with transparent fallback to `GetObjectInfo (0x1008)`.
  Future<List<CameraMediaItem>> listMediaPage({
    int storageId = NikonConstants.allStorages,
    int offset = 0,
    int limit = 60,
    bool newestFirst = true,
  }) async {
    var handles = await getObjectHandles(storageId: storageId);
    if (newestFirst) {
      handles = handles.reversed.toList(growable: false);
    }
    if (offset >= handles.length || limit <= 0) {
      return const [];
    }
    final end = (offset + limit).clamp(0, handles.length);
    final pageHandles = handles.sublist(offset, end);

    final supportsPropList = _cachedDeviceInfo?.supportsOperation(
          PtpOpcodes.getObjectPropList,
        ) ??
        true;

    if (supportsPropList) {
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
      items.add(
        CameraMediaItem(
          handle: handle,
          storageId: info.storageId,
          filename: info.filename,
          formatCode: info.objectFormat,
          sizeBytes: info.objectCompressedSize,
          width: info.imagePixWidth,
          height: info.imagePixHeight,
          captureDate: CameraMediaItem.parsePtpDateTime(info.captureDate),
          isProtected: info.protectionStatus != 0,
        ),
      );
    }
    return items;
  }

  Future<List<CameraMediaItem>?> _tryBulkPropList({
    required int storageId,
    required List<int> targetHandles,
  }) async {
    // Request all properties for all objects; filter down to the requested page.
    final res = await transport.sendCommand(
      PtpOpcodes.getObjectPropList,
      params: [
        0xFFFFFFFF, // all objects
        0x00000000, // all formats
        0xFFFFFFFF, // all properties
        0x00000000, // group code
        0xFFFFFFFF, // full depth
      ],
    );

    if (res.responseCode == PtpResponseCodes.operationNotSupported ||
        res.responseCode == PtpResponseCodes.parameterNotSupported) {
      return null;
    }
    _assertOk(res, PtpOpcodes.getObjectPropList);

    final parsed = parseObjectPropList(res.data);
    final byHandle = <int, CameraMediaItem>{
      for (final item in parsed)
        if (storageId == NikonConstants.allStorages ||
            item.storageId == storageId)
          item.handle: item,
    };

    final ordered = <CameraMediaItem>[];
    for (final h in targetHandles) {
      final item = byHandle[h];
      if (item != null && item.formatCode != PtpObjectFormats.association) {
        ordered.add(item);
      }
    }
    return ordered;
  }

  static List<CameraMediaItem> parseObjectPropList(Uint8List data) {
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
          entry.storageId = value as int;
        case PtpObjectPropCodes.objectFormat:
          entry.formatCode = value as int;
        case PtpObjectPropCodes.protectionStatus:
          entry.isProtected = (value as int) != 0;
        case PtpObjectPropCodes.objectCompressedSize:
          entry.sizeBytes = value as int;
        case PtpObjectPropCodes.objectFileName:
          entry.filename = value as String;
        case PtpObjectPropCodes.dateCreated:
          entry.captureDate = CameraMediaItem.parsePtpDateTime(value as String);
      }
    }

    return propsByHandle.entries
        .where((e) => e.value.filename.isNotEmpty)
        .map(
          (e) => CameraMediaItem(
            handle: e.key,
            storageId: e.value.storageId,
            filename: e.value.filename,
            formatCode: e.value.formatCode,
            sizeBytes: e.value.sizeBytes,
            captureDate: e.value.captureDate,
            isProtected: e.value.isProtected,
          ),
        )
        .toList(growable: false);
  }

  static Object _readPropValue(PtpReader r, int dataType) {
    return switch (dataType) {
      0x0001 || 0x0002 => r.readUint8(),
      0x0003 => r.readInt16(),
      PtpDataTypes.uint16 => r.readUint16(),
      0x0005 => r.readInt32(),
      PtpDataTypes.uint32 => r.readUint32(),
      PtpDataTypes.uint64 => r.readUint64(),
      PtpDataTypes.string => r.readPtpString(),
      _ => throw PtpProtocolException(
          'Unsupported MTP property dataType 0x${dataType.toRadixString(16)}',
        ),
    };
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

  /// Requests Nikon's large preview (`0x90C4`), automatically falling back to
  /// standard `GetThumb (0x100A)` if the camera/format does not support it.
  Future<Uint8List> getLargePreview(int handle) async {
    final res = await transport.sendCommand(
      PtpOpcodes.nikonGetLargeThumb,
      params: [handle],
    );
    if (res.responseCode == PtpResponseCodes.operationNotSupported ||
        res.responseCode == PtpResponseCodes.parameterNotSupported) {
      return getThumbnail(handle);
    }
    _assertOk(res, PtpOpcodes.nikonGetLargeThumb);
    return res.data;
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

  /// Resumable download using standard `GetPartialObject (0x101B)` so large
  /// NEF or MOV transfers can resume after a transient Wi-Fi drop.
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
        throw PtpException('Download cancelled', opcode: PtpOpcodes.getPartialObject);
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
  int storageId = NikonConstants.z5Slot1StorageId;
  int formatCode = 0;
  int sizeBytes = 0;
  String filename = '';
  DateTime? captureDate;
  bool isProtected = false;
}
