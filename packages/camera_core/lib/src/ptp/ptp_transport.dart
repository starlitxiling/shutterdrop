import 'dart:async';
import 'dart:typed_data';

import '../camera_contract.dart';
import 'ptp_models.dart';

class PtpCommandResult {
  const PtpCommandResult({
    required this.responseCode,
    required this.params,
    required this.data,
  });

  final int responseCode;
  final List<int> params;
  final Uint8List data;
}

typedef DataChunkHandler = FutureOr<void> Function(
  Uint8List chunk,
  int? totalExpectedBytes,
);

/// Optional interface implemented by socket-backed transports that can notify
/// sessions immediately when the underlying connection closes unexpectedly.
abstract interface class PtpDisconnectNotifiable implements PtpTransport {
  set onUnexpectedDisconnect(void Function(String reason)? handler);
}

/// Platform-agnostic PTP/MTP transport abstraction shared across PTP/IP TCP,
/// native USB-C bulk channels, and in-memory camera simulators.
abstract class PtpTransport {
  bool get isConnected;
  String get transportLabel;
  Stream<PtpEvent> get events;

  Future<void> connect();
  Future<void> disconnect();

  Future<PtpCommandResult> sendCommand(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    Duration timeout = const Duration(seconds: 15),
  });

  /// Streams inbound data chunks as they arrive without buffering an entire
  /// large RAW/video object in memory.
  Future<PtpCommandResult> sendCommandStreaming(
    int opcode, {
    List<int> params = const [],
    required DataChunkHandler onDataChunk,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 120),
  });
}
