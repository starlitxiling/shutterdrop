import 'dart:convert';
import 'dart:io';

import 'package:camera_core/camera_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/src/share/guest_drop_server.dart';

void main() {
  test('GuestDropServer serves H5 pickup gallery, original file download & tracks events',
      () async {
    final photoBytes = JpegFixtureGenerator.generateSceneJpeg(
      seed: 21,
      width: 120,
      height: 90,
    );
    final handle = await startPlatformGuestDropServer(
      photos: [
        GuestDropPhoto(
          id: 'p1',
          filename: 'X2D_PORTRAIT.png',
          mimeType: 'image/png',
          bytes: photoBytes,
          cameraModel: 'X2D 100C',
          exposureSummary: '55mm f/2.5 1/800s',
          filterName: 'Tokyo Neon 3D',
        ),
      ],
      photographerCard: const PhotographerCard(
        enabled: true,
        displayName: '测试摄影师',
        platform: '小红书',
        handle: '@shutter_demo',
      ),
      ttlMinutes: 10,
      advertisedIp: '127.0.0.1',
      preferredPort: 0,
    );

    final events = <GuestDropServerEvent>[];
    final sub = handle.events.listen(events.add);

    final client = HttpClient();
    try {
      // 1. Valid gallery HTML
      final req1 = await client.getUrl(Uri.parse(handle.shareUrl));
      final res1 = await req1.close();
      expect(res1.statusCode, 200);
      final html = await utf8.decodeStream(res1);
      expect(html, contains('X2D_PORTRAIT.png'));
      expect(html, contains('@shutter_demo'));

      // 2. Valid file download with ?dl=1
      final fileUrl = '${handle.shareUrl}/file/p1?dl=1';
      final req2 = await client.getUrl(Uri.parse(fileUrl));
      final res2 = await req2.close();
      expect(res2.statusCode, 200);
      final downloaded = await res2.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(downloaded, photoBytes);

      // 3. Invalid token rejects cleanly
      final badUrl = 'http://127.0.0.1:${handle.port}/drop/wrongtoken';
      final req3 = await client.getUrl(Uri.parse(badUrl));
      final res3 = await req3.close();
      expect(res3.statusCode, 404);
      await res3.drain<void>();

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(events.any((e) => e.type == GuestDropServerEventType.pageVisited), isTrue);
      expect(events.any((e) => e.type == GuestDropServerEventType.photoDownloaded), isTrue);
    } finally {
      client.close(force: true);
      await sub.cancel();
      await handle.close();
    }
  });
}
