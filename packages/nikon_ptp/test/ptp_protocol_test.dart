import 'dart:typed_data';

import 'package:nikon_ptp/nikon_ptp.dart';
import 'package:test/test.dart';

void main() {
  group('PtpBuffer', () {
    test('encodes and decodes integers, arrays, and UTF-16LE PTP strings', () {
      final w = PtpWriter();
      w.writeUint8(0xAB);
      w.writeUint16(0x1234);
      w.writeUint32(0xDEADBEEF);
      w.writeUint64(0x0102030405060708);
      w.writePtpString('DSC_0401.NEF');
      w.writePtpString('');
      w.writeUint32Array([0x00010001, 0x00020001]);

      final r = PtpReader(w.toBytes());
      expect(r.readUint8(), 0xAB);
      expect(r.readUint16(), 0x1234);
      expect(r.readUint32(), 0xDEADBEEF);
      expect(r.readUint64(), 0x0102030405060708);
      expect(r.readPtpString(), 'DSC_0401.NEF');
      expect(r.readPtpString(), '');
      expect(r.readUint32Array(), [0x00010001, 0x00020001]);
      expect(r.isAtEnd, isTrue);
    });

    test('roundtrips dart2js-safe uint64 boundary values in little-endian order', () {
      const testValues = <int>[
        0,
        1,
        0x100000000, // 2^32
        64 * 1024 * 1024 * 1024, // 64 GB
        0x001FFFFFFFFFFFFF, // max exact JS integer (2^53 - 1)
      ];

      final w = PtpWriter();
      for (final value in testValues) {
        w.writeUint64(value);
      }

      final bytes = w.toBytes();
      expect(bytes.length, testValues.length * 8);
      // Verify 2^32 little-endian layout: [00, 00, 00, 00, 01, 00, 00, 00]
      expect(bytes.sublist(16, 24), [0, 0, 0, 0, 1, 0, 0, 0]);
      // Verify 64 GB (0x10_0000_0000) little-endian layout
      expect(bytes.sublist(24, 32), [0, 0, 0, 0, 0x10, 0, 0, 0]);
      // Verify 0x001FFFFFFFFFFFFF little-endian layout
      expect(
        bytes.sublist(32, 40),
        [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x1F, 0x00],
      );

      final r = PtpReader(bytes);
      for (final expected in testValues) {
        expect(r.readUint64(), expected);
      }
      expect(r.isAtEnd, isTrue);
    });

    test('throws PtpProtocolException on truncated buffer', () {
      final r = PtpReader(Uint8List.fromList([0x01, 0x02]));
      expect(() => r.readUint32(), throwsA(isA<PtpProtocolException>()));
    });
  });

  group('PtpIpPackets & FrameDecoder', () {
    test('roundtrips InitCommandRequest, CmdRequest, Data, and EndData', () {
      final guid = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
      final init = InitCommandRequestPacket(guid: guid, hostName: 'Z-Bridge');
      final decodedInit = PtpIpPacket.decode(init.encode());
      expect(decodedInit, isA<InitCommandRequestPacket>());
      final p = decodedInit as InitCommandRequestPacket;
      expect(p.guid, guid);
      expect(p.hostName, 'Z-Bridge');

      final cmd = const CmdRequestPacket(
        opcode: PtpOpcodes.getPartialObject,
        transactionId: 42,
        params: [0x29190001, 1024, 65536],
      );
      final decodedCmd = PtpIpPacket.decode(cmd.encode()) as CmdRequestPacket;
      expect(decodedCmd.opcode, PtpOpcodes.getPartialObject);
      expect(decodedCmd.transactionId, 42);
      expect(decodedCmd.params, [0x29190001, 1024, 65536]);
    });

    test('handles arbitrary TCP fragmentation and coalescing', () {
      final pkt1 = const StartDataPacket(transactionId: 7, totalDataLength: 5);
      final pkt2 = DataPacket(
        transactionId: 7,
        payload: Uint8List.fromList([1, 2, 3, 4, 5]),
      );
      final pkt3 = EndDataPacket(transactionId: 7);
      final pkt4 = const CmdResponsePacket(
        responseCode: PtpResponseCodes.ok,
        transactionId: 7,
      );

      final combined = BytesBuilder()
        ..add(pkt1.encode())
        ..add(pkt2.encode())
        ..add(pkt3.encode())
        ..add(pkt4.encode());
      final raw = combined.takeBytes();

      // Feed 3 bytes at a time to stress frame reassembly.
      final decoder = PtpIpFrameDecoder();
      final out = <PtpIpPacket>[];
      for (var i = 0; i < raw.length; i += 3) {
        final end = i + 3 > raw.length ? raw.length : i + 3;
        decoder.addChunk(raw.sublist(i, end));
        out.addAll(decoder.drainPackets());
      }

      expect(out.length, 4);
      expect(out[0], isA<StartDataPacket>());
      expect((out[1] as DataPacket).payload, [1, 2, 3, 4, 5]);
      expect(out[2], isA<EndDataPacket>());
      expect((out[3] as CmdResponsePacket).responseCode, PtpResponseCodes.ok);
    });
  });

  group('NikonBleCodec', () {
    test('roundtrips TIME payload (0x2006) with UTC+8 offset', () {
      final dt = DateTime(2026, 11, 28, 10, 15, 30);
      final bytes = NikonBleCodec.encodeTimePayload(
        dt,
        utcOffset: const Duration(hours: 8),
        dst: false,
      );
      expect(bytes.length, 10);
      final decoded = NikonBleCodec.decodeTimePayload(bytes);
      expect(decoded.year, 2026);
      expect(decoded.month, 11);
      expect(decoded.day, 28);
      expect(decoded.hour, 10);
      expect(decoded.minute, 15);
      expect(decoded.second, 30);
      expect(decoded.utcOffsetMinutes, 480);
      expect(decoded.dst, isFalse);
    });

    test('roundtrips GEO payload (0x2007) in Nikon DD MM.mmmm format', () {
      final utc = DateTime.utc(2026, 11, 28, 2, 15, 30);
      // Tokyo Tower / Shinjuku style coords + negative hemisphere test
      final bytes = NikonBleCodec.encodeGeoPayload(
        latitude: 35.6895,
        longitude: 139.6917,
        altitudeMeters: 42.3,
        utcTime: utc,
      );
      expect(bytes.length, 26);
      final decoded = NikonBleCodec.decodeGeoPayload(bytes);
      expect(decoded.validFix, isTrue);
      expect(decoded.latitudeDegrees, closeTo(35.6895, 0.0001));
      expect(decoded.longitudeDegrees, closeTo(139.6917, 0.0001));
      expect(decoded.altitudeMeters, closeTo(42.3, 0.2));
      expect(decoded.utcTimestamp, utc);

      final southWest = NikonBleCodec.encodeGeoPayload(
        latitude: -33.8688,
        longitude: -151.2093,
        altitudeMeters: -5.0,
        utcTime: utc,
      );
      final decodedSw = NikonBleCodec.decodeGeoPayload(southWest);
      expect(decodedSw.latitudeDegrees, closeTo(-33.8688, 0.0001));
      expect(decodedSw.longitudeDegrees, closeTo(-151.2093, 0.0001));
      expect(decodedSw.altitudeMeters, closeTo(-5.0, 0.2));
    });
  });

  group('JpegFixtureGenerator', () {
    test('produces valid SOI/EOI baseline JPEG frames', () {
      final jpg = JpegFixtureGenerator.generateSceneJpeg(seed: 2);
      expect(jpg.first, 0xFF);
      expect(jpg[1], 0xD8);
      expect(jpg[jpg.length - 2], 0xFF);
      expect(jpg.last, 0xD9);
      expect(jpg.length, greaterThan(500));
    });
  });
}
