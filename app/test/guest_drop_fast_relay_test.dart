import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/src/share/cloud_drop_uploader_io.dart';
import 'package:shutterdrop_app/src/share/guest_drop_types.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';
import 'package:shutterdrop_app/src/state/filter_library_controller.dart';
import 'package:shutterdrop_app/src/state/guest_drop_controller.dart';

class _TinySession extends CameraSession {
  _TinySession({this.kind = CameraConnectionKind.simulator});

  final CameraConnectionKind kind;
  final List<CameraMediaItem> _items = <CameraMediaItem>[
    CameraMediaItem(
      id: 'm1',
      filename: 'DSC_0001.JPG',
      mediaKind: MediaKind.jpeg,
      formatTag: 'JPG',
      sizeBytes: 3 * 1024 * 1024,
      captureDate: DateTime(2026, 12, 8, 12, 0),
      storageId: 's1',
      storageLabel: 'Card 1',
      width: 6048,
      height: 4024,
    ),
  ];

  @override
  CameraBrand get brand => CameraBrand.nikon;

  @override
  String get cameraModel => 'Nikon Z 5';

  @override
  String get transportLabel => 'Simulator';

  @override
  CameraConnectionKind get connectionKind => kind;

  @override
  CameraCapabilities get capabilities => const CameraCapabilities();

  @override
  bool get isConnected => true;

  @override
  Stream<CameraSessionEvent> get events => const Stream<CameraSessionEvent>.empty();

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {}

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async =>
      Uint8List.fromList(List<int>.filled(4096, 0xAB));

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async =>
      Uint8List.fromList(List<int>.filled(1024, 0xAB));

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async =>
      _items;

