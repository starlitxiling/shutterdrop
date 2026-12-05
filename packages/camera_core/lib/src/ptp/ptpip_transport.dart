import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../camera_contract.dart';
import 'ptp_buffer.dart';
import 'ptp_constants.dart';
import 'ptp_models.dart';
import 'ptp_transport.dart';
import 'ptpip_packets.dart';

/// Real `dart:io` dual-TCP-socket PTP/IP transport (CIPA DC-X005, port 15740).
class PtpIpTransport implements PtpTransport {
  PtpIpTransport({
    required this.host,
    this.port = CameraProtocolConstants.defaultPtpIpPort,
    this.clientName = 'ShutterDrop',
    Uint8List? clientGuid,
    this.connectTimeout = const Duration(seconds: 8),
  }) : clientGuid = clientGuid ?? defaultGuidForClient(clientName);

  final String host;
  final int port;
  final String clientName;
  final Uint8List clientGuid;
  final Duration connectTimeout;

  Socket? _cmdSocket;
  Socket? _eventSocket;
  StreamSubscription<Uint8List>? _cmdSub;
  StreamSubscription<Uint8List>? _eventSub;

  final PtpIpFrameDecoder _cmdDecoder = PtpIpFrameDecoder();
  final PtpIpFrameDecoder _eventDecoder = PtpIpFrameDecoder();
  final StreamController<PtpEvent> _eventController =
      StreamController<PtpEvent>.broadcast();

  final StreamController<PtpIpPacket> _cmdPacketQueue =
      StreamController<PtpIpPacket>();
  StreamIterator<PtpIpPacket>? _cmdIterator;

  bool _connected = false;
  int _nextTransactionId = 1;
  Future<void> _txChain = Future<void>.value();
  String _cameraName = '';

  String get cameraName => _cameraName;

  @override
  bool get isConnected => _connected;

  @override
  String get transportLabel => 'Wi-Fi PTP/IP ($host:$port)';

  @override
  Stream<PtpEvent> get events => _eventController.stream;

  static int _mul32(int a, int b) {
    final aLo = a & 0xFFFF;
    final aHi = (a >> 16) & 0xFFFF;
    final bLo = b & 0xFFFF;
    final bHi = (b >> 16) & 0xFFFF;
    final low = aLo * bLo;
    final mid = ((aHi * bLo) + (aLo * bHi)) & 0xFFFF;
    return (low + (mid << 16)) & 0xFFFFFFFF;
  }

  /// Derives a stable deterministic 16-byte RFC 4122 GUID from [clientName]
  /// so cameras recognize repeat connections from the same ShutterDrop client.
  static Uint8List defaultGuidForClient(String clientName) {
    final seed = utf8.encode('shutterdrop:ptpip:${clientName.trim()}');
    final bytes = Uint8List(16);
    const salts = <int>[0x811C9DC5, 0x9E3779B9, 0x85EBCA6B, 0xC2B2AE35];
    for (var lane = 0; lane < 4; lane++) {
      var h = salts[lane];
      for (var i = 0; i < seed.length; i++) {
        h ^= (seed[i] ^ (((lane + 1) * 31 + i) & 0xFF));
        h = _mul32(h, 0x01000193);
      }
      h ^= h >> 16;
      h = _mul32(h, 0x7FEB352D);
      h ^= h >> 15;
      h = _mul32(h, 0x846CA68B);
      h ^= h >> 16;
      final base = lane * 4;
      bytes[base] = h & 0xFF;
      bytes[base + 1] = (h >> 8) & 0xFF;
      bytes[base + 2] = (h >> 16) & 0xFF;
      bytes[base + 3] = (h >> 24) & 0xFF;
    }
    bytes[6] = (bytes[6] & 0x0F) | 0x50;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    return bytes;
  }

