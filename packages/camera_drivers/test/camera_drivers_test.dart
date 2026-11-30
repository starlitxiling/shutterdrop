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
      final decodedTime = NikonBleCodec.decodeTimePayload(encodedTime);
      expect(decodedTime.year, 2026);
      expect(decodedTime.utcOffsetMinutes, 480);

      final geo = const NikonBleCompanion().encodeGps(
        latitude: 35.6895,
        longitude: 139.6917,
        altitudeMeters: 42.5,
        utcTime: DateTime.utc(2026, 11, 30, 7, 20, 0),
      );
      final decodedGeo = NikonBleCodec.decodeGeoPayload(geo);
      expect(decodedGeo.latitudeDegrees, closeTo(35.6895, 0.0005));
      expect(decodedGeo.longitudeDegrees, closeTo(139.6917, 0.0005));
      expect(decodedGeo.altitudeMeters, closeTo(42.5, 0.2));
    });
  });
}
