import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

import 'virtual_camera_catalog.dart';

/// Real TCP CIPA DC-X005 PTP/IP simulator server backed by any [VirtualCameraCatalog]
/// (Nikon Z5 on 15740, Fujifilm X-T5 on 55740, Hasselblad MTP over PTP/IP, etc.).
class VirtualPtpIpServer {
  VirtualPtpIpServer({
    required this.catalog,
    this.host = '127.0.0.1',
    this.port = 0,
    this.chunkSize = 256 * 1024,
    this.disablePropList = false,
    this.disableLargeThumb = false,
    this.dropConnectionAfterDataChunks,
  });

  final VirtualCameraCatalog catalog;
  final String host;
  final int port;
  final int chunkSize;
  final bool disablePropList;
  final bool disableLargeThumb;
  int? dropConnectionAfterDataChunks;

  ServerSocket? _server;
  int _nextConnectionId = 1;
  bool _sessionOpen = false;
  final Map<int, _ClientPair> _sessions = {};
  final List<Socket> _sockets = [];

  int get boundPort => _server?.port ?? port;

  final Uint8List _cameraGuid = Uint8List.fromList(
    List<int>.generate(16, (i) => (0x5A ^ (i * 17)) & 0xFF),
  );

  Future<void> start() async {
    _server = await ServerSocket.bind(host, port, shared: true);
    _server!.listen(_handleSocket);
  }

  Future<void> stop() async {
    for (final s in List<Socket>.from(_sockets)) {
      try {
        s.destroy();
      } catch (_) {}
    }
    _sockets.clear();
    _sessions.clear();
    await _server?.close();
    _server = null;
  }

  void emitObjectAddedEvent(int handle) {
    final pkt = EventPacket(
      eventCode: PtpEventCodes.objectAdded,
      transactionId: 0,
      params: [handle],
    ).encode();
    for (final pair in _sessions.values) {
      pair.eventSocket?.add(pkt);
    }
  }

  void _handleSocket(Socket socket) {
    socket.setOption(SocketOption.tcpNoDelay, true);
    _sockets.add(socket);

    final decoder = PtpIpFrameDecoder(streamDataPayloads: false);
    int? connId;
    var isEventSocket = false;

    socket.listen(
      (chunk) async {
        decoder.addChunk(chunk);
        for (final pkt in decoder.drainPackets()) {
          if (pkt is InitCommandRequestPacket) {
            final assigned = _nextConnectionId++;
            connId = assigned;
            _sessions[assigned] = _ClientPair(cmdSocket: socket);
            socket.add(
              InitCommandAckPacket(
                connectionNumber: assigned,
                cameraGuid: _cameraGuid,
                cameraName: catalog.model,
              ).encode(),
            );
            await socket.flush();
          } else if (pkt is InitEventRequestPacket) {
            isEventSocket = true;
            connId = pkt.connectionNumber;
            final pair = _sessions[pkt.connectionNumber];
            if (pair == null) {
              socket.add(const InitFailPacket(reason: 1).encode());
              await socket.flush();
              await socket.close();
              return;
            }
            pair.eventSocket = socket;
            socket.add(const InitEventAckPacket().encode());
            await socket.flush();
          } else if (!isEventSocket && pkt is CmdRequestPacket) {
            await _handleCommand(socket, pkt);
          } else if (pkt is PingPacket) {
            socket.add(const PongPacket().encode());
          }
        }
      },
      onError: (_) {},
      onDone: () {
        _sockets.remove(socket);
        if (connId != null && !isEventSocket) {
          _sessions.remove(connId);
        }
      },
    );
  }

