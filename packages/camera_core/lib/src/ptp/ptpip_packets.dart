import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'ptp_buffer.dart';

abstract final class PtpIpPacketType {
  static const int initCommandRequest = 0x00000001;
  static const int initCommandAck = 0x00000002;
  static const int initEventRequest = 0x00000003;
  static const int initEventAck = 0x00000004;
  static const int initFail = 0x00000005;
  static const int cmdRequest = 0x00000006;
  static const int cmdResponse = 0x00000007;
  static const int event = 0x00000008;
  static const int startDataPacket = 0x00000009;
  static const int dataPacket = 0x0000000A;
  static const int cancelTransaction = 0x0000000B;
  static const int endDataPacket = 0x0000000C;
  static const int ping = 0x0000000D;
  static const int pong = 0x0000000E;
}

sealed class PtpIpPacket {
  const PtpIpPacket(this.packetType);
  final int packetType;

  Uint8List encode();

  static Uint8List _wrapPacket(int type, Uint8List body) {
    final totalLength = 8 + body.length;
    final w = PtpWriter(totalLength);
    w.writeUint32(totalLength);
    w.writeUint32(type);
    w.writeBytes(body);
    return w.toBytes();
  }

  static PtpIpPacket decode(Uint8List frame) {
    if (frame.length < 8) {
      throw PtpProtocolException(
        'PTP/IP frame too short: ${frame.length} bytes',
      );
    }
    final r = PtpReader(frame);
    final length = r.readUint32();
    final type = r.readUint32();
    if (length != frame.length) {
      throw PtpProtocolException(
        'PTP/IP frame length mismatch: header=$length actual=${frame.length}',
      );
    }

    switch (type) {
      case PtpIpPacketType.initCommandRequest:
        final guid = r.readBytes(16);
        if (r.remaining < 6) {
          throw PtpProtocolException('InitCommandRequest missing name/version');
        }
        final nameBytesLen = r.remaining - 4;
        final nameReader = PtpReader(r.readBytes(nameBytesLen));
        final hostName = nameReader.readNullTerminatedUtf16();
        final version = r.readUint32();
        return InitCommandRequestPacket(
          guid: guid,
          hostName: hostName,
          protocolVersion: version,
        );

      case PtpIpPacketType.initCommandAck:
        final connNum = r.readUint32();
        final cameraGuid = r.readBytes(16);
        if (r.remaining < 6) {
          throw PtpProtocolException('InitCommandAck missing name/version');
        }
        final nameBytesLen = r.remaining - 4;
        final nameReader = PtpReader(r.readBytes(nameBytesLen));
        final cameraName = nameReader.readNullTerminatedUtf16();
        final version = r.readUint32();
        return InitCommandAckPacket(
          connectionNumber: connNum,
          cameraGuid: cameraGuid,
          cameraName: cameraName,
          protocolVersion: version,
        );

      case PtpIpPacketType.initEventRequest:
        return InitEventRequestPacket(connectionNumber: r.readUint32());

      case PtpIpPacketType.initEventAck:
        return const InitEventAckPacket();

      case PtpIpPacketType.initFail:
        return InitFailPacket(reason: r.readUint32());

      case PtpIpPacketType.cmdRequest:
        final dataPhaseInfo = r.readUint32();
        final opcode = r.readUint16();
        final txId = r.readUint32();
        final params = <int>[];
        while (r.remaining >= 4) {
          params.add(r.readUint32());
        }
        return CmdRequestPacket(
          dataPhaseInfo: dataPhaseInfo,
          opcode: opcode,
          transactionId: txId,
          params: params,
        );

      case PtpIpPacketType.cmdResponse:
        final responseCode = r.readUint16();
        final txId = r.readUint32();
        final params = <int>[];
        while (r.remaining >= 4) {
          params.add(r.readUint32());
        }
        return CmdResponsePacket(
          responseCode: responseCode,
          transactionId: txId,
          params: params,
        );

      case PtpIpPacketType.event:
        final eventCode = r.readUint16();
        final txId = r.readUint32();
        final params = <int>[];
        while (r.remaining >= 4) {
          params.add(r.readUint32());
        }
        return EventPacket(
          eventCode: eventCode,
          transactionId: txId,
          params: params,
        );

      case PtpIpPacketType.startDataPacket:
        final txId = r.readUint32();
        final totalDataLen = r.readUint64();
        return StartDataPacket(
          transactionId: txId,
          totalDataLength: totalDataLen,
        );

      case PtpIpPacketType.dataPacket:
        final txId = r.readUint32();
        final payload = r.readRemainingBytes();
        return DataPacket(transactionId: txId, payload: payload);

      case PtpIpPacketType.cancelTransaction:
        return CancelTransactionPacket(transactionId: r.readUint32());

      case PtpIpPacketType.endDataPacket:
        final txId = r.readUint32();
        final payload = r.readRemainingBytes();
        return EndDataPacket(transactionId: txId, payload: payload);

      case PtpIpPacketType.ping:
        return const PingPacket();

      case PtpIpPacketType.pong:
        return const PongPacket();

      default:
        throw PtpProtocolException(
          'Unknown PTP/IP packet type: 0x${type.toRadixString(16)}',
        );
    }
  }
}

