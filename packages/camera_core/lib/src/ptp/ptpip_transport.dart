import 'dart:async';
import 'dart:collection';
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
class PtpIpTransport implements PtpTransport, PtpDisconnectNotifiable {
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

  static const int _backpressureHighWaterBytes = 8 * 1024 * 1024;
  static const int _backpressureLowWaterBytes = 2 * 1024 * 1024;
  static const int _coalesceThresholdBytes = 256 * 1024;
  static const Duration _coalesceMaxDelay = Duration(milliseconds: 40);

  final PtpIpFrameDecoder _cmdDecoder = PtpIpFrameDecoder();
  final PtpIpFrameDecoder _eventDecoder = PtpIpFrameDecoder();
  final StreamController<PtpEvent> _eventController =
      StreamController<PtpEvent>.broadcast();

  final Queue<PtpIpPacket> _readyPackets = Queue<PtpIpPacket>();
  Completer<void>? _packetArrived;
  Object? _queueError;
  StackTrace? _queueErrorStack;
  bool _queueClosed = false;

  bool _connected = false;
  int _queuedPayloadBytes = 0;
  bool _cmdReadPaused = false;
  int? _coalesceTxId;
  final BytesBuilder _coalesceBuf = BytesBuilder(copy: false);
  Timer? _coalesceFlushTimer;
  int _nextTransactionId = 1;
  Future<void> _txChain = Future<void>.value();
  String _cameraName = '';

  /// Optional hook invoked if the command TCP socket closes unexpectedly while
  /// the transport was connected.
  @override
  void Function(String reason)? onUnexpectedDisconnect;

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

  void _notifyPacketWaiter() {
    final waiter = _packetArrived;
    if (waiter != null && !waiter.isCompleted) {
      _packetArrived = null;
      waiter.complete();
    }
  }

  void _enqueueCmdPacket(PtpIpPacket pkt) {
    if (_queueClosed) return;
    if (pkt is DataPacket) {
      _queuedPayloadBytes += pkt.payload.length;
    } else if (pkt is EndDataPacket) {
      _queuedPayloadBytes += pkt.payload.length;
    }
    _readyPackets.addLast(pkt);
    _notifyPacketWaiter();
    if (!_cmdReadPaused &&
        _queuedPayloadBytes >= _backpressureHighWaterBytes) {
      _cmdReadPaused = true;
      _cmdSub?.pause();
    }
  }

  void _enqueueCmdError(Object err, StackTrace st) {
    if (_queueClosed) return;
    _queueError ??= err;
    _queueErrorStack ??= st;
    _notifyPacketWaiter();
  }

  void _closeCmdQueue() {
    _queueClosed = true;
    _notifyPacketWaiter();
  }

  void _handleSocketClosedCleanup(String reason) {
    _flushCoalescedData();
    final wasConnected = _connected;
    _connected = false;
    _coalesceFlushTimer?.cancel();
    _coalesceFlushTimer = null;
    _coalesceTxId = null;
    _coalesceBuf.clear();
    _queuedPayloadBytes = 0;
    _cmdReadPaused = false;
    _closeCmdQueue();

    final cmdSub = _cmdSub;
    final eventSub = _eventSub;
    final cmdSock = _cmdSocket;
    final eventSock = _eventSocket;
    _cmdSub = null;
    _eventSub = null;
    _cmdSocket = null;
    _eventSocket = null;
    if (cmdSub != null) unawaited(cmdSub.cancel());
    if (eventSub != null) unawaited(eventSub.cancel());
    try {
      cmdSock?.destroy();
    } catch (_) {}
    try {
      eventSock?.destroy();
    } catch (_) {}

    if (wasConnected) {
      onUnexpectedDisconnect?.call(reason);
    }
  }

  void _flushCoalescedData() {
    _coalesceFlushTimer?.cancel();
    _coalesceFlushTimer = null;
    final txId = _coalesceTxId;
    if (txId == null || _coalesceBuf.isEmpty) {
      _coalesceTxId = null;
      return;
    }
    final merged = _coalesceBuf.takeBytes();
    _coalesceTxId = null;
    _enqueueCmdPacket(DataPacket(transactionId: txId, payload: merged));
  }