  Future<void> _handleCommand(Socket socket, CmdRequestPacket req) async {
    Future<void> sendDataAndOk(
      Uint8List data, {
      List<int> responseParams = const [],
      bool allowFaultInjection = false,
    }) async {
      socket.add(
        StartDataPacket(
          transactionId: req.transactionId,
          totalDataLength: data.length,
        ).encode(),
      );
      var sentChunks = 0;
      for (var off = 0; off < data.length; off += chunkSize) {
        if (allowFaultInjection &&
            dropConnectionAfterDataChunks != null &&
            sentChunks >= dropConnectionAfterDataChunks!) {
          dropConnectionAfterDataChunks = null;
          socket.destroy();
          return;
        }
        final end = math.min(off + chunkSize, data.length);
        final slice = Uint8List.sublistView(data, off, end);
        socket.add(
          DataPacket(transactionId: req.transactionId, payload: slice).encode(),
        );
        sentChunks++;
      }
      socket.add(EndDataPacket(transactionId: req.transactionId).encode());
      socket.add(
        CmdResponsePacket(
          responseCode: PtpResponseCodes.ok,
          transactionId: req.transactionId,
          params: responseParams,
        ).encode(),
      );
      await socket.flush();
    }

    Future<void> sendCode(int responseCode, {List<int> params = const []}) async {
      socket.add(
        CmdResponsePacket(
          responseCode: responseCode,
          transactionId: req.transactionId,
          params: params,
        ).encode(),
      );
      await socket.flush();
    }

    switch (req.opcode) {
      case PtpOpcodes.getDeviceInfo:
        await sendDataAndOk(
          catalog
              .buildDeviceInfo(
                supportsPropList: !disablePropList,
                supportsLargeThumb: !disableLargeThumb,
              )
              .toPtpBytes(),
        );
      case PtpOpcodes.openSession:
        if (_sessionOpen) {
          await sendCode(PtpResponseCodes.sessionAlreadyOpen);
        } else {
          _sessionOpen = true;
          await sendCode(PtpResponseCodes.ok);
        }
      case PtpOpcodes.closeSession:
        _sessionOpen = false;
        await sendCode(PtpResponseCodes.ok);
      case PtpOpcodes.getStorageIds:
        final w = PtpWriter(32)
          ..writeUint32Array(
            catalog.storages.map((s) => s.storageId).toList(growable: false),
          );
        await sendDataAndOk(w.toBytes());
      case PtpOpcodes.getStorageInfo:
        final sid = req.params.isNotEmpty ? req.params[0] : 0;
        final matches = catalog.storages.where((s) => s.storageId == sid);
        if (matches.isEmpty) {
          await sendCode(PtpResponseCodes.invalidStorageId);
        } else {
          await sendDataAndOk(matches.first.toPtpBytes());
        }
      case PtpOpcodes.getObjectHandles:
        final sid = req.params.isNotEmpty
            ? req.params[0]
            : CameraProtocolConstants.allStorages;
        final handles = catalog.getObjectHandles(sid);
        final w = PtpWriter(8 + handles.length * 4)..writeUint32Array(handles);
        await sendDataAndOk(w.toBytes());
      case PtpOpcodes.getObjectPropList:
        if (disablePropList) {
          await sendCode(PtpResponseCodes.operationNotSupported);
        } else {
          final handle = req.params.isNotEmpty ? req.params[0] : 0xFFFFFFFF;
          await sendDataAndOk(catalog.buildObjectPropListBytes(handle));
        }
      case PtpOpcodes.getObjectInfo:
        final handle = req.params.isNotEmpty ? req.params[0] : 0;
        final obj = catalog.getObject(handle);
        if (obj == null) {
          await sendCode(PtpResponseCodes.invalidObjectHandle);
        } else {
          await sendDataAndOk(catalog.buildObjectInfoBytes(obj));
        }
      case PtpOpcodes.getThumb:
        final handle = req.params.isNotEmpty ? req.params[0] : 0;
        final obj = catalog.getObject(handle);
        if (obj == null) {
          await sendCode(PtpResponseCodes.invalidObjectHandle);
        } else {
          await sendDataAndOk(obj.thumbBytes);
        }
      case PtpOpcodes.nikonGetLargeThumb:
        if (disableLargeThumb || !catalog.supportsNikonLargeThumb) {
          await sendCode(PtpResponseCodes.operationNotSupported);
        } else {
          final handle = req.params.isNotEmpty ? req.params[0] : 0;
          final obj = catalog.getObject(handle);
          if (obj == null) {
            await sendCode(PtpResponseCodes.invalidObjectHandle);
          } else {
            await sendDataAndOk(obj.largeThumbBytes);
          }
        }
      case PtpOpcodes.getObject:
        final handle = req.params.isNotEmpty ? req.params[0] : 0;
        final obj = catalog.getObject(handle);
        if (obj == null) {
          await sendCode(PtpResponseCodes.invalidObjectHandle);
        } else {
          await sendDataAndOk(obj.payloadBytes, allowFaultInjection: true);
        }
      case PtpOpcodes.getPartialObject:
        if (req.params.length < 3) {
          await sendCode(PtpResponseCodes.invalidParameter);
          return;
        }
        final handle = req.params[0];
        final offset = req.params[1];
        final maxBytes = req.params[2];
        final obj = catalog.getObject(handle);
        if (obj == null) {
          await sendCode(PtpResponseCodes.invalidObjectHandle);
          return;
        }
        if (offset >= obj.payloadBytes.length) {
          await sendCode(PtpResponseCodes.invalidParameter);
          return;
        }
        final end = math.min(offset + maxBytes, obj.payloadBytes.length);
        final slice = Uint8List.sublistView(obj.payloadBytes, offset, end);
        await sendDataAndOk(slice, responseParams: [slice.length]);
      default:
        await sendCode(PtpResponseCodes.operationNotSupported);
    }
  }
}

class _ClientPair {
  _ClientPair({required this.cmdSocket});
  final Socket cmdSocket;
  Socket? eventSocket;
}
