import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../ptp_buffer.dart';
import '../ptp_constants.dart';
import '../ptp_models.dart';
import '../ptp_transport.dart';
import 'nikon_z5_dataset.dart';

/// Pure-Dart in-memory Nikon Z5 simulator transport.
///
/// Works identically across Android, iOS, desktop, and Flutter Web (no sockets),
/// executing real binary PTP command/response encoding through [PtpEngine].
class InMemoryNikonZ5Transport implements PtpTransport {
  InMemoryNikonZ5Transport({
    NikonZ5Dataset? dataset,
    this.simulatedChunkBytes = 256 * 1024,
    this.simulatedChunkDelay = const Duration(milliseconds: 12),
    this.disablePropList = false,
    this.disableLargeThumb = false,
  }) : dataset = dataset ?? NikonZ5Dataset(compactPayloads: true);

  final NikonZ5Dataset dataset;
  final int simulatedChunkBytes;
  final Duration simulatedChunkDelay;
  final bool disablePropList;
  final bool disableLargeThumb;

  final StreamController<PtpEvent> _events =
      StreamController<PtpEvent>.broadcast();
  bool _connected = false;
  bool _sessionOpen = false;

  @override
  bool get isConnected => _connected;

  @override
  String get transportLabel => 'Z5 Virtual Camera (In-Memory)';

  @override
  Stream<PtpEvent> get events => _events.stream;

  @override
  Future<void> connect() async {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    _connected = true;
  }

  @override
  Future<void> disconnect() async {
    _sessionOpen = false;
    _connected = false;
  }

  @override
  Future<PtpCommandResult> sendCommand(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    Duration timeout = const Duration(seconds: 15),
  }) {
    final builder = BytesBuilder(copy: false);
    return sendCommandStreaming(
      opcode,
      params: params,
      onDataChunk: (chunk, _) => builder.add(chunk),
      timeout: timeout,
    ).then((res) {
      return PtpCommandResult(
        responseCode: res.responseCode,
        params: res.params,
        data: builder.takeBytes(),
      );
    });
  }

  PtpCommandResult _result(
    int responseCode, {
    List<int> params = const [],
  }) {
    return PtpCommandResult(
      responseCode: responseCode,
      params: params,
      data: Uint8List(0),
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
      throw PtpException('Simulator not connected', opcode: opcode);
    }

    switch (opcode) {
      case PtpOpcodes.getDeviceInfo:
        final bytes = dataset
            .buildDeviceInfo(
              supportsPropList: !disablePropList,
              supportsLargeThumb: !disableLargeThumb,
            )
            .toPtpBytes();
        await onDataChunk(bytes, bytes.length);
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.openSession:
        if (_sessionOpen) {
          return _result(PtpResponseCodes.sessionAlreadyOpen);
        }
        _sessionOpen = true;
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.closeSession:
        _sessionOpen = false;
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.getStorageIds:
        final w = PtpWriter(32)
          ..writeUint32Array(
            dataset.storages.map((s) => s.storageId).toList(growable: false),
          );
        final bytes = w.toBytes();
        await onDataChunk(bytes, bytes.length);
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.getStorageInfo:
        final sid = params.isNotEmpty ? params[0] : 0;
        final storage = dataset.storages.where((s) => s.storageId == sid);
        if (storage.isEmpty) {
          return _result(PtpResponseCodes.invalidStorageId);
        }
        final bytes = storage.first.toPtpBytes();
        await onDataChunk(bytes, bytes.length);
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.getObjectHandles:
        final sid = params.isNotEmpty ? params[0] : NikonConstants.allStorages;
        final handles = dataset.getObjectHandles(sid);
        final w = PtpWriter(8 + handles.length * 4)..writeUint32Array(handles);
        final bytes = w.toBytes();
        await onDataChunk(bytes, bytes.length);
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.getObjectPropList:
        if (disablePropList) {
          return _result(PtpResponseCodes.operationNotSupported);
        }
        final handle = params.isNotEmpty ? params[0] : 0xFFFFFFFF;
        final bytes = dataset.buildObjectPropListBytes(handle);
        await onDataChunk(bytes, bytes.length);
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.getObjectInfo:
        final handle = params.isNotEmpty ? params[0] : 0;
        final obj = dataset.getObject(handle);
        if (obj == null) {
          return _result(PtpResponseCodes.invalidObjectHandle);
        }
        final bytes = dataset.buildObjectInfoBytes(obj);
        await onDataChunk(bytes, bytes.length);
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.getThumb:
        final handle = params.isNotEmpty ? params[0] : 0;
        final obj = dataset.getObject(handle);
        if (obj == null) {
          return _result(PtpResponseCodes.invalidObjectHandle);
        }
        await onDataChunk(obj.thumbBytes, obj.thumbBytes.length);
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.nikonGetLargeThumb:
        if (disableLargeThumb) {
          return _result(PtpResponseCodes.operationNotSupported);
        }
        final handle = params.isNotEmpty ? params[0] : 0;
        final obj = dataset.getObject(handle);
        if (obj == null) {
          return _result(PtpResponseCodes.invalidObjectHandle);
        }
        await onDataChunk(obj.largeThumbBytes, obj.largeThumbBytes.length);
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.getObject:
        final handle = params.isNotEmpty ? params[0] : 0;
        final obj = dataset.getObject(handle);
        if (obj == null) {
          return _result(PtpResponseCodes.invalidObjectHandle);
        }
        final payload = obj.payloadBytes;
        for (var off = 0; off < payload.length; off += simulatedChunkBytes) {
          if (cancelToken?.isCancelled == true) {
            throw PtpException('Cancelled', opcode: opcode);
          }
          final end = math.min(off + simulatedChunkBytes, payload.length);
          await onDataChunk(
            Uint8List.sublistView(payload, off, end),
            payload.length,
          );
          if (simulatedChunkDelay > Duration.zero) {
            await Future<void>.delayed(simulatedChunkDelay);
          }
        }
        return _result(PtpResponseCodes.ok);

      case PtpOpcodes.getPartialObject:
        if (params.length < 3) {
          return _result(PtpResponseCodes.invalidParameter);
        }
        final handle = params[0];
        final offset = params[1];
        final maxBytes = params[2];
        final obj = dataset.getObject(handle);
        if (obj == null) {
          return _result(PtpResponseCodes.invalidObjectHandle);
        }
        if (offset >= obj.payloadBytes.length) {
          return _result(PtpResponseCodes.invalidParameter);
        }
        final end = math.min(offset + maxBytes, obj.payloadBytes.length);
        final slice = Uint8List.sublistView(obj.payloadBytes, offset, end);
        await onDataChunk(slice, slice.length);
        return _result(PtpResponseCodes.ok, params: [slice.length]);

      default:
        return _result(PtpResponseCodes.operationNotSupported);
    }
  }
}