class InitCommandRequestPacket extends PtpIpPacket {
  InitCommandRequestPacket({
    required this.guid,
    required this.hostName,
    this.protocolVersion = 0x00010000,
  }) : super(PtpIpPacketType.initCommandRequest) {
    if (guid.length != 16) {
      throw PtpProtocolException('GUID must be 16 bytes, got ${guid.length}');
    }
  }

  final Uint8List guid;
  final String hostName;
  final int protocolVersion;

  @override
  Uint8List encode() {
    final w = PtpWriter(64);
    w.writeBytes(guid);
    w.writeNullTerminatedUtf16(hostName);
    w.writeUint32(protocolVersion);
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class InitCommandAckPacket extends PtpIpPacket {
  InitCommandAckPacket({
    required this.connectionNumber,
    required this.cameraGuid,
    required this.cameraName,
    this.protocolVersion = 0x00010000,
  }) : super(PtpIpPacketType.initCommandAck) {
    if (cameraGuid.length != 16) {
      throw PtpProtocolException(
        'Camera GUID must be 16 bytes, got ${cameraGuid.length}',
      );
    }
  }

  final int connectionNumber;
  final Uint8List cameraGuid;
  final String cameraName;
  final int protocolVersion;

  @override
  Uint8List encode() {
    final w = PtpWriter(64);
    w.writeUint32(connectionNumber);
    w.writeBytes(cameraGuid);
    w.writeNullTerminatedUtf16(cameraName);
    w.writeUint32(protocolVersion);
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class InitEventRequestPacket extends PtpIpPacket {
  const InitEventRequestPacket({required this.connectionNumber})
      : super(PtpIpPacketType.initEventRequest);

  final int connectionNumber;

  @override
  Uint8List encode() {
    final w = PtpWriter(8);
    w.writeUint32(connectionNumber);
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class InitEventAckPacket extends PtpIpPacket {
  const InitEventAckPacket() : super(PtpIpPacketType.initEventAck);

  @override
  Uint8List encode() => PtpIpPacket._wrapPacket(packetType, Uint8List(0));
}

class InitFailPacket extends PtpIpPacket {
  const InitFailPacket({required this.reason}) : super(PtpIpPacketType.initFail);
  final int reason;

  @override
  Uint8List encode() {
    final w = PtpWriter(4);
    w.writeUint32(reason);
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class CmdRequestPacket extends PtpIpPacket {
  const CmdRequestPacket({
    this.dataPhaseInfo = 1,
    required this.opcode,
    required this.transactionId,
    this.params = const [],
  }) : super(PtpIpPacketType.cmdRequest);

  final int dataPhaseInfo;
  final int opcode;
  final int transactionId;
  final List<int> params;

  @override
  Uint8List encode() {
    final w = PtpWriter(12 + params.length * 4);
    w.writeUint32(dataPhaseInfo);
    w.writeUint16(opcode);
    w.writeUint32(transactionId);
    for (final p in params) {
      w.writeUint32(p);
    }
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class CmdResponsePacket extends PtpIpPacket {
  const CmdResponsePacket({
    required this.responseCode,
    required this.transactionId,
    this.params = const [],
  }) : super(PtpIpPacketType.cmdResponse);

  final int responseCode;
  final int transactionId;
  final List<int> params;

  @override
  Uint8List encode() {
    final w = PtpWriter(8 + params.length * 4);
    w.writeUint16(responseCode);
    w.writeUint32(transactionId);
    for (final p in params) {
      w.writeUint32(p);
    }
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class EventPacket extends PtpIpPacket {
  const EventPacket({
    required this.eventCode,
    required this.transactionId,
    this.params = const [],
  }) : super(PtpIpPacketType.event);

  final int eventCode;
  final int transactionId;
  final List<int> params;

  @override
  Uint8List encode() {
    final w = PtpWriter(8 + params.length * 4);
    w.writeUint16(eventCode);
    w.writeUint32(transactionId);
    for (final p in params) {
      w.writeUint32(p);
    }
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class StartDataPacket extends PtpIpPacket {
  const StartDataPacket({
    required this.transactionId,
    required this.totalDataLength,
  }) : super(PtpIpPacketType.startDataPacket);

  final int transactionId;
  final int totalDataLength;

  @override
  Uint8List encode() {
    final w = PtpWriter(12);
    w.writeUint32(transactionId);
    w.writeUint64(totalDataLength);
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class DataPacket extends PtpIpPacket {
  const DataPacket({
    required this.transactionId,
    required this.payload,
  }) : super(PtpIpPacketType.dataPacket);

  final int transactionId;
  final Uint8List payload;

  @override
  Uint8List encode() {
    final w = PtpWriter(4 + payload.length);
    w.writeUint32(transactionId);
    w.writeBytes(payload);
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class CancelTransactionPacket extends PtpIpPacket {
  const CancelTransactionPacket({required this.transactionId})
      : super(PtpIpPacketType.cancelTransaction);

  final int transactionId;

  @override
  Uint8List encode() {
    final w = PtpWriter(4);
    w.writeUint32(transactionId);
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class EndDataPacket extends PtpIpPacket {
  EndDataPacket({
    required this.transactionId,
    Uint8List? payload,
  })  : payload = payload ?? Uint8List(0),
        super(PtpIpPacketType.endDataPacket);

  final int transactionId;
  final Uint8List payload;

  @override
  Uint8List encode() {
    final w = PtpWriter(4 + payload.length);
    w.writeUint32(transactionId);
    w.writeBytes(payload);
    return PtpIpPacket._wrapPacket(packetType, w.toBytes());
  }
}

class PingPacket extends PtpIpPacket {
  const PingPacket() : super(PtpIpPacketType.ping);

  @override
  Uint8List encode() => PtpIpPacket._wrapPacket(packetType, Uint8List(0));
}

class PongPacket extends PtpIpPacket {
  const PongPacket() : super(PtpIpPacketType.pong);

  @override
  Uint8List encode() => PtpIpPacket._wrapPacket(packetType, Uint8List(0));
}

/// Incremental zero-copy TCP stream framer for PTP/IP packets.
///
/// When [streamDataPayloads] is `true` (default), `DataPacket (0x0A)` and
/// `EndDataPacket (0x0C)` frames of arbitrary size (including multi-hundred-MB
/// `.MOV`/`.MP4` videos and 50+ MB RAW files up to 4 GiB) are streamed chunk by
/// chunk using zero-copy `Uint8List.sublistView` slices instead of buffering
/// the entire frame in memory or enforcing [maxFrameBytes].
class PtpIpFrameDecoder {
  PtpIpFrameDecoder({this.streamDataPayloads = true});

  /// Maximum allowed frame length for non-streaming control packets.
  static const int maxFrameBytes = 32 * 1024 * 1024;

  final bool streamDataPayloads;
  final Queue<Uint8List> _chunks = Queue<Uint8List>();
  int _headOffset = 0;
  int _bufferedBytes = 0;

  bool _inDataStream = false;
  int _streamPacketType = 0;
  int _streamTxId = 0;
  int _streamRemaining = 0;

  void addChunk(List<int> chunk) {
    if (chunk.isEmpty) return;
    final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
    _chunks.addLast(bytes);
    _bufferedBytes += bytes.length;
  }

  void _advanceHead(int count) {
    _headOffset += count;
    _bufferedBytes -= count;
    if (_chunks.isNotEmpty && _headOffset >= _chunks.first.length) {
      _chunks.removeFirst();
      _headOffset = 0;
    }
  }

  int _peekUint32(int relativeOffset) {
    final head = _chunks.first;
    final start = _headOffset + relativeOffset;
    if (start + 4 <= head.length) {
      return ByteData.sublistView(head, start, start + 4)
          .getUint32(0, Endian.little);
    }
    var skip = relativeOffset;
    final tmp = Uint8List(4);
    var outIdx = 0;
    var isFirst = true;
    for (final chunk in _chunks) {
      var pos = isFirst ? _headOffset : 0;
      isFirst = false;
      final avail = chunk.length - pos;
      if (skip >= avail) {
        skip -= avail;
        continue;
      }
      pos += skip;
      skip = 0;
      while (pos < chunk.length && outIdx < 4) {
        tmp[outIdx++] = chunk[pos++];
      }
      if (outIdx == 4) break;
    }
    return ByteData.sublistView(tmp).getUint32(0, Endian.little);
  }

  Uint8List _readExact(int count) {
    if (count == 0) return Uint8List(0);
    final head = _chunks.first;
    final headAvail = head.length - _headOffset;
    if (headAvail >= count) {
      final view = Uint8List.sublistView(head, _headOffset, _headOffset + count);
      _advanceHead(count);
      return view;
    }
    final out = Uint8List(count);
    var outOff = 0;
    while (outOff < count) {
      final cur = _chunks.first;
      final curAvail = cur.length - _headOffset;
      final take = math.min(curAvail, count - outOff);
      out.setRange(outOff, outOff + take, cur, _headOffset);
      outOff += take;
      _advanceHead(take);
    }
    return out;
  }

  List<PtpIpPacket> drainPackets() {
    final packets = <PtpIpPacket>[];
    while (true) {
      if (_inDataStream) {
        if (_bufferedBytes == 0) break;
        final head = _chunks.first;
        final headAvail = head.length - _headOffset;
        final take = math.min(headAvail, _streamRemaining);
        final slice =
            Uint8List.sublistView(head, _headOffset, _headOffset + take);
        _advanceHead(take);
        _streamRemaining -= take;
        if (_streamRemaining == 0) {
          _inDataStream = false;
          packets.add(
            _streamPacketType == PtpIpPacketType.endDataPacket
                ? EndDataPacket(transactionId: _streamTxId, payload: slice)
                : DataPacket(transactionId: _streamTxId, payload: slice),
          );
        } else {
          packets.add(DataPacket(transactionId: _streamTxId, payload: slice));
        }
        continue;
      }

      if (_bufferedBytes < 8) break;
      final frameLen = _peekUint32(0);
      final packetType = _peekUint32(4);

      final isStreamingDataFrame = streamDataPayloads &&
          (packetType == PtpIpPacketType.dataPacket ||
              packetType == PtpIpPacketType.endDataPacket);

      if (isStreamingDataFrame) {
        if (frameLen < 12) {
          throw PtpProtocolException(
            'Invalid PTP/IP data frame length: $frameLen',
          );
        }
        if (_bufferedBytes < 12) break;
        final header = _readExact(12);
        final txId = ByteData.sublistView(header, 8, 12)
            .getUint32(0, Endian.little);
        final payloadLen = frameLen - 12;
        if (payloadLen == 0) {
          packets.add(
            packetType == PtpIpPacketType.endDataPacket
                ? EndDataPacket(transactionId: txId)
                : DataPacket(transactionId: txId, payload: Uint8List(0)),
          );
        } else {
          _inDataStream = true;
          _streamPacketType = packetType;
          _streamTxId = txId;
          _streamRemaining = payloadLen;
        }
        continue;
      }

      if (frameLen < 8 || frameLen > maxFrameBytes) {
        throw PtpProtocolException(
          'Invalid PTP/IP frame length: $frameLen',
        );
      }
      if (_bufferedBytes < frameLen) break;

      final frame = _readExact(frameLen);
      packets.add(PtpIpPacket.decode(frame));
    }
    return packets;
  }
}
