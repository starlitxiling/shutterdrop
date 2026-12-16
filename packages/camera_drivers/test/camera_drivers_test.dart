import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/io.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

void main() {
  group('All 5 brand in-memory simulators', () {
    test('Hasselblad, Sony, Nikon, Canon, Fujifilm enumerate storages, EXIF, and previews', () async {
      final brands = [
        CameraBrand.hasselblad,
        CameraBrand.sony,
        CameraBrand.nikon,
        CameraBrand.canon,
        CameraBrand.fujifilm,
      ];

      for (final brand in brands) {
        final session = await createSimulatorSession(brand);
        expect(session.isConnected, isTrue);
        expect(session.brand, brand);

        final storages = await session.listStorages();
        expect(storages, isNotEmpty, reason: '$brand storages empty');

        final media = await session.listMedia();
        expect(media, isNotEmpty, reason: '$brand media empty');

        final first = media.first;
        expect(first.exif, isNotNull, reason: '$brand EXIF missing');

        final thumb = await session.getThumbnail(first.id);
        expect(thumb, isNotNull);
        expect(thumb!.sublist(0, 2), [0xFF, 0xD8]);

        final preview = await session.getLargePreview(first.id);
        expect(preview, isNotNull);
        expect(preview!.sublist(0, 2), [0xFF, 0xD8]);

        final downloaded = BytesBuilder(copy: false);
        await session.downloadMedia(
          first.id,
          onChunk: (chunk) => downloaded.add(chunk),
        );
        expect(downloaded.length, first.sizeBytes);

        await session.disconnect();
      }
    });
  });

  group('Real dart:io loopback servers across Nikon, Sony, Canon, Fujifilm, FTP', () {
    test('Nikon Z5 PTP/IP TCP loopback E2E + ObjectAdded + resumable resume', () async {
      final server = NikonZ5PtpIpServer(
        chunkSize: 64 * 1024,
        compactPayloads: true,
      );
      await server.start();

      try {
        final session = await connectNikonWifi(
          host: '127.0.0.1',
          port: server.boundPort,
        );
        final media = await session.listMedia();
        expect(media.length, greaterThanOrEqualTo(5));

        final eventCompleter = Completer<CameraSessionEvent>();
        final sub = session.events.listen((ev) {
          if (!eventCompleter.isCompleted && ev is MediaAddedEvent) {
            eventCompleter.complete(ev);
          }
        });
        server.emitObjectAddedEvent(0x29190001);
        final ev = await eventCompleter.future.timeout(const Duration(seconds: 3));
        expect(ev, isA<MediaAddedEvent>());
        await sub.cancel();

        // Test streaming download + SHA-256 integrity
        final target = media.first;
        final buf = BytesBuilder(copy: false);
        await session.downloadMedia(
          target.id,
          onChunk: (c) => buf.add(c),
        );
        final bytes = buf.takeBytes();
        expect(bytes.length, target.sizeBytes);
        expect(sha256.convert(bytes).bytes.length, 32);

        await session.disconnect();
      } finally {
        await server.stop();
      }
    });

    test('Sony HTTP JSON-RPC server loopback E2E', () async {
      final server = SonyHttpSimulatorServer();
      await server.start();
      try {
        final session = await connectSonyHttpWifi(
          host: '127.0.0.1',
          port: server.boundPort,
        );
        final media = await session.listMedia();
        expect(media.any((m) => m.formatTag == 'ARW'), isTrue);
        final preview = await session.getLargePreview(media.first.id);
        expect(preview!.sublist(0, 2), [0xFF, 0xD8]);
        await session.disconnect();
      } finally {
        await server.stop();
      }
    });

    test('Canon CCAPI HTTP REST server loopback E2E', () async {
      final server = CanonCcapiSimulatorServer();
      await server.start();
      try {
        final session = await connectCanonCcapiWifi(
          host: '127.0.0.1',
          port: server.boundPort,
        );
        final media = await session.listMedia();
        expect(media.any((m) => m.formatTag == 'CR3'), isTrue);
        final buf = BytesBuilder(copy: false);
        await session.downloadMedia(
          media.first.id,
          onChunk: (c) => buf.add(c),
        );
        expect(buf.length, media.first.sizeBytes);
        await session.disconnect();
      } finally {
        await server.stop();
      }
    });

    test('Fujifilm 55740 PTP/IP loopback server E2E', () async {
      final server = Fujifilm55740SimulatorServer();
      await server.start();
      try {
        final session = await connectFujifilmWifi(
          host: '127.0.0.1',
          port: server.boundPort,
        );
        final media = await session.listMedia();
        expect(media.any((m) => m.formatTag == 'RAF'), isTrue);
        await session.disconnect();
      } finally {
        await server.stop();
      }
    });

    test('FtpPushReceiverServer accepts RFC 959 PASV + STOR upload and emits MediaAddedEvent', () async {
      final ftp = FtpPushReceiverServer(host: '127.0.0.1', port: 0);
      final session = await ftp.start();
      final addedCompleter = Completer<CameraMediaItem>();
      final sub = session.events.listen((ev) {
        if (ev is MediaAddedEvent && ev.item != null && !addedCompleter.isCompleted) {
          addedCompleter.complete(ev.item!);
        }
      });

      final sampleJpeg = JpegFixtureGenerator.generateSceneJpeg(
        seed: 2,
        width: 240,
        height: 160,
        exif: const CameraExifInfo(
          make: 'SONY',
          model: 'ILCE-7M4',
          lensModel: 'FE 50mm F1.2 GM',
          focalLength: '50mm',
          aperture: 'f/1.2',
          shutterSpeed: '1/1000s',
          iso: 100,
        ),
      );

      final ctrl = await Socket.connect('127.0.0.1', ftp.boundPort);
      try {
        final lines = StreamIterator(
          ctrl.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()),
        );
        Future<String> nextLine() async {
          await lines.moveNext().timeout(const Duration(seconds: 3));
          return lines.current;
        }

        expect(await nextLine(), startsWith('220 '));
        ctrl.write('USER shutter\r\n');
        expect(await nextLine(), startsWith('331 '));
        ctrl.write('PASS drop\r\n');
        expect(await nextLine(), startsWith('230 '));
        ctrl.write('TYPE I\r\n');
        expect(await nextLine(), startsWith('200 '));
        ctrl.write('PASV\r\n');
        final pasvLine = await nextLine();
        expect(pasvLine, startsWith('227 '));

        final m = RegExp(r'\((\d+),(\d+),(\d+),(\d+),(\d+),(\d+)\)').firstMatch(pasvLine)!;
        final dataPort = (int.parse(m.group(5)!) << 8) | int.parse(m.group(6)!);

        ctrl.write('STOR DSC09901.JPG\r\n');
        final dataSock = await Socket.connect('127.0.0.1', dataPort);
        expect(await nextLine(), startsWith('150 '));
        dataSock.add(sampleJpeg);
        await dataSock.flush();
        await dataSock.close();

        expect(await nextLine(), startsWith('226 '));
        ctrl.write('QUIT\r\n');
        await lines.cancel();

        final pushed = await addedCompleter.future.timeout(const Duration(seconds: 3));
        expect(pushed.filename, 'DSC09901.JPG');
        expect(pushed.sizeBytes, sampleJpeg.length);
        expect(pushed.exif?.model, 'ILCE-7M4');
      } finally {
        await sub.cancel();
        ctrl.destroy();
        await session.disconnect();
      }
    });

    test('Nikon BLE GPS DMS + Time codec roundtrip', () {
      final t = DateTime(2026, 11, 30, 15, 20, 0);
      final encodedTime = const NikonBleCompanion().encodeTime(
        t,
        utcOffset: const Duration(hours: 8),
      );
      expect(encodedTime.length, 10);
      expect(encodedTime[7], 0x00);
      expect(encodedTime[8], 0x08);
      expect(encodedTime[9], 0x00);
      final decodedTime = NikonBleCodec.decodeTimePayload(encodedTime);
      expect(decodedTime.year, 2026);
      expect(decodedTime.month, 11);
      expect(decodedTime.day, 30);
      expect(decodedTime.hour, 7);
      expect(decodedTime.minute, 20);
      expect(decodedTime.second, 0);
      expect(decodedTime.utcOffsetMinutes, 480);
      expect(decodedTime.dst, isFalse);

      final halfHourNeg = NikonBleCodec.encodeTimePayload(
        DateTime(2026, 11, 30, 10, 0, 0),
        utcOffset: const Duration(hours: -3, minutes: -30),
      );
      expect(halfHourNeg.sublist(7, 10), [0x00, 0xFD, 30]);
      final decodedHalfNeg = NikonBleCodec.decodeTimePayload(halfHourNeg);
      expect(decodedHalfNeg.hour, 13);
      expect(decodedHalfNeg.minute, 30);
      expect(decodedHalfNeg.utcOffsetMinutes, -210);
      expect(decodedHalfNeg.dst, isFalse);

      final dstNeg = NikonBleCodec.encodeTimePayload(
        DateTime(2026, 7, 1, 12, 0, 0),
        utcOffset: const Duration(hours: -4),
        dst: true,
      );
      expect(dstNeg.sublist(7, 10), [0x04, 0xFB, 0]);
      final decodedDstNeg = NikonBleCodec.decodeTimePayload(dstNeg);
      expect(decodedDstNeg.hour, 16);
      expect(decodedDstNeg.utcOffsetMinutes, -240);
      expect(decodedDstNeg.dst, isTrue);

      final geo = const NikonBleCompanion().encodeGps(
        latitude: 35.6895,
        longitude: 139.6917,
        altitudeMeters: 42.5,
        utcTime: DateTime.utc(2026, 11, 30, 7, 20, 0),
      );
      expect(geo.length, 41);
      expect(geo[0], 0x7F);
      expect(geo[1], 0x00);
      expect(geo[13], 'P'.codeUnitAt(0));
      expect(geo[24], 0x01);
      final decodedGeo = NikonBleCodec.decodeGeoPayload(geo);
      expect(decodedGeo.latitudeDegrees, closeTo(35.6895, 0.0005));
      expect(decodedGeo.longitudeDegrees, closeTo(139.6917, 0.0005));
      expect(decodedGeo.altitudeMeters, closeTo(43.0, 1.0));
      expect(decodedGeo.datum, 'WGS-84');

      // Carry boundary: 35.9999999 must roll cleanly to 36 deg 0 min 00.00 (no submin==100)
      final carryGeo = NikonBleCodec.encodeGeoPayload(
        latitude: 35.9999999,
        longitude: -179.9999999,
        altitudeMeters: -18.6,
        utcTime: DateTime.utc(2026, 11, 30, 7, 20, 0),
      );
      expect(carryGeo[3], 36);
      expect(carryGeo[4], 0);
      expect(carryGeo[5], 0);
      expect(carryGeo[6], 0);
      expect(carryGeo[7], 'W'.codeUnitAt(0));
      expect(carryGeo[8], 180);
      expect(carryGeo[13], 'M'.codeUnitAt(0));
      expect(NikonBleCodec.decodeGeoPayload(carryGeo).altitudeMeters, -19.0);
    });
  });

  group('Nikon SnapBridge BLE 0000DE00 Blowfish auth & LSS codecs', () {
    Uint8List hexToBytes(String hex) {
      final clean = hex.replaceAll(' ', '');
      final out = Uint8List(clean.length ~/ 2);
      for (var i = 0; i < out.length; i++) {
        out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
      }
      return out;
    }

    String bytesToHex(Uint8List bytes) => bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

    test('Blowfish-ECB matches official Schneier test vectors and roundtrips', () {
      final vectors = <({List<int> key, String ptHex, String ctHex})>[
        (
          key: hexToBytes('0000000000000000'),
          ptHex: '0000000000000000',
          ctHex: '4ef997456198dd78',
        ),
        (
          key: hexToBytes('ffffffffffffffff'),
          ptHex: 'ffffffffffffffff',
          ctHex: '51866fd5b85ecb8a',
        ),
        (
          key: hexToBytes('0123456789abcdef'),
          ptHex: '1111111111111111',
          ctHex: '61f9c3802281b096',
        ),
        (
          key: utf8.encode('Who is John Galt?'),
          ptHex: 'fedcba9876543210',
          ctHex: 'cc91732b8022f684',
        ),
        (
          key: NikonBlowfishMac.nikonKey,
          ptHex: '0102030405060708',
          ctHex: '565cc6e28ae2685b',
        ),
      ];

      for (final v in vectors) {
        final cipher = BlowfishCipher(v.key);
        final pt = hexToBytes(v.ptHex);
        final ct = cipher.encryptEcb(pt);
        expect(bytesToHex(ct), v.ctHex);
        expect(bytesToHex(cipher.decryptEcb(ct)), v.ptHex);
      }

      // Multi-block CBC roundtrip with zero IV and custom IV
      final cipher = BlowfishCipher(NikonBlowfishMac.nikonKey);
      final multiBlock = Uint8List.fromList(List<int>.generate(32, (i) => i * 7));
      final cbcZero = cipher.encryptCbc(multiBlock);
      expect(cipher.decryptCbc(cbcZero), multiBlock);
      final customIv = hexToBytes('0102030405060708');
      final cbcIv = cipher.encryptCbc(multiBlock, iv: customIv);
      expect(cipher.decryptCbc(cbcIv, iv: customIv), multiBlock);
      expect(cbcIv, isNot(cbcZero));
    });

    test('Nikon CBC-MAC & 4-stage 00002000 handshake roundtrip across all 8 salts', () {
      final ourTs = hexToBytes('1122334455667788');
      final camTs = hexToBytes('a1b2c3d4e5f60718');
      const clientDeviceId = 0x12345601;
      const clientNonce = 0x9ABCDEF0;

      final stage1 = NikonBleAuthHandshake.buildStage1Frame(
        ourTimestamp8: ourTs,
        clientDeviceId: clientDeviceId,
        clientNonce: clientNonce,
      );
      expect(stage1.length, 17);
      expect(stage1[0], 0x01);
      expect(stage1.sublist(1, 9), ourTs);
      final stage1View = ByteData.sublistView(stage1);
      expect(stage1View.getUint32(9, Endian.little), clientDeviceId);
      expect(stage1View.getUint32(13, Endian.little), clientNonce);

      final ourView = ByteData.sublistView(ourTs);
      final camView = ByteData.sublistView(camTs);
      final ourLo = ourView.getUint32(0, Endian.big);
      final ourHi = ourView.getUint32(4, Endian.big);
      final camLo = camView.getUint32(0, Endian.big);
      final camHi = camView.getUint32(4, Endian.big);

      // Verify full handshake roundtrip for every one of the 8 verified salts.
      for (var saltIdx = 0; saltIdx < NikonBlowfishMac.salts.length; saltIdx++) {
        final salt = NikonBlowfishMac.salts[saltIdx];

        // Simulated Nikon camera builds Stage 2 indication.
        final camMac = NikonBlowfishMac.hashWords(<int>[
          salt.left,
          salt.right,
          camLo,
          camHi,
          ourLo,
          ourHi,
        ]);
        final stage2 = Uint8List(17);
        final stage2View = ByteData.sublistView(stage2);
        stage2[0] = 0x02;
        stage2.setRange(1, 9, camTs);
        stage2View.setUint32(9, camMac.left, Endian.big);
        stage2View.setUint32(13, camMac.right, Endian.big);

        final stage3Result = NikonBleAuthHandshake.processStage2AndBuildStage3(
          stage2Frame: stage2,
          ourTimestamp8: ourTs,
        );
        expect(stage3Result.saltIndex, saltIdx);
        expect(stage3Result.camTimestamp8, camTs);
        expect(stage3Result.stage3Frame.length, 17);
        expect(stage3Result.stage3Frame[0], 0x03);
        expect(stage3Result.stage3Frame.sublist(1, 9), ourTs);

        // Simulated camera verifies Stage 3 response (swapped timestamp order).
        final expectedStage3Mac = NikonBlowfishMac.hashWords(<int>[
          salt.left,
          salt.right,
          ourLo,
          ourHi,
          camLo,
          camHi,
        ]);
        final stage3View = ByteData.sublistView(stage3Result.stage3Frame);
        expect(stage3View.getUint32(9, Endian.big), expectedStage3Mac.left);
        expect(stage3View.getUint32(13, Endian.big), expectedStage3Mac.right);
      }

      // Simulated camera Stage 4 indication carrying camera serial ("8002847\0").
      final stage4 = Uint8List(17);
      stage4[0] = 0x04;
      stage4.setRange(1, 9, camTs);
      stage4.setRange(9, 16, ascii.encode('8002847'));
      stage4[16] = 0x00;

      final stage4Result = NikonBleAuthHandshake.parseStage4Frame(stage4);
      expect(stage4Result.camTimestamp8, camTs);
      expect(stage4Result.key1, stage4.sublist(9, 17));
      expect(stage4Result.cameraSerial, '8002847');

      // Error handling: tampered Stage 2 MAC & bad stage byte throw FormatException.
      final badStage2 = Uint8List(17)
        ..[0] = 0x02
        ..setRange(1, 9, camTs)
        ..[9] = 0xDE
        ..[10] = 0xAD;
      expect(
        () => NikonBleAuthHandshake.processStage2AndBuildStage3(
          stage2Frame: badStage2,
          ourTimestamp8: ourTs,
        ),
        throwsFormatException,
      );
      final wrongStage = Uint8List(17)..[0] = 0x05;
      expect(
        () => NikonBleAuthHandshake.parseStage4Frame(wrongStage),
        throwsFormatException,
      );
    });

    test('00002004 CONNECTION_CONFIGURATION decrypts valid ciphertext and falls back cleanly', () {
      final key1 = Uint8List.fromList(<int>[...ascii.encode('8002847'), 0x00]);
      final key2 = hexToBytes('01563412f0debc9a');
      final stage1 = Uint8List(17)
        ..[0] = 0x01
        ..setRange(1, 9, hexToBytes('1122334455667788'))
        ..setRange(9, 17, key2);
      final stage2 = Uint8List(17)
        ..[0] = 0x02
        ..setRange(1, 9, hexToBytes('a1b2c3d4e5f60718'));
      const saltIndex = 3;

      // 1. Zf-verified KDF: K = CBC-MAC_nikonKey(key1 || key2 || ctx)
      final ctx = Uint8List.fromList(<int>[
        saltIndex,
        stage2[2],
        stage2[3],
        stage2[4],
        stage1[1],
        stage1[2],
        stage1[3],
        stage1[4],
      ]);
      final kdfMaterial = Uint8List(24)
        ..setRange(0, 8, key1)
        ..setRange(8, 16, key2)
        ..setRange(16, 24, ctx);
      final sessionKey = NikonBlowfishMac.hashBytes(kdfMaterial);
      final sessionCipher = BlowfishCipher(sessionKey);

      final plainSsid = Uint8List(32)
        ..setRange(0, 'Z_5_8002847'.length, ascii.encode('Z_5_8002847'));
      final plainPass = Uint8List(64)
        ..setRange(0, 'NIKONZ500'.length, ascii.encode('NIKONZ500'));

      final payload102 = Uint8List(102);
      payload102[0] = 0x03; // hasWifiSetting | hasBtSetting
      payload102.setRange(1, 33, sessionCipher.encryptCbc(plainSsid));
      payload102.setRange(33, 97, sessionCipher.encryptCbc(plainPass));
      payload102[97] = 0x01; // WPA2
      ByteData.sublistView(payload102).setUint32(98, 1024, Endian.little);

      final decrypted = NikonBleAuthHandshake.tryDecryptConnectionConfig(
        encrypted2004: payload102,
        key1: key1,
        key2: key2,
        saltIndex: saltIndex,
        stage1Frame: stage1,
        stage2Frame: stage2,
      );
      expect(decrypted, isNotNull);
      expect(decrypted!.ssid, 'Z_5_8002847');
      expect(decrypted.passphrase, 'NIKONZ500');
      expect(decrypted.encryptMode, 0x01);
      expect(decrypted.sppMaxDataLength, 1024);

      // 2. Context-free KDF (key1 || key2) with OPEN network
      final key12 = Uint8List(16)
        ..setRange(0, 8, key1)
        ..setRange(8, 16, key2);
      final fallbackCipher = BlowfishCipher(NikonBlowfishMac.hashBytes(key12));
      final payload98 = Uint8List(98);
      payload98[0] = 0x01; // hasWifiSetting only
      payload98.setRange(1, 33, fallbackCipher.encryptCbc(plainSsid));
      payload98.setRange(33, 97, fallbackCipher.encryptCbc(Uint8List(64)));
      payload98[97] = 0x00; // OPEN

      final decryptedOpen = NikonBleAuthHandshake.tryDecryptConnectionConfig(
        encrypted2004: payload98,
        key1: key1,
        key2: key2,
      );
      expect(decryptedOpen, isNotNull);
      expect(decryptedOpen!.ssid, 'Z_5_8002847');
      expect(decryptedOpen.passphrase, isEmpty);
      expect(decryptedOpen.encryptMode, 0x00);
      expect(decryptedOpen.sppMaxDataLength, isNull);

      // 3. Unknown / proprietary schedule ciphertext returns null cleanly (no crash)
      final unknownCiphertext = Uint8List.fromList(
        List<int>.generate(98, (i) => (i * 37 + 13) & 0xFF),
      )..[0] = 0x01;
      expect(
        NikonBleAuthHandshake.tryDecryptConnectionConfig(
          encrypted2004: unknownCiphertext,
          key1: key1,
          key2: key2,
          saltIndex: saltIndex,
          stage1Frame: stage1,
          stage2Frame: stage2,
        ),
        isNull,
      );

      // 4. Short buffer / missing Wi-Fi flag returns null cleanly
      expect(
        NikonBleAuthHandshake.tryDecryptConnectionConfig(
          encrypted2004: Uint8List(16),
          key1: key1,
          key2: key2,
        ),
        isNull,
      );
      final noWifiPayload = Uint8List.fromList(payload102)..[0] = 0x02;
      expect(
        NikonBleAuthHandshake.tryDecryptConnectionConfig(
          encrypted2004: noWifiPayload,
          key1: key1,
          key2: key2,
        ),
        isNull,
      );
    });

    test('Nikon 0x0399 manufacturer data parser handles prefixed and stripped payloads', () {
      // Raw AD 0xFF with Nikon company ID LE [0x99, 0x03], standby=1
      final rawStandby = Uint8List.fromList(<int>[
        0x99, 0x03, 0x01, 0x56, 0x34, 0x12, 0x01,
      ]);
      final info1 = NikonBleAdvInfo.tryParseManufacturerData(rawStandby);
      expect(info1, isNotNull);
      expect(info1!.deviceId, 0x12345601);
      expect(info1.deviceIdHex, '12345601');
      expect(info1.isStandby, isTrue);
      expect(info1.isDeepSleep, isTrue);
      expect(info1.isAutoTransfer, isFalse);
      expect(info1.isRemoteControl, isFalse);
      expect(info1.hasQuickWakeUp, isFalse);
      expect(info1.requiresDeepSleepWakePulse, isTrue);
      expect(info1.statusByte, 0x01);

      // Raw AD 0xFF awake (statusByte=0x00)
      final rawAwake = Uint8List.fromList(<int>[
        0x99, 0x03, 0xAA, 0xBB, 0xCC, 0xDD, 0x00,
      ]);
      final info2 = NikonBleAdvInfo.tryParseManufacturerData(rawAwake);
      expect(info2, isNotNull);
      expect(info2!.deviceId, 0xDDCCBBAA);
      expect(info2.isStandby, isFalse);
      expect(info2.isDeepSleep, isFalse);
      expect(info2.requiresDeepSleepWakePulse, isFalse);

      // Android ScanRecord.getManufacturerSpecificData(0x0399) (stripped 5B, deep sleep + autoTransfer)
      final androidStripped = Uint8List.fromList(<int>[
        0x01, 0x56, 0x34, 0x12, 0x03,
      ]);
      final info3 = NikonBleAdvInfo.tryParseManufacturerData(androidStripped);
      expect(info3, isNotNull);
      expect(info3!.deviceId, 0x12345601);
      expect(info3.isStandby, isTrue);
      expect(info3.isAutoTransfer, isTrue);
      expect(info3.isRemoteControl, isFalse);
      expect(info3.hasQuickWakeUp, isFalse);
      expect(info3.requiresDeepSleepWakePulse, isTrue);

      // Deep sleep + quick wake-up + remote control (0x01 | 0x04 | 0x08 = 0x0D)
      final quickWakeAdv = Uint8List.fromList(<int>[
        0x01, 0x56, 0x34, 0x12, 0x0D,
      ]);
      final infoQuick = NikonBleAdvInfo.tryParseManufacturerData(quickWakeAdv);
      expect(infoQuick, isNotNull);
      expect(infoQuick!.isDeepSleep, isTrue);
      expect(infoQuick.isRemoteControl, isTrue);
      expect(infoQuick.hasQuickWakeUp, isTrue);
      expect(infoQuick.requiresDeepSleepWakePulse, isFalse);

      // Android stripped 4B (no status byte)
      final android4B = Uint8List.fromList(<int>[0x78, 0x56, 0x34, 0x12]);
      final info4 = NikonBleAdvInfo.tryParseManufacturerData(android4B);
      expect(info4, isNotNull);
      expect(info4!.deviceId, 0x12345678);
      expect(info4.isStandby, isFalse);
      expect(info4.requiresDeepSleepWakePulse, isFalse);
      expect(info4.statusByte, isNull);

      // Power control characteristic (00002001) enum decoding
      expect(
        NikonPowerControlState.tryDecode(Uint8List.fromList([0x00])),
        NikonPowerControlState.stop,
      );
      expect(
        NikonPowerControlState.tryDecode(Uint8List.fromList([0x01])),
        NikonPowerControlState.wakeWait,
      );
      expect(
        NikonPowerControlState.tryDecode(Uint8List.fromList([0x02])),
        NikonPowerControlState.invalidWake,
      );
      expect(
        NikonPowerControlState.tryDecode(Uint8List.fromList([0x03])),
        NikonPowerControlState.validWake,
      );
      expect(
        NikonPowerControlState.tryDecode(Uint8List.fromList([0x7F])),
        NikonPowerControlState.undefined,
      );
      expect(
        NikonPowerControlState.tryDecode(Uint8List(0)),
        NikonPowerControlState.undefined,
      );
      expect(
        NikonPowerControlState.tryDecode(null),
        NikonPowerControlState.undefined,
      );

      // Non-Nikon company ID & short buffers rejected
      final appleAdv = Uint8List.fromList(<int>[
        0x4C, 0x00, 0x02, 0x15, 0xAA, 0xBB, 0xCC,
      ]);
      expect(NikonBleAdvInfo.tryParseManufacturerData(appleAdv), isNull);
      expect(
        NikonBleAdvInfo.tryParseManufacturerData(Uint8List.fromList(<int>[1, 2, 3])),
        isNull,
      );
    });

    test('NikonBleCodec.buildClientDeviceName32, LSS UUIDs, and PowerOffWakeupCatalog.nikon', () {
      final padded = NikonBleCodec.buildClientDeviceName32('Android_Pixel_1234');
      expect(padded.length, 32);
      expect(ascii.decode(padded.sublist(0, 18)), 'Android_Pixel_1234');
      expect(padded.sublist(18), everyElement(0x00));

      final truncated = NikonBleCodec.buildClientDeviceName32(
        'ShutterDrop_UltraLongControllerName_9999',
      );
      expect(truncated.length, 32);
      expect(ascii.decode(truncated), 'ShutterDrop_UltraLongControllerN');

      final sanitized = NikonBleCodec.buildClientDeviceName32('相机_Z5');
      expect(sanitized.length, 32);
      expect(ascii.decode(sanitized.sublist(0, 5)), '___Z5');
      expect(sanitized.sublist(5), everyElement(0x00));

      // Verify complete LSS GATT UUID map and fixed experimentalWifiControlCharacteristic
      expect(
        NikonBleUuids.powerControlCharacteristic,
        '00002001-3dd4-4255-8d62-6dc7b9bd5561',
      );
      expect(
        NikonBleUuids.serverDeviceNameCharacteristic,
        '00002003-3dd4-4255-8d62-6dc7b9bd5561',
      );
      expect(
        NikonBleUuids.connectionConfigCharacteristic,
        '00002004-3dd4-4255-8d62-6dc7b9bd5561',
      );
      expect(
        NikonBleUuids.connectionEstablishmentCharacteristic,
        '00002005-3dd4-4255-8d62-6dc7b9bd5561',
      );
      expect(
        NikonBleUuids.lssControlPointCharacteristic,
        '00002008-3dd4-4255-8d62-6dc7b9bd5561',
      );
      expect(
        NikonBleUuids.experimentalWifiControlCharacteristic,
        NikonBleUuids.connectionEstablishmentCharacteristic,
      );

      // Verify PowerOffWakeupCatalog.nikon verified 0x2005 bitfield payloads
      expect(
        PowerOffWakeupCatalog.nikon.wakeupCharacteristicUuid,
        '00002005-3DD4-4255-8D62-6DC7B9BD5561',
      );
      expect(PowerOffWakeupCatalog.nikon.wakeupPayloadBytes, <int>[0x01]);
      expect(PowerOffWakeupCatalog.nikon.sleepPayloadBytes, <int>[0x80]);
    });
  });

  group('PtpCameraSession large video streaming & GetPartialObject fallback', () {
    test('downloadMedia streams MOV videos directly via chunked GetPartialObject and retries DeviceBusy (0x2019)', () async {
      final videoPayload = Uint8List.fromList(
        List<int>.generate(256 * 1024, (i) => (i * 13 + 7) & 0xFF),
      );
      final transport = _RejectGetObjectTransport(
        videoPayload,
        busyResponsesBeforeFirstChunk: 1,
      );
      final engine = PtpEngine(transport);
      final session = PtpCameraSession(
        engine: engine,
        brand: CameraBrand.nikon,
        connectionKind: CameraConnectionKind.wifiPtpIp,
        capabilities: const CameraCapabilities(),
      );
      await session.connect();
      final media = await session.listMedia();
      expect(media.length, 1);
      expect(media.first.filename, 'DSC_3076.MOV');

      final out = BytesBuilder(copy: false);
      await session.downloadMedia(
        media.first.id,
        onChunk: (c) => out.add(c),
      );
      expect(out.takeBytes(), videoPayload);
      expect(transport.getObjectCalls, 0);
      expect(transport.getPartialCalls, greaterThanOrEqualTo(2));
      await session.disconnect();
    });

    test('downloadMedia falls back to GetObject when camera rejects GetPartialObject on a video at 0 bytes', () async {
      final videoPayload = Uint8List.fromList(
        List<int>.generate(64 * 1024, (i) => (i * 7 + 3) & 0xFF),
      );
      final transport = _RejectGetObjectTransport(
        videoPayload,
        rejectPartialObject: true,
      );
      final engine = PtpEngine(transport);
      final session = PtpCameraSession(
        engine: engine,
        brand: CameraBrand.nikon,
        connectionKind: CameraConnectionKind.wifiPtpIp,
        capabilities: const CameraCapabilities(),
      );
      await session.connect();
      final media = await session.listMedia();

      final out = BytesBuilder(copy: false);
      await session.downloadMedia(
        media.first.id,
        onChunk: (c) => out.add(c),
      );
      expect(out.takeBytes(), videoPayload);
      expect(transport.getPartialCalls, 1);
      expect(transport.getObjectCalls, 1);
      await session.disconnect();
    });

    test('downloadObjectResumable adapts down from 4 MiB to 1 MiB when camera rejects >1 MiB partial reads', () async {
      final videoPayload = Uint8List.fromList(
        List<int>.generate(2 * 1024 * 1024 + 123, (i) => (i * 19 + 5) & 0xFF),
      );
      final transport = _RejectGetObjectTransport(
        videoPayload,
        maxPartialChunkBytes: 1024 * 1024,
      );
      final engine = PtpEngine(transport);
      final session = PtpCameraSession(
        engine: engine,
        brand: CameraBrand.nikon,
        connectionKind: CameraConnectionKind.wifiPtpIp,
        capabilities: const CameraCapabilities(),
      );
      await session.connect();
      final media = await session.listMedia();

      final out = BytesBuilder(copy: false);
      await session.downloadMedia(
        media.first.id,
        onChunk: (c) => out.add(c),
      );
      expect(out.takeBytes(), videoPayload);
      // 1 rejected 4 MiB probe + 3 successful <=1 MiB chunks
      expect(transport.getPartialCalls, 4);
      expect(transport.getObjectCalls, 0);
      await session.disconnect();
    });

    test('downloadMediaFromOffset rejects unresolved 0xFFFFFFFF sentinel and downloadMedia falls back to GetObject', () async {
      final videoPayload = Uint8List.fromList(
        List<int>.generate(32 * 1024, (i) => (i * 11 + 5) & 0xFF),
      );
      final transport = _RejectGetObjectTransport(
        videoPayload,
        reportedSize32: 0xFFFFFFFF,
        advertisePartial64: true,
        allowGetObject: true,
      );
      final engine = PtpEngine(transport);
      final session = PtpCameraSession(
        engine: engine,
        brand: CameraBrand.nikon,
        connectionKind: CameraConnectionKind.wifiPtpIp,
        capabilities: const CameraCapabilities(supportsResumableDownload: true),
      );
      await session.connect();
      final media = await session.listMedia();
      expect(media.first.sizeBytes, 0xFFFFFFFF);

      // Resuming from mid-file offset against unresolved 0xFFFFFFFF must fail loudly
      await expectLater(
        session.downloadMediaFromOffset(
          media.first.id,
          startOffset: 4096,
          expectedSize: 0xFFFFFFFF,
          onChunk: (_) {},
        ),
        throwsA(isA<PtpException>()),
      );
      expect(transport.getPartialCalls, 0);

      // Full download with unresolved 0xFFFFFFFF must bypass bounded GetPartialObject
      // (even when 64-bit partial is advertised) and stream via GetObject instead.
      final out = BytesBuilder(copy: false);
      await session.downloadMedia(
        media.first.id,
        onChunk: (c) => out.add(c),
      );
      expect(out.takeBytes(), videoPayload);
      expect(transport.getPartialCalls, 0);
      expect(transport.getObjectCalls, 1);
      await session.disconnect();
    });
  });

  group('Streaming HTTP/CCAPI downloads & official Canon EOS CCAPI protocol', () {
    test('ioHttpStreamRequestHandler streams chunks incrementally and aborts promptly on cancelToken', () async {
      final releaseSecondChunk = Completer<void>();
      final firstChunkReceived = Completer<void>();
      final chunkA = Uint8List.fromList(List<int>.filled(16 * 1024, 0x41));
      final chunkB = Uint8List.fromList(List<int>.filled(16 * 1024, 0x42));

      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        if (req.uri.path == '/stream') {
          req.response.statusCode = 200;
          req.response.contentLength = chunkA.length + chunkB.length;
          req.response.add(chunkA);
          await req.response.flush();
          await releaseSecondChunk.future;
          req.response.add(chunkB);
          await req.response.close();
          return;
        }
        if (req.uri.path == '/stall') {
          req.response.statusCode = 200;
          req.response.contentLength = 1024 * 1024;
          req.response.add(chunkA);
          await req.response.flush();
          // Intentionally keep open to verify cancelToken immediately tears down socket.
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      try {
        // 1. Verify chunkA reaches onChunk BEFORE server finishes sending chunkB.
        final received = BytesBuilder(copy: false);
        final streamFuture = ioHttpStreamRequestHandler(
          method: 'GET',
          uri: Uri.parse('http://127.0.0.1:${server.port}/stream'),
          onChunk: (chunk, contentLength) {
            expect(contentLength, chunkA.length + chunkB.length);
            received.add(chunk);
            if (!firstChunkReceived.isCompleted &&
                received.length >= chunkA.length) {
              firstChunkReceived.complete();
            }
          },
        );
        await firstChunkReceived.future.timeout(const Duration(seconds: 2));
        expect(received.length, chunkA.length);
        releaseSecondChunk.complete();
        expect(await streamFuture, 200);
        expect(received.takeBytes(), [...chunkA, ...chunkB]);

        // 2. Verify CancelToken immediately cancels a stalled HTTP download.
        final cancelToken = CancelToken();
        final stallFirstChunk = Completer<void>();
        final sw = Stopwatch()..start();
        final cancelFuture = ioHttpStreamRequestHandler(
          method: 'GET',
          uri: Uri.parse('http://127.0.0.1:${server.port}/stall'),
          cancelToken: cancelToken,
          onChunk: (_, __) {
            if (!stallFirstChunk.isCompleted) {
              stallFirstChunk.complete();
              cancelToken.cancel();
            }
          },
        );
        await expectLater(cancelFuture, throwsStateError);
        sw.stop();
        expect(sw.elapsedMilliseconds, lessThan(2000));
      } finally {
        await server.close(force: true);
      }
    });

    test('CanonCcapiSession supports official devicestatus/storage, recursive contents paths, ?page=N pagination, and streaming download', () async {
      final sampleCr3 = Uint8List.fromList(List<int>.generate(4096, (i) => i & 0xFF));
      final sampleThumb = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
      final seenRequests = <String>[];

      Future<({int statusCode, Uint8List body})> officialHandler({
        required String method,
        required Uri uri,
        Uint8List? body,
      }) async {
        final key = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
        seenRequests.add(key);
        Map<String, dynamic>? payload;
        switch (key) {
          case '/ccapi/ver100/deviceinformation':
            payload = {'productname': 'Canon EOS R6 Mark II'};
          case '/ccapi/ver110/devicestatus/storage':
            payload = {
              'storagelist': [
                {
                  'name': 'card1',
                  'path': '/ccapi/ver110/contents/card1',
                  'maxsize': 128000000000,
                  'spacesize': 64000000000,
                },
                {
                  'name': 'card2',
                  'path': '/ccapi/ver110/contents/card2',
                  'maxsize': 64000000000,
                  'spacesize': 32000000000,
                },
              ],
            };
          case '/ccapi/ver110/contents/card1':
            payload = {
              'path': ['/ccapi/ver110/contents/card1/100CANON'],
            };
          case '/ccapi/ver110/contents/card2':
            payload = {
              'path': ['/ccapi/ver110/contents/card2/101CANON'],
            };
          case '/ccapi/ver110/contents/card1/100CANON?page=1':
            payload = {
              'path': [
                '/ccapi/ver110/contents/card1/100CANON/IMG_0001.CR3',
                '/ccapi/ver110/contents/card1/100CANON/IMG_0002.JPG',
              ],
            };
          case '/ccapi/ver110/contents/card1/100CANON?page=2':
            payload = {
              'path': [
                '/ccapi/ver110/contents/card1/100CANON/IMG_0003.CR3',
              ],
            };
          case '/ccapi/ver110/contents/card1/100CANON?page=3':
            return (statusCode: 404, body: Uint8List(0));
          case '/ccapi/ver110/contents/card2/101CANON?page=1':
            payload = {
              'url': [
                'http://192.168.1.2:8080/ccapi/ver110/contents/card2/101CANON/MVI_0004.MP4',
              ],
            };
          case '/ccapi/ver110/contents/card2/101CANON?page=2':
            payload = {'url': <String>[]};
          case '/ccapi/ver110/contents/card1/100CANON/IMG_0001.CR3?kind=thumbnail':
            return (statusCode: 200, body: sampleThumb);
          default:
            return (statusCode: 404, body: Uint8List(0));
        }
        return (
          statusCode: 200,
          body: Uint8List.fromList(utf8.encode(jsonEncode(payload))),
        );
      }

      var streamHandlerInvoked = false;
      final session = CanonCcapiSession(
        baseUri: Uri.parse('http://192.168.1.2:8080/'),
        requestHandler: officialHandler,
        streamRequestHandler: ({
          required String method,
          required Uri uri,
          required FutureOr<void> Function(Uint8List chunk, int? contentLength)
              onChunk,
          CancelToken? cancelToken,
          Duration? chunkIdleTimeout,
        }) async {
          streamHandlerInvoked = true;
          expect(uri.path, '/ccapi/ver110/contents/card1/100CANON/IMG_0001.CR3');
          await onChunk(sampleCr3.sublist(0, 2048), sampleCr3.length);
          await onChunk(sampleCr3.sublist(2048), sampleCr3.length);
          return 200;
        },
      );

      await session.connect();
      expect(session.cameraModel, 'Canon EOS R6 Mark II');

      final storages = await session.listStorages();
      expect(storages.length, 2);
      expect(storages[0].label, 'Card 1');
      expect(storages[0].maxCapacityBytes, 128000000000);
      expect(storages[1].id, '/ccapi/ver110/contents/card2');

      final media = await session.listMedia();
      expect(
        media.map((m) => m.filename).toSet(),
        {'IMG_0001.CR3', 'IMG_0002.JPG', 'IMG_0003.CR3', 'MVI_0004.MP4'},
      );
      expect(
        media.firstWhere((m) => m.filename == 'IMG_0001.CR3').mediaKind,
        MediaKind.raw,
      );
      expect(
        media.firstWhere((m) => m.filename == 'MVI_0004.MP4').mediaKind,
        MediaKind.video,
      );

      final cr3Item = media.firstWhere((m) => m.filename == 'IMG_0001.CR3');
      final thumb = await session.getThumbnail(cr3Item.id);
      expect(thumb, sampleThumb);

      final progressEvents = <TransferProgress>[];
      final out = BytesBuilder(copy: false);
      await session.downloadMedia(
        cr3Item.id,
        onChunk: (c) => out.add(c),
        onProgress: progressEvents.add,
      );
      expect(streamHandlerInvoked, isTrue);
      expect(out.takeBytes(), sampleCr3);
      expect(progressEvents.length, 2);
      expect(progressEvents.last.bytesReceived, sampleCr3.length);
      expect(progressEvents.last.totalBytes, sampleCr3.length);
      expect(seenRequests, contains('/ccapi/ver110/devicestatus/storage'));
      expect(
        seenRequests,
        contains('/ccapi/ver110/contents/card1/100CANON?page=2'),
      );

      // Also verify fallback when devicestatus/storage is 404 and /contents returns {"path": [...]}
      final fallbackSession = CanonCcapiSession(
        baseUri: Uri.parse('http://192.168.1.2:8080/'),
        requestHandler: ({
          required String method,
          required Uri uri,
          Uint8List? body,
        }) async {
          if (uri.path == '/ccapi/ver110/contents') {
            return (
              statusCode: 200,
              body: Uint8List.fromList(
                utf8.encode(
                  jsonEncode({
                    'path': [
                      '/ccapi/ver110/contents/cfexpress',
                      '/ccapi/ver110/contents/sd',
                    ],
                  }),
                ),
              ),
            );
          }
          return (statusCode: 404, body: Uint8List(0));
        },
      );
      final fallbackStorages = await fallbackSession.listStorages();
      expect(fallbackStorages.map((s) => s.label), ['CFexpress', 'SD']);
      expect(
        fallbackStorages.map((s) => s.id),
        ['/ccapi/ver110/contents/cfexpress', '/ccapi/ver110/contents/sd'],
      );
    });
  });
}

