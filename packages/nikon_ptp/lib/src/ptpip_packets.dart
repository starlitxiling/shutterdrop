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
        // Last 4 bytes are protocol version; preceding bytes are null-terminated UTF-16LE name.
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

/// Incremental TCP stream framer for PTP/IP packets.
///
/// Handles arbitrary TCP segmentation (partial headers, split payloads, or
/// multiple coalesced packets in one read).
class PtpIpFrameDecoder {
  static const int maxFrameBytes = 32 * 1024 * 1024; // 32 MB safety guard

  final BytesBuilder _buffer = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);
  int _offset = 0;

  void addChunk(List<int> chunk) {
    if (chunk.isEmpty) return;
    if (_offset >= _pending.length) {
      _pending = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
      _offset = 0;
    } else {
      _buffer.add(_pending.sublist(_offset));
      _buffer.add(chunk);
      _pending = _buffer.takeBytes();
      _offset = 0;
    }
  }

  /// Extracts all complete packets currently buffered.
  List<PtpIpPacket> drainPackets() {
    final packets = <PtpIpPacket>[];
    while (true) {
      final avail = _pending.length - _offset;
      if (avail < 8) break;

      final view = ByteData.sublistView(_pending, _offset, _offset + 4);
      final frameLen = view.getUint32(0, Endian.little);
      if (frameLen < 8 || frameLen > maxFrameBytes) {
        throw PtpProtocolException(
          'Invalid PTP/IP frame length: $frameLen',
        );
      }
      if (avail < frameLen) break;

      final frame = Uint8List.sublistView(
        _pending,
        _offset,
        _offset + frameLen,
      );
      _offset += frameLen;
      packets.add(PtpIpPacket.decode(frame));
    }

    if (_offset >= _pending.length) {
      _pending = Uint8List(0);
      _offset = 0;
    } else if (_offset > 65536) {
      _pending = Uint8List.fromList(_pending.sublist(_offset));
      _offset = 0;
    }
    return packets;
  }
}