  @override
  Future<void> connect() async {
    if (_connected) return;
    _readyPackets.clear();
    _packetArrived = null;
    _queueError = null;
    _queueErrorStack = null;
    _queueClosed = false;
    _queuedPayloadBytes = 0;
    _cmdReadPaused = false;
    _coalesceTxId = null;
    _coalesceBuf.clear();
    try {
      final cmdSocket = await Socket.connect(
        host,
        port,
        timeout: connectTimeout,
      );
      cmdSocket.setOption(SocketOption.tcpNoDelay, true);
      _cmdSocket = cmdSocket;

      _cmdSub = cmdSocket.listen(
        (chunk) {
          try {
            _cmdDecoder.addChunk(chunk);
            for (final pkt in _cmdDecoder.drainPackets()) {
              if (pkt is PingPacket) {
                try {
                  cmdSocket.add(const PongPacket().encode());
                } catch (_) {}
                continue;
              }
              if (pkt is DataPacket) {
                if (_coalesceTxId != null &&
                    _coalesceTxId != pkt.transactionId) {
                  _flushCoalescedData();
                }
                // Zero-copy fast path for already-large DataPackets: bypass
                // BytesBuilder copying when no partial chunk is buffered.
                if (_coalesceBuf.isEmpty &&
                    pkt.payload.length >= _coalesceThresholdBytes) {
                  _coalesceTxId = null;
                  _enqueueCmdPacket(pkt);
                } else {
                  _coalesceTxId = pkt.transactionId;
                  _coalesceBuf.add(pkt.payload);
                  if (_coalesceBuf.length >= _coalesceThresholdBytes) {
                    _flushCoalescedData();
                  } else {
                    _coalesceFlushTimer ??=
                        Timer(_coalesceMaxDelay, _flushCoalescedData);
                  }
                }
                continue;
              }
              if (pkt is EndDataPacket) {
                if (_coalesceTxId == pkt.transactionId &&
                    _coalesceBuf.isNotEmpty) {
                  _coalesceFlushTimer?.cancel();
                  _coalesceFlushTimer = null;
                  _coalesceBuf.add(pkt.payload);
                  final merged = _coalesceBuf.takeBytes();
                  _coalesceTxId = null;
                  _enqueueCmdPacket(
                    EndDataPacket(
                      transactionId: pkt.transactionId,
                      payload: merged,
                    ),
                  );
                } else {
                  _flushCoalescedData();
                  _enqueueCmdPacket(pkt);
                }
                continue;
              }
              _flushCoalescedData();
              _enqueueCmdPacket(pkt);
            }
          } catch (e, st) {
            _flushCoalescedData();
            _enqueueCmdError(e, st);
          }
        },
        onError: (Object err, StackTrace st) {
          _flushCoalescedData();
          _enqueueCmdError(err, st);
        },
        onDone: () {
          _handleSocketClosedCleanup('PTP/IP command socket closed by camera');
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
              } else if (pkt is PingPacket) {
                // CIPA DC-X005 Probe_Request (0x0D) keepalive on Event channel:
                // respond immediately so camera firmware never drops long transfers.
                try {
                  eventSocket.add(const PongPacket().encode());
                } catch (_) {}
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
          } else if (_connected) {
            _handleSocketClosedCleanup('PTP/IP event socket closed by camera');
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

  void _releaseQueuedBytes(PtpIpPacket pkt) {
    if (pkt is DataPacket) {
      _queuedPayloadBytes =
          (_queuedPayloadBytes - pkt.payload.length).clamp(0, 1 << 30);
    } else if (pkt is EndDataPacket) {
      _queuedPayloadBytes =
          (_queuedPayloadBytes - pkt.payload.length).clamp(0, 1 << 30);
    }
    if (_cmdReadPaused && _queuedPayloadBytes <= _backpressureLowWaterBytes) {
      _cmdReadPaused = false;
      _cmdSub?.resume();
    }
  }

  /// Drains leftover packets for a cancelled/aborted [txId] so the 8 MiB
  /// backpressure pause never deadlocks and the next PTP command never collides
  /// with in-flight camera frames on the command TCP stream.
  Future<void> _drainAbortedTransaction(
    int txId, {
    Duration budget = const Duration(milliseconds: 1500),
  }) async {
    if (!_connected) return;
    final sw = Stopwatch()..start();
    try {
      while (_connected) {
        final remaining = budget - sw.elapsed;
        if (remaining <= Duration.zero) {
          await disconnect();
          return;
        }
        final pkt = await _nextCmdPacket(remaining);
        if (pkt == null) continue;
        if (pkt is PingPacket) {
          try {
            _cmdSocket?.add(const PongPacket().encode());
          } catch (_) {}
          continue;
        }
        if ((pkt is CmdResponsePacket && pkt.transactionId == txId) ||
            (pkt is CancelTransactionPacket && pkt.transactionId == txId)) {
          return;
        }
      }
    } catch (_) {
      if (_connected) {
        await disconnect();
      }
    }
  }

  void _discardBufferedForTx(int txId) {
    if (_readyPackets.isEmpty) {
      if (_cmdReadPaused && _queuedPayloadBytes <= _backpressureLowWaterBytes) {
        _cmdReadPaused = false;
        _cmdSub?.resume();
      }
      return;
    }
    final keep = <PtpIpPacket>[];
    while (_readyPackets.isNotEmpty) {
      final pkt = _readyPackets.removeFirst();
      final matches = (pkt is DataPacket && pkt.transactionId == txId) ||
          (pkt is EndDataPacket && pkt.transactionId == txId) ||
          (pkt is StartDataPacket && pkt.transactionId == txId);
      if (matches) {
        _releaseQueuedBytes(pkt);
      } else {
        keep.add(pkt);
      }
    }
    for (final pkt in keep) {
      _readyPackets.addLast(pkt);
    }
    if (_cmdReadPaused && _queuedPayloadBytes <= _backpressureLowWaterBytes) {
      _cmdReadPaused = false;
      _cmdSub?.resume();
    }
  }

  Future<PtpIpPacket?> _nextCmdPacket(
    Duration timeout, {
    Future<void>? stallFuture,
    bool Function()? isStalled,
    bool Function()? isCancelled,
  }) async {
    while (true) {
      if (isCancelled?.call() == true) {
        return null;
      }
      if (_readyPackets.isNotEmpty) {
        final pkt = _readyPackets.removeFirst();
        _releaseQueuedBytes(pkt);
        return pkt;
      }
      if (_queueError != null) {
        final err = _queueError!;
        final st = _queueErrorStack ?? StackTrace.current;
        _queueError = null;
        _queueErrorStack = null;
        Error.throwWithStackTrace(err, st);
      }
      if (_queueClosed) {
        throw PtpException('PTP/IP command socket closed by camera');
      }
      if (isStalled?.call() == true) {
        throw TimeoutException(
          'Timed out waiting for PTP/IP packet from $host:$port',
          timeout,
        );
      }
      final waiter = _packetArrived ??= Completer<void>();
      if (stallFuture != null) {
        await Future.any<void>([waiter.future, stallFuture]);
        if (isCancelled?.call() == true) {
          return null;
        }
        if (_readyPackets.isEmpty &&
            _queueError == null &&
            !_queueClosed &&
            isStalled?.call() == true) {
          throw TimeoutException(
            'Timed out waiting for PTP/IP packet from $host:$port',
            timeout,
          );
        }
      } else {
        await waiter.future.timeout(
          timeout,
          onTimeout: () => throw TimeoutException(
            'Timed out waiting for PTP/IP packet from $host:$port',
            timeout,
          ),
        );
      }
    }
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    _coalesceFlushTimer?.cancel();
    _coalesceFlushTimer = null;
    _coalesceTxId = null;
    _coalesceBuf.clear();
    _queuedPayloadBytes = 0;
    _cmdReadPaused = false;
    _readyPackets.clear();
    _closeCmdQueue();
    final cmdSub = _cmdSub;
    final eventSub = _eventSub;
    _cmdSub = null;
    _eventSub = null;
    await cmdSub?.cancel();
    await eventSub?.cancel();
    try {
      _cmdSocket?.destroy();
    } catch (_) {}
    try {
      _eventSocket?.destroy();
    } catch (_) {}
    _cmdSocket = null;
    _eventSocket = null;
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
      final socket = _cmdSocket;
      if (!_connected || socket == null) {
        throw PtpException('Not connected to PTP/IP camera', opcode: opcode);
      }

      final txId = _nextTransactionId++;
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
      var enteredDataPhase = false;
      var timedOut = false;
      final activitySw = Stopwatch()..start();
      var lastActivityMs = 0;
      final timeoutMs = timeout.inMilliseconds;
      final stallCompleter = Completer<void>();
      final cancelCompleter = Completer<void>();
      var cancelListenerActive = true;
      void Function()? onCancel;
      if (cancelToken != null) {
        onCancel = () {
          if (cancelListenerActive && !cancelCompleter.isCompleted) {
            cancelCompleter.complete();
          }
        };
        cancelToken.addListener(onCancel);
      }
      final wakeFuture = cancelToken != null
          ? Future.any<void>([stallCompleter.future, cancelCompleter.future])
          : stallCompleter.future;
      final watchdog = Timer.periodic(
        const Duration(milliseconds: 500),
        (_) {
          if (!stallCompleter.isCompleted &&
              activitySw.elapsedMilliseconds - lastActivityMs >= timeoutMs) {
            timedOut = true;
            stallCompleter.complete();
          }
        },
      );

      try {
        while (true) {
          if (cancelToken?.isCancelled == true && !cancelSent) {
            cancelSent = true;
            try {
              socket.add(CancelTransactionPacket(transactionId: txId).encode());
              await socket.flush();
            } catch (_) {}
            await _drainAbortedTransaction(txId);
            throw PtpException('Transfer cancelled', opcode: opcode);
          }

          final pkt = await _nextCmdPacket(
            timeout,
            stallFuture: wakeFuture,
            isStalled: () => timedOut,
            isCancelled:
                cancelToken == null ? null : () => cancelToken.isCancelled,
          );
          if (pkt == null) {
            // Woken immediately by cancelToken; loop back to send CancelTransactionPacket.
            continue;
          }
          lastActivityMs = activitySw.elapsedMilliseconds;
          if (pkt is PingPacket) {
            socket.add(const PongPacket().encode());
            await socket.flush();
            continue;
          }
          if (pkt is StartDataPacket && pkt.transactionId == txId) {
            enteredDataPhase = true;
            final rawLen = pkt.totalDataLength;
            // CIPA DC-X005 allows 0xFFFFFFFF / 0xFFFFFFFFFFFFFFFF (-1 signed)
            // for indeterminate/streaming length; ignore sentinels so caller's
            // expectedSize remains intact.
            if (rawLen > 0 && rawLen != 0xFFFFFFFF) {
              expectedTotalBytes = rawLen;
            }
            continue;
          }
          if (pkt is CancelTransactionPacket && pkt.transactionId == txId) {
            throw PtpException(
              'Camera cancelled PTP/IP transaction',
              opcode: opcode,
            );
          }
          if (pkt is DataPacket && pkt.transactionId == txId) {
            enteredDataPhase = true;
            if (pkt.payload.isNotEmpty) {
              await onDataChunk(pkt.payload, expectedTotalBytes);
            }
            continue;
          }
          if (pkt is EndDataPacket && pkt.transactionId == txId) {
            enteredDataPhase = true;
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
      } on TimeoutException {
        if (enteredDataPhase) {
          // Single-socket PTP/IP framing cannot safely resynchronize after a
          // mid-stream data stall; tear down sockets cleanly for reconnect.
          await disconnect();
        } else if (!cancelSent && _connected) {
          cancelSent = true;
          try {
            socket.add(CancelTransactionPacket(transactionId: txId).encode());
            await socket.flush();
          } catch (_) {}
        }
        rethrow;
      } catch (e) {
        // If onDataChunk failed (e.g. ENOSPC disk full) mid-stream while the
        // camera is still pushing data, cancel & drain so backpressure pause
        // never deadlocks and subsequent commands stay frame-aligned.
        if (enteredDataPhase && !cancelSent && _connected) {
          cancelSent = true;
          try {
            socket.add(CancelTransactionPacket(transactionId: txId).encode());
            await socket.flush();
          } catch (_) {}
          await _drainAbortedTransaction(txId);
        }
        rethrow;
      } finally {
        cancelListenerActive = false;
        if (onCancel != null) {
          cancelToken?.removeListener(onCancel);
        }
        watchdog.cancel();
        _discardBufferedForTx(txId);
      }
    });
  }
}