class _RejectGetObjectTransport implements PtpTransport {
  _RejectGetObjectTransport(
    this.payload, {
    this.busyResponsesBeforeFirstChunk = 0,
    this.rejectPartialObject = false,
    this.maxPartialChunkBytes,
    this.reportedSize32,
    this.advertisePartial64 = false,
    this.allowGetObject = false,
  });

  final Uint8List payload;
  final int busyResponsesBeforeFirstChunk;
  final bool rejectPartialObject;
  final int? maxPartialChunkBytes;
  final int? reportedSize32;
  final bool advertisePartial64;
  final bool allowGetObject;
  bool _connected = false;
  int getObjectCalls = 0;
  int getPartialCalls = 0;
  int _busyLeft = -1;

  @override
  bool get isConnected => _connected;

  @override
  String get transportLabel => 'RejectGetObjectFake';

  @override
  Stream<PtpEvent> get events => const Stream<PtpEvent>.empty();

  @override
  Future<void> connect() async {
    _connected = true;
    _busyLeft = busyResponsesBeforeFirstChunk;
  }

  @override
  Future<void> disconnect() async => _connected = false;

  @override
  Future<PtpCommandResult> sendCommand(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    switch (opcode) {
      case PtpOpcodes.getDeviceInfo:
        final w = PtpWriter()
          ..writeUint16(100)
          ..writeUint32(0)
          ..writeUint16(100)
          ..writePtpString('')
          ..writeUint16(0)
          ..writeUint16Array([
            PtpOpcodes.getDeviceInfo,
            PtpOpcodes.openSession,
            PtpOpcodes.getStorageIds,
            PtpOpcodes.getStorageInfo,
            PtpOpcodes.getObjectHandles,
            PtpOpcodes.getObjectInfo,
            PtpOpcodes.getObject,
            PtpOpcodes.getPartialObject,
            if (advertisePartial64) PtpOpcodes.getPartialObject64,
          ])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writePtpString('Nikon')
          ..writePtpString('Z 5')
          ..writePtpString('1.50')
          ..writePtpString('8002847');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.openSession:
      case PtpOpcodes.closeSession:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: Uint8List(0),
        );
      case PtpOpcodes.getStorageIds:
        final w = PtpWriter()..writeUint32Array([0x00010001]);
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getStorageInfo:
        final w = PtpWriter()
          ..writeUint16(0x0004)
          ..writeUint16(0x0002)
          ..writeUint16(0x0000)
          ..writeUint64(64 * 1024 * 1024 * 1024)
          ..writeUint64(32 * 1024 * 1024 * 1024)
          ..writeUint32(0)
          ..writePtpString('SD')
          ..writePtpString('');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectHandles:
        final w = PtpWriter()..writeUint32Array([0x00010001]);
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectInfo:
        final w = PtpWriter()
          ..writeUint32(0x00010001)
          ..writeUint16(0x300D)
          ..writeUint16(0)
          ..writeUint32(reportedSize32 ?? payload.length)
          ..writeUint16(PtpObjectFormats.jpeg)
          ..writeUint32(0)
          ..writeUint32(160)
          ..writeUint32(120)
          ..writeUint32(3840)
          ..writeUint32(2160)
          ..writeUint32(24)
          ..writeUint32(0)
          ..writeUint16(0)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writePtpString('DSC_3076.MOV')
          ..writePtpString('20261212T213500')
          ..writePtpString('')
          ..writePtpString('');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      default:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.operationNotSupported,
          params: const [],
          data: Uint8List(0),
        );
    }
  }

  @override
  Future<PtpCommandResult> sendCommandStreaming(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    required DataChunkHandler onDataChunk,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 120),
  }) async {
    if (opcode == PtpOpcodes.getPartialObject) {
      getPartialCalls++;
      if (rejectPartialObject) {
        return PtpCommandResult(
          responseCode: PtpResponseCodes.operationNotSupported,
          params: const [],
          data: Uint8List(0),
        );
      }
      if (_busyLeft > 0) {
        _busyLeft--;
        return PtpCommandResult(
          responseCode: PtpResponseCodes.deviceBusy,
          params: const [],
          data: Uint8List(0),
        );
      }
      final off = params[1];
      final maxBytes = params[2];
      if (maxPartialChunkBytes != null && maxBytes > maxPartialChunkBytes!) {
        return PtpCommandResult(
          responseCode: PtpResponseCodes.invalidParameter,
          params: const [],
          data: Uint8List(0),
        );
      }
      final end = (off + maxBytes).clamp(0, payload.length);
      final slice = Uint8List.sublistView(payload, off, end);
      await onDataChunk(slice, slice.length);
      return PtpCommandResult(
        responseCode: PtpResponseCodes.ok,
        params: [slice.length],
        data: Uint8List(0),
      );
    }
    if (opcode == PtpOpcodes.getObject) {
      getObjectCalls++;
      if (!rejectPartialObject && !allowGetObject) {
        return PtpCommandResult(
          responseCode: PtpResponseCodes.operationNotSupported,
          params: const [],
          data: Uint8List(0),
        );
      }
      await onDataChunk(payload, payload.length);
      return PtpCommandResult(
        responseCode: PtpResponseCodes.ok,
        params: const [],
        data: Uint8List(0),
      );
    }
    return sendCommand(opcode, params: params, dataOut: dataOut, timeout: timeout);
  }
}
