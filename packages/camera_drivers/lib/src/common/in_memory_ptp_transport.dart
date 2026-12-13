import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

import 'virtual_camera_catalog.dart';

/// Pure-Dart in-memory [PtpTransport] usable on Web, iOS, and Android.
class InMemoryPtpTransport implements PtpTransport {
  InMemoryPtpTransport({
    required this.catalog,
    this.transportLabel = '虚拟相机 (PTP 内存总线)',
    this.chunkSize = 64 * 1024,
  });

  final VirtualCameraCatalog catalog;
  @override
  final String transportLabel;
  final int chunkSize;

  final StreamController<PtpEvent> _events =
      StreamController<PtpEvent>.broadcast();
  bool _connected = false;
  bool _sessionOpen = false;

  @override
  bool get isConnected => _connected;

  @override
  Stream<PtpEvent> get events => _events.stream;

  @override
  Future<void> connect() async {
    _connected = true;
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    _sessionOpen = false;
  }

  @override
  Future<PtpCommandResult> sendCommand(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final buf = BytesBuilder(copy: false);
    final res = await sendCommandStreaming(
      opcode,
      params: params,
      onDataChunk: (chunk, _) => buf.add(chunk),
      timeout: timeout,
    );
    return PtpCommandResult(
      responseCode: res.responseCode,
      params: res.params,
      data: buf.takeBytes(),
    );
  }

  @override
  Future<PtpCommandResult> sendCommandStreaming(
    int opcode, {
    List<int> params = const [],
    required DataChunkHandler onDataChunk,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 120),
  }) async {
    if (!_connected) {
      throw PtpException('Virtual camera is disconnected', opcode: opcode);
    }

    PtpCommandResult emptyResult(int code) => PtpCommandResult(
          responseCode: code,
          params: const [],
          data: _empty,
        );

    Future<PtpCommandResult> emitData(Uint8List bytes) async {
      for (var off = 0; off < bytes.length; off += chunkSize) {
        if (cancelToken?.isCancelled == true) {
          throw PtpException('Cancelled', opcode: opcode);
        }
        final end = math.min(off + chunkSize, bytes.length);
        await onDataChunk(Uint8List.sublistView(bytes, off, end), bytes.length);
      }
      return emptyResult(PtpResponseCodes.ok);
    }

    switch (opcode) {
      case PtpOpcodes.getDeviceInfo:
        return emitData(catalog.buildDeviceInfo().toPtpBytes());
      case PtpOpcodes.openSession:
        if (_sessionOpen) {
          return emptyResult(PtpResponseCodes.sessionAlreadyOpen);
        }
        _sessionOpen = true;
        return emptyResult(PtpResponseCodes.ok);
      case PtpOpcodes.closeSession:
        _sessionOpen = false;
        return emptyResult(PtpResponseCodes.ok);
      case PtpOpcodes.getStorageIds:
        final w = PtpWriter(32)
          ..writeUint32Array(
            catalog.storages.map((s) => s.storageId).toList(growable: false),
          );
        return emitData(w.toBytes());
      case PtpOpcodes.getStorageInfo:
        final sid = params.isNotEmpty ? params[0] : 0;
        final matches = catalog.storages.where((s) => s.storageId == sid);
        if (matches.isEmpty) {
          return emptyResult(PtpResponseCodes.invalidStorageId);
        }
        return emitData(matches.first.toPtpBytes());
      case PtpOpcodes.getObjectHandles:
        final sid =
            params.isNotEmpty ? params[0] : CameraProtocolConstants.allStorages;
        final handles = catalog.getObjectHandles(sid);
        final w = PtpWriter(8 + handles.length * 4)..writeUint32Array(handles);
        return emitData(w.toBytes());
      case PtpOpcodes.getObjectPropList:
        final handle = params.isNotEmpty ? params[0] : 0xFFFFFFFF;
        return emitData(catalog.buildObjectPropListBytes(handle));
      case PtpOpcodes.getObjectInfo:
        final handle = params.isNotEmpty ? params[0] : 0;
        final obj = catalog.getObject(handle);
        if (obj == null) {
          return emptyResult(PtpResponseCodes.invalidObjectHandle);
        }
        return emitData(catalog.buildObjectInfoBytes(obj));
      case PtpOpcodes.getThumb:
        final handle = params.isNotEmpty ? params[0] : 0;
        final obj = catalog.getObject(handle);
        if (obj == null) {
          return emptyResult(PtpResponseCodes.invalidObjectHandle);
        }
        return emitData(obj.thumbBytes);
      case PtpOpcodes.nikonGetLargeThumb:
        if (!catalog.supportsNikonLargeThumb) {
          return emptyResult(PtpResponseCodes.operationNotSupported);
        }
        final handle = params.isNotEmpty ? params[0] : 0;
        final obj = catalog.getObject(handle);
        if (obj == null) {
          return emptyResult(PtpResponseCodes.invalidObjectHandle);
        }
        return emitData(obj.largeThumbBytes);
      case PtpOpcodes.getObject:
        final handle = params.isNotEmpty ? params[0] : 0;
        final obj = catalog.getObject(handle);
        if (obj == null) {
          return emptyResult(PtpResponseCodes.invalidObjectHandle);
        }
        return emitData(obj.payloadBytes);
      case PtpOpcodes.getPartialObject:
        if (params.length < 3) {
          return emptyResult(PtpResponseCodes.invalidParameter);
        }
        final handle = params[0];
        final offset = params[1];
        final maxBytes = params[2];
        final obj = catalog.getObject(handle);
        if (obj == null) {
          return emptyResult(PtpResponseCodes.invalidObjectHandle);
        }
        if (offset < 0 || offset >= obj.payloadBytes.length) {
          return emptyResult(PtpResponseCodes.invalidParameter);
        }
        final end = math.min(offset + maxBytes, obj.payloadBytes.length);
        final slice = Uint8List.sublistView(obj.payloadBytes, offset, end);
        return emitData(slice);
      default:
        return emptyResult(PtpResponseCodes.operationNotSupported);
    }
  }

  static final Uint8List _empty = Uint8List(0);
}