  @override
  Future<void> connect() async {
    if (_connected) return;
    try {
      final cmdSocket = await Socket.connect(
        host,
        port,
        timeout: connectTimeout,
      );
      cmdSocket.setOption(SocketOption.tcpNoDelay, true);
      _cmdSocket = cmdSocket;
      _cmdIterator = StreamIterator<PtpIpPacket>(_cmdPacketQueue.stream);

      _cmdSub = cmdSocket.listen(
        (chunk) {
          try {
            _cmdDecoder.addChunk(chunk);
            for (final pkt in _cmdDecoder.drainPackets()) {
              if (!_cmdPacketQueue.isClosed) {
                _cmdPacketQueue.add(pkt);
              }
            }
          } catch (e, st) {
            if (!_cmdPacketQueue.isClosed) {
              _cmdPacketQueue.addError(e, st);
            }
          }
        },
        onError: (Object err, StackTrace st) {
          if (!_cmdPacketQueue.isClosed) {
            _cmdPacketQueue.addError(err, st);
          }
        },
        onDone: () {
          _connected = false;
          if (!_cmdPacketQueue.isClosed) {
            _cmdPacketQueue.close();
          }
        },
      );

      final initReq = InitCommandRequestPacket(
        guid: clientGuid,
        hostName: clientName,
      );
      cmdSocket.add(initReq.encode());
      await cmdSocket.flush();

      final ackPkt = await _nextCmdPacket(connectTimeout);
      if (ackPkt is InitFailPacket) {
        throw PtpException(
          'Camera rejected PTP/IP InitCommand (reason=0x${ackPkt.reason.toRadixString(16)})',
        );
      }
      if (ackPkt is! InitCommandAckPacket) {
        throw PtpProtocolException(
          'Expected InitCommandAck, got ${ackPkt.runtimeType}',
        );
      }
      _cameraName = ackPkt.cameraName;

      final eventSocket = await Socket.connect(
        host,
        port,
        timeout: connectTimeout,
      );
      eventSocket.setOption(SocketOption.tcpNoDelay, true);
      _eventSocket = eventSocket;

      final eventAckCompleter = Completer<void>();
      _eventSub = eventSocket.listen(
        (chunk) {
          try {
            _eventDecoder.addChunk(chunk);
            for (final pkt in _eventDecoder.drainPackets()) {
              if (pkt is InitEventAckPacket && !eventAckCompleter.isCompleted) {
                eventAckCompleter.complete();
              } else if (pkt is InitFailPacket &&
                  !eventAckCompleter.isCompleted) {
                eventAckCompleter.completeError(
                  PtpException(
                    'Camera rejected PTP/IP InitEvent (reason=0x${pkt.reason.toRadixString(16)})',
                  ),
                );
              } else if (pkt is EventPacket) {
                _eventController.add(
                  PtpEvent(
                    eventCode: pkt.eventCode,
                    transactionId: pkt.transactionId,
                    params: pkt.params,
                  ),
                );
              }
            }
          } catch (e, st) {
            if (!eventAckCompleter.isCompleted) {
              eventAckCompleter.completeError(e, st);
            }
          }
        },
        onError: (Object err, StackTrace st) {
          if (!eventAckCompleter.isCompleted) {
            eventAckCompleter.completeError(err, st);
          }
        },
        onDone: () {
          if (!eventAckCompleter.isCompleted) {
            eventAckCompleter.completeError(
              PtpException(
                'PTP/IP event socket closed by camera before InitEventAck',
              ),
            );
          }
        },
      );

      eventSocket.add(
        InitEventRequestPacket(connectionNumber: ackPkt.connectionNumber)
            .encode(),
      );
      await eventSocket.flush();
      await eventAckCompleter.future.timeout(connectTimeout);

      _connected = true;
    } catch (_) {
      await disconnect();
      rethrow;
    }
  }

