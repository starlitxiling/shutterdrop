import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:nikon_ptp/io.dart';
import 'package:test/test.dart';

void main() {
  group('Nikon Z5 PTP/IP TCP Loopback E2E', () {
    late NikonZ5Dataset dataset;
    late NikonZ5PtpIpServer server;
    late PtpIpTransport transport;
    late PtpEngine engine;

    setUp(() async {
      dataset = NikonZ5Dataset(compactPayloads: true);
      server = NikonZ5PtpIpServer(
        dataset: dataset,
        chunkSize: 64 * 1024,
      );
      await server.start();
      transport = PtpIpTransport(
        host: '127.0.0.1',
        port: server.boundPort,
      );
      engine = PtpEngine(transport);
      await engine.connectAndOpenSession();
    });

    tearDown(() async {
      await engine.disconnectAndClose();
      await server.stop();
    });

    test('enumerates Nikon Z5 identity and both UHS-II SD card slots', () async {
      final info = engine.deviceInfo!;
      expect(info.manufacturer, 'Nikon Corporation');
      expect(info.model, 'Z 5');

      final storages = await engine.getStorages();
      expect(storages.length, 2);
      expect(storages[0].slotNumber, 1);
      expect(storages[1].slotNumber, 2);
    });

    test('lists newest-first media across all slots and per-slot', () async {
      final allItems = await engine.listMediaPage(limit: 50, newestFirst: true);
      expect(allItems.length, 14);
      expect(allItems.first.handle, greaterThan(allItems.last.handle));

      final slot2Items = await engine.listMediaPage(
        storageId: NikonConstants.z5Slot2StorageId,
        limit: 50,
      );
      expect(slot2Items.length, 4);
      expect(slot2Items.every((i) => i.slotNumber == 2), isTrue);
    });

    test('streams full NEF/JPG/MOV objects with SHA-256 byte integrity', () async {
      final items = await engine.listMediaPage(limit: 50);
      final target = items.firstWhere((i) => i.filename.endsWith('.NEF'));
      final expectedBytes = dataset.getObject(target.handle)!.payloadBytes;

      final progressEvents = <TransferProgress>[];
      final downloaded = await engine.downloadObjectBytes(
        target.handle,
        expectedSize: target.sizeBytes,
        onProgress: progressEvents.add,
      );

      expect(downloaded.length, expectedBytes.length);
      expect(
        sha256.convert(downloaded).toString(),
        sha256.convert(expectedBytes).toString(),
      );
      expect(progressEvents, isNotEmpty);
      expect(progressEvents.last.fraction, closeTo(1.0, 0.001));
    });

    test('fetches GetLargeThumb (0x90C4) and receives ObjectAdded events', () async {
      final items = await engine.listMediaPage(limit: 5);
      final largeThumb = await engine.getLargePreview(items.first.handle);
      expect(largeThumb.sublist(0, 2), [0xFF, 0xD8]);

      final eventFuture = engine.events.first;
      server.emitObjectAddedEvent(0x29190099);
      final ev = await eventFuture;
      expect(ev.eventCode, PtpEventCodes.objectAdded);
      expect(ev.firstParam, 0x29190099);
    });

    test('resumes download via GetPartialObject (0x101B) after mid-stream drop', () async {
      final items = await engine.listMediaPage(limit: 50);
      final target = items.firstWhere((i) => i.filename.endsWith('.MOV'));
      final expected = dataset.getObject(target.handle)!.payloadBytes;

      // Inject socket drop after 2 data chunks.
      server.dropConnectionAfterDataChunks = 2;
      final partialBuilder = BytesBuilder(copy: false);

      await expectLater(
        engine.downloadObject(
          target.handle,
          expectedSize: target.sizeBytes,
          onChunk: (chunk) => partialBuilder.add(chunk),
        ),
        throwsA(anything),
      );

      final bytesSoFar = partialBuilder.length;
      expect(bytesSoFar, greaterThan(0));
      expect(bytesSoFar, lessThan(expected.length));

      // Reconnect and resume from exact offset.
      await engine.disconnectAndClose();
      transport = PtpIpTransport(host: '127.0.0.1', port: server.boundPort);
      engine = PtpEngine(transport);
      await engine.connectAndOpenSession();

      await engine.downloadObjectResumable(
        target.handle,
        totalSize: expected.length,
        startOffset: bytesSoFar,
        chunkSize: 128 * 1024,
        onChunk: (chunk) => partialBuilder.add(chunk),
      );

      final combined = partialBuilder.takeBytes();
      expect(
        sha256.convert(combined).toString(),
        sha256.convert(expected).toString(),
      );
    });
  });

  group('Compatibility Fallbacks', () {
    test('falls back cleanly to GetObjectInfo and GetThumb when 0x9805/0x90C4 unsupported', () async {
      final dataset = NikonZ5Dataset(compactPayloads: true);
      final server = NikonZ5PtpIpServer(
        dataset: dataset,
        disablePropList: true,
        disableLargeThumb: true,
      );
      await server.start();
      final transport = PtpIpTransport(host: '127.0.0.1', port: server.boundPort);
      final engine = PtpEngine(transport);

      try {
        await engine.connectAndOpenSession();
        final items = await engine.listMediaPage(limit: 5);
        expect(items.length, 5);
        final preview = await engine.getLargePreview(items.first.handle);
        expect(preview.sublist(0, 2), [0xFF, 0xD8]);
      } finally {
        await engine.disconnectAndClose();
        await server.stop();
      }
    });
  });
}