  @override
  Future<List<CameraStorage>> listStorages() async => const [
        CameraStorage(
          id: 's1',
          label: 'Card 1',
          freeSpaceBytes: 1000000,
          maxCapacityBytes: 2000000,
        ),
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    resetPreferredCloudProviderCache();
  });

  test('defaultBuiltInCloudProviders prioritizes mainland-direct tmpfile_link + temp_sh ahead of overseas fallbacks', () {
    expect(
      defaultBuiltInCloudProviders.map((p) => p.name).toList(),
      ['tmpfile_link', 'temp_sh', 'tmpfiles', 'litterbox'],
    );
    expect(defaultBuiltInCloudProviders[0].isOverseasFallback, isFalse);
    expect(defaultBuiltInCloudProviders[1].isOverseasFallback, isFalse);
    expect(defaultBuiltInCloudProviders[2].isOverseasFallback, isTrue);
    expect(defaultBuiltInCloudProviders[3].isOverseasFallback, isTrue);
  });

  test('parseBuiltInProviderResponseUrl supports tmpfileLink, tmpfiles (/dl/ direct), tempSh, litterbox', () {
    expect(
      parseBuiltInProviderResponseUrl(
        BuiltInCloudProviderKind.tmpfileLink,
        jsonEncode({
          'fileName': 'a.jpg',
          'downloadLink': 'https://d.tmpfile.link/public/2026/a.jpg',
        }),
      ),
      'https://d.tmpfile.link/public/2026/a.jpg',
    );
    expect(
      parseBuiltInProviderResponseUrl(
        BuiltInCloudProviderKind.tmpfiles,
        jsonEncode({
          'status': 'success',
          'data': {'url': 'https://tmpfiles.org/abc/a.jpg'},
        }),
      ),
      'https://tmpfiles.org/dl/abc/a.jpg',
    );
    expect(
      parseBuiltInProviderResponseUrl(
        BuiltInCloudProviderKind.tempSh,
        'https://temp.sh/xyz/a.jpg\n',
      ),
      'https://temp.sh/xyz/a.jpg',
    );
    expect(
      parseBuiltInProviderResponseUrl(
        BuiltInCloudProviderKind.litterbox,
        'https://litter.catbox.moe/abc.jpg\n',
      ),
      'https://litter.catbox.moe/abc.jpg',
    );
  });

  test('stall-based hedge skips backup when primary is fast, and fires backup immediately when primary stalls', () async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    try {
      var primaryHits = 0;
      var hedgeHits = 0;
      var stallPrimary = false;

      final primaryServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(primaryServer.close);
      primaryServer.listen((req) async {
        final hit = ++primaryHits;
        await req.drain<void>();
        if (stallPrimary) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
        try {
          req.response.statusCode = 200;
          req.response.write(jsonEncode({
            'downloadLink': 'http://127.0.0.1:${primaryServer.port}/dl/$hit.jpg',
          }));
          await req.response.close();
        } catch (_) {}
      });

      final hedgeServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(hedgeServer.close);
      hedgeServer.listen((req) async {
        final hit = ++hedgeHits;
        await req.drain<void>();
        req.response.statusCode = 200;
        req.response.write('http://127.0.0.1:${hedgeServer.port}/h/$hit.jpg\n');
        await req.response.close();
      });

      final providers = [
        BuiltInCloudProvider(
          name: 'tmpfile_link',
          uploadUrl: 'http://127.0.0.1:${primaryServer.port}/upload',
          kind: BuiltInCloudProviderKind.tmpfileLink,
        ),
        BuiltInCloudProvider(
          name: 'temp_sh',
          uploadUrl: 'http://127.0.0.1:${hedgeServer.port}/upload',
          kind: BuiltInCloudProviderKind.tempSh,
        ),
      ];
      final photo = GuestDropPhoto(
        id: 'p1',
        filename: 'IMG_01.JPG',
        mimeType: 'image/jpeg',
        bytes: Uint8List.fromList(List<int>.filled(2048, 7)),
      );

      // Case 1: Primary is fast -> hedge is NEVER hit!
      final fastRes = await uploadViaBuiltInProviders(
        [photo],
        providers: providers,
        proxyLoader: () async => null,
        raceTopProviders: true,
        connectHedgeDelay: const Duration(milliseconds: 250),
        responseHedgeDelay: const Duration(milliseconds: 250),
        smallPhotoHedgeDelay: const Duration(milliseconds: 300),
      );
      expect(fastRes.providerName, 'tmpfile_link');
      expect(primaryHits, 1);
      expect(hedgeHits, 0);

      // Case 2: Reset sticky cache & stall primary -> hedge triggers and wins!
      resetPreferredCloudProviderCache();
      stallPrimary = true;
      final hedgedRes = await uploadViaBuiltInProviders(
        [photo],
        providers: providers,
        proxyLoader: () async => null,
        raceTopProviders: true,
        connectHedgeDelay: const Duration(milliseconds: 60),
        responseHedgeDelay: const Duration(milliseconds: 60),
        smallPhotoHedgeDelay: const Duration(milliseconds: 80),
      );
      expect(hedgedRes.providerName, 'temp_sh');
      expect(hedgeHits, 1);
    } finally {
      HttpOverrides.global = prevOverrides;
    }
  });

  test('raceTopProviders picks fastest healthy relay, uploads batch concurrently, and caches winner', () async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    try {
      var slowHits = 0;
      final slowServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(slowServer.close);
      slowServer.listen((req) async {
        slowHits++;
        await req.drain<void>();
        await Future<void>.delayed(const Duration(milliseconds: 350));
        req.response.statusCode = 500;
        await req.response.close();
      });

      var fastHits = 0;
      var inFlight = 0;
      var maxConcurrent = 0;
      final fastServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(fastServer.close);
      fastServer.listen((req) async {
        final hit = ++fastHits;
        inFlight++;
        if (inFlight > maxConcurrent) maxConcurrent = inFlight;
        await req.drain<void>();
        await Future<void>.delayed(const Duration(milliseconds: 40));
        inFlight--;
        req.response.statusCode = 200;
        req.response.write(jsonEncode({
          'downloadLink': 'http://127.0.0.1:${fastServer.port}/dl/$hit.jpg',
        }));
        await req.response.close();
      });

      final providers = [
        BuiltInCloudProvider(
          name: 'slow_broken',
          uploadUrl: 'http://127.0.0.1:${slowServer.port}/upload',
          kind: BuiltInCloudProviderKind.tmpfiles,
        ),
        BuiltInCloudProvider(
          name: 'fast_r2',
          uploadUrl: 'http://127.0.0.1:${fastServer.port}/upload',
          kind: BuiltInCloudProviderKind.tmpfileLink,
        ),
      ];

      final photos = List<GuestDropPhoto>.generate(
        4,
        (i) => GuestDropPhoto(
          id: 'p${i + 1}',
          filename: 'IMG_$i.JPG',
          mimeType: 'image/jpeg',
          bytes: Uint8List.fromList(List<int>.filled(4096, i + 1)),
        ),
      );

      final progressEvents = <CloudDropUploadProgress>[];
      final res1 = await uploadViaBuiltInProviders(
        photos,
        providers: providers,
        proxyLoader: () async => null,
        raceTopProviders: true,
        connectHedgeDelay: const Duration(milliseconds: 40),
        responseHedgeDelay: const Duration(milliseconds: 40),
        smallPhotoHedgeDelay: const Duration(milliseconds: 50),
        onProgress: progressEvents.add,
      );

      expect(res1.photoLinks.length, 4);
      expect(fastHits, 4);
      expect(maxConcurrent, greaterThanOrEqualTo(2));
      expect(progressEvents, isNotEmpty);
      expect(progressEvents.last.completedPhotos, 4);

      // Second drop uses sticky cached winner directly without hitting slowServer again.
      final slowHitsBeforeSecond = slowHits;
      final res2 = await uploadViaBuiltInProviders(
        [photos.first],
        providers: providers,
        proxyLoader: () async => null,
        raceTopProviders: true,
      );
      expect(res2.photoLinks.length, 1);
      expect(slowHits, slowHitsBeforeSecond);
    } finally {
      HttpOverrides.global = prevOverrides;
    }
  });

  test('CloudDropCancelToken immediately aborts in-flight upload with cancelled reason', () async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    try {
      final stalledServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(stalledServer.close);
      stalledServer.listen((req) async {
        await req.drain<void>();
        await Future<void>.delayed(const Duration(seconds: 10));
        try {
          req.response.statusCode = 200;
          await req.response.close();
        } catch (_) {}
      });

      final token = CloudDropCancelToken();
      Timer(const Duration(milliseconds: 60), token.cancel);

      await expectLater(
        uploadViaBuiltInProviders(
          [
            GuestDropPhoto(
              id: 'p1',
              filename: 'A.JPG',
              mimeType: 'image/jpeg',
              bytes: Uint8List.fromList([1, 2, 3, 4]),
            ),
          ],
          providers: [
            BuiltInCloudProvider(
              name: 'stalled',
              uploadUrl: 'http://127.0.0.1:${stalledServer.port}/upload',
              kind: BuiltInCloudProviderKind.tmpfileLink,
            ),
          ],
          proxyLoader: () async => null,
          cancelToken: token,
        ),
        throwsA(
          isA<CloudDropUploadException>().having(
            (e) => e.reason,
            'reason',
            CloudDropFailureReason.cancelled,
          ),
        ),
      );
    } finally {
      HttpOverrides.global = prevOverrides;
    }
  });

  test('GuestDropController skips bindToCellularInternet on normal Wi-Fi/5G and uses native encodeJpeg', () async {
    const channel = MethodChannel('dev.shutterdrop.app/camera');
    final recordedMethods = <String>[];
    final fakeCompressedJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xD9]);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      recordedMethods.add(call.method);
      if (call.method == 'encodeJpeg') {
        return fakeCompressedJpeg;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final cam = CameraSessionController(
      simulatorStarter: (_) async => _TinySession(kind: CameraConnectionKind.simulator),
    );
    addTearDown(cam.dispose);
    await cam.connectBrandSimulator(CameraBrand.nikon);

    List<GuestDropPhoto>? uploadedPhotos;
    final gd = GuestDropController(
      cloudUploader: ({
        required relayBaseUrl,
        required photos,
        required photographerCard,
        required ttlMinutes,
      }) async {
        uploadedPhotos = photos;
        return CloudDropUploadResult(
          token: 'fast1',
          shareUrl: 'https://d.tmpfile.link/public/fast1/DSC_0001.jpg',
          expiresAt: DateTime.now().add(const Duration(minutes: 60)),
        );
      },
    );
    addTearDown(gd.dispose);

    final ok = await gd.startDropFromMedia(
      items: cam.filteredMedia,
      cam: cam,
      filters: FilterLibraryController(),
    );

    expect(ok, isTrue);
    expect(recordedMethods.contains('encodeJpeg'), isTrue);
    expect(
      recordedMethods.contains('bindToCellularInternet'),
      isFalse,
      reason: 'Non-camera-WiFi drops must not stall on bindToCellularInternet()',
    );
    expect(uploadedPhotos, isNotNull);
    expect(uploadedPhotos!.first.mimeType, 'image/jpeg');
    expect(uploadedPhotos!.first.bytes, fakeCompressedJpeg);
  });

  test('Switching from active 5G session to Offline Hotspot clears stale 5G QR and surfaces LOHS permission stage', () async {
    const channel = MethodChannel('dev.shutterdrop.app/camera');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'hasHotspotPermission') {
        return <String, Object?>{
          'granted': false,
          'sdkInt': 33,
          'locationEnabled': true,
        };
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final cam = CameraSessionController(
      simulatorStarter: (_) async => _TinySession(kind: CameraConnectionKind.simulator),
    );
    addTearDown(cam.dispose);
    await cam.connectBrandSimulator(CameraBrand.nikon);

    final gd = GuestDropController(
      cloudUploader: ({
        required relayBaseUrl,
        required photos,
        required photographerCard,
        required ttlMinutes,
      }) async {
        return CloudDropUploadResult(
          token: 'cloud99',
          shareUrl: 'https://d.tmpfile.link/public/cloud99/DSC_0001.jpg',
          expiresAt: DateTime.now().add(const Duration(minutes: 60)),
        );
      },
    );
    addTearDown(gd.dispose);

    final ok5g = await gd.startDropFromMedia(
      items: cam.filteredMedia,
      cam: cam,
      filters: FilterLibraryController(),
    );
    expect(ok5g, isTrue);
    expect(gd.hasActiveSession, isTrue);
    expect(gd.activeSessionMode, GuestDropMode.cloudRelay);

    gd.setMode(GuestDropMode.lanHotspot);
    final okLan = await gd.startDropFromMedia(
      items: cam.filteredMedia,
      cam: cam,
      filters: FilterLibraryController(),
    );
    expect(okLan, isFalse);
    expect(gd.hasActiveSession, isFalse);
    expect(gd.stage, GuestDropStage.needsHotspotPermission);
    expect(gd.hasPendingFallbackPhotos, isTrue);
  });
}