  Future<PtpIpPacket> _nextCmdPacket(Duration timeout) async {
    final iter = _cmdIterator;
    if (iter == null) {
      throw PtpException('PTP/IP command socket is not initialized');
    }
    final hasNext = await iter.moveNext().timeout(
          timeout,
          onTimeout: () => throw TimeoutException(
            'Timed out waiting for PTP/IP packet from $host:$port',
            timeout,
          ),
        );
    if (!hasNext) {
      throw PtpException('PTP/IP command socket closed by camera');
    }
    return iter.current;
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    final iter = _cmdIterator;
    _cmdIterator = null;
    try {
      await iter?.cancel().timeout(const Duration(milliseconds: 300));
    } catch (_) {}
    await _cmdSub?.cancel();
    await _eventSub?.cancel();
    _cmdSub = null;
    _eventSub = null;
    try {
      _cmdSocket?.destroy();
    } catch (_) {}
    try {
      _eventSocket?.destroy();
    } catch (_) {}
    _cmdSocket = null;
    _eventSocket = null;
    if (!_cmdPacketQueue.isClosed) {
      unawaited(_cmdPacketQueue.close());
    }
  }

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _txChain = _txChain.then((_) async {
      try {
        final result = await action();
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  @override
  Future<PtpCommandResult> sendCommand(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    Duration timeout = const Duration(seconds: 15),
  }) {
    final buffer = BytesBuilder(copy: false);
    return sendCommandStreaming(
      opcode,
      params: params,
      dataOut: dataOut,
      onDataChunk: (chunk, _) => buffer.add(chunk),
      timeout: timeout,
    ).then((res) {
      return PtpCommandResult(
        responseCode: res.responseCode,
        params: res.params,
        data: buffer.takeBytes(),
      );
    });
  }

  @override
  Future<PtpCommandResult> sendCommandStreaming(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    required DataChunkHandler onDataChunk,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 120),
  }) {
    if (!_connected || _cmdSocket == null) {
      throw PtpException('Not connected to PTP/IP camera', opcode: opcode);
    }

    return _serialized(() async {
      if (cancelToken?.isCancelled == true) {
        throw PtpException('Transfer cancelled before start', opcode: opcode);
      }

      final txId = _nextTransactionId++;
      final socket = _cmdSocket!;
      final hasDataOut = dataOut != null && dataOut.isNotEmpty;

      socket.add(
        CmdRequestPacket(
          dataPhaseInfo: hasDataOut ? 2 : 1,
          opcode: opcode,
          transactionId: txId,
          params: params,
        ).encode(),
      );

      if (hasDataOut) {
        socket.add(
          StartDataPacket(
            transactionId: txId,
            totalDataLength: dataOut.length,
          ).encode(),
        );
        socket.add(
          EndDataPacket(transactionId: txId, payload: dataOut).encode(),
        );
      }
      await socket.flush();

      int? expectedTotalBytes;
      var cancelSent = false;

      while (true) {
        if (cancelToken?.isCancelled == true && !cancelSent) {
          cancelSent = true;
          socket.add(CancelTransactionPacket(transactionId: txId).encode());
          await socket.flush();
          throw PtpException('Transfer cancelled', opcode: opcode);
        }

        final pkt = await _nextCmdPacket(timeout);
        if (pkt is PingPacket) {
          socket.add(const PongPacket().encode());
          await socket.flush();
          continue;
        }
        if (pkt is StartDataPacket && pkt.transactionId == txId) {
          expectedTotalBytes = pkt.totalDataLength;
          continue;
        }
        if (pkt is DataPacket && pkt.transactionId == txId) {
          if (pkt.payload.isNotEmpty) {
            await onDataChunk(pkt.payload, expectedTotalBytes);
          }
          continue;
        }
        if (pkt is EndDataPacket && pkt.transactionId == txId) {
          if (pkt.payload.isNotEmpty) {
            await onDataChunk(pkt.payload, expectedTotalBytes);
          }
          continue;
        }
        if (pkt is CmdResponsePacket && pkt.transactionId == txId) {
          return PtpCommandResult(
            responseCode: pkt.responseCode,
            params: pkt.params,
            data: Uint8List(0),
          );
        }
      }
    });
  }
}
