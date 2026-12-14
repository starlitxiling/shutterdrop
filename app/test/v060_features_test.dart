import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/src/state/ble_gps_controller.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';
import 'package:shutterdrop_app/src/state/diagnostic_log_exporter.dart';
import 'package:shutterdrop_app/src/state/filter_library_controller.dart';
import 'package:shutterdrop_app/src/state/platform_bridge_io.dart';
import 'package:shutterdrop_app/src/state/saved_camera_store.dart';
import 'package:shutterdrop_app/src/state/theme_mode_controller.dart';
import 'package:shutterdrop_app/src/theme/shutterdrop_theme.dart';
import 'package:shutterdrop_app/src/ui/batch_grade_export_sheet.dart';
import 'package:shutterdrop_app/src/ui/gallery_screen.dart';
import 'package:shutterdrop_app/src/ui/live_shoot_review_screen.dart';
import 'package:shutterdrop_app/src/ui/shell_sheets.dart';

/// Builds a minimal valid JPEG header containing a `SOF0` frame with the
/// requested [width] and [height], padded to [totalBytes].
Uint8List _buildFakeJpegWithDimensions({
  required int width,
  required int height,
  required int totalBytes,
}) {
  final out = Uint8List(totalBytes);
  // SOI
  out[0] = 0xFF;
  out[1] = 0xD8;
  // SOF0 marker (0xFF 0xC0), length = 11 (0x00 0x0B), precision = 8
  out[2] = 0xFF;
  out[3] = 0xC0;
  out[4] = 0x00;
  out[5] = 0x0B;
  out[6] = 0x08;
  out[7] = (height >> 8) & 0xFF;
  out[8] = height & 0xFF;
  out[9] = (width >> 8) & 0xFF;
  out[10] = width & 0xFF;
  out[11] = 0x01; // components
  out[12] = 0x01;
  out[13] = 0x11;
  out[14] = 0x00;
  // EOI at tail
  out[totalBytes - 2] = 0xFF;
  out[totalBytes - 1] = 0xD9;
  return out;
}

final Uint8List _tinyPng1x1 = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
  ),
);

class _V060MockCameraSession
    implements CameraSession, CameraResumableDownloader, CameraSingleItemFetcher {
  _V060MockCameraSession({
    required this.items,
    this.connectionKind = CameraConnectionKind.wifiPtpIp,
    this.largePreviewById = const {},
    this.failFirstDownloadAtBytes,
  });

  final List<CameraMediaItem> items;
  @override
  final CameraConnectionKind connectionKind;
  final Map<String, Uint8List> largePreviewById;
  final int? failFirstDownloadAtBytes;

  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();
  final Map<String, CameraMediaItem> incrementalItems = {};

  int listMediaCalls = 0;
  int fetchMediaItemCalls = 0;
  int fullDownloadCalls = 0;
  int resumedStartOffsetSeen = -1;
  int _downloadAttempts = 0;

  void emitEvent(CameraSessionEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  @override
  CameraBrand get brand => CameraBrand.nikon;

  @override
  String get cameraModel => 'Nikon Z 5';

  @override
  String get transportLabel => 'Nikon Z 5 Mock';

  @override
  CameraCapabilities get capabilities => const CameraCapabilities(
        supportsMultiStorage: true,
        supportsLargePreview: true,
        supportsResumableDownload: true,
        supportsBleGps: true,
        supportsRawEmbeddedPreview: true,
        supports64BitObjects: true,
      );

  @override
  bool get isConnected => true;

  @override
  Stream<CameraSessionEvent> get events => _events.stream;

  @override
  Future<void> disconnect() async {
    await _events.close();
  }

  @override
  Future<List<CameraStorage>> listStorages() async => const [
        CameraStorage(
          id: '0x00010001',
          label: 'SD 卡槽 1',
          maxCapacityBytes: 128 * 1024 * 1024 * 1024,
          freeSpaceBytes: 80 * 1024 * 1024 * 1024,
        ),
      ];

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    listMediaCalls++;
    return items;
  }

  @override
  Future<CameraMediaItem?> fetchMediaItem(String mediaId) async {
    fetchMediaItemCalls++;
    return incrementalItems[mediaId] ??
        items.where((m) => m.id == mediaId).firstOrNull;
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async => _tinyPng1x1;

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async =>
      largePreviewById[mediaId] ?? _tinyPng1x1;

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    fullDownloadCalls++;
    await _streamBytes(
      mediaId,
      startOffset: 0,
      onChunk: onChunk,
      onProgress: onProgress,
    );
  }

  @override
  Future<void> downloadMediaFromOffset(
    String mediaId, {
    required int startOffset,
    int? expectedSize,
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    resumedStartOffsetSeen = startOffset;
    await _streamBytes(
      mediaId,
      startOffset: startOffset,
      onChunk: onChunk,
      onProgress: onProgress,
    );
  }

  Future<void> _streamBytes(
    String mediaId, {
    required int startOffset,
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
  }) async {
    _downloadAttempts++;
    final item = items.firstWhere((m) => m.id == mediaId);
    final total = item.sizeBytes;
    final failAt =
        (_downloadAttempts == 1) ? failFirstDownloadAtBytes : null;
    const step = 256 * 1024;
    var offset = startOffset;
    while (offset < total) {
      final remaining = total - offset;
      final len = remaining < step ? remaining : step;
      final buf = Uint8List(len);
      for (var i = 0; i < len; i++) {
        buf[i] = (offset + i) & 0xFF;
      }
      await onChunk(buf);
      offset += len;
      onProgress?.call(
        TransferProgress(
          bytesReceived: offset,
          totalBytes: total,
          bytesPerSecond: 10 * 1024 * 1024,
        ),
      );
      if (failAt != null && offset >= failAt) {
        throw const SocketException('Simulated Wi-Fi drop mid-video');
      }
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const cameraChannel = MethodChannel('dev.shutterdrop.app/camera');

  late Directory tempDir;
  final Map<String, List<String>> fakePrefs = {};
  final List<Map<String, Object?>> exifStamps = [];

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('shutterdrop_v060_test_');
    fakePrefs.clear();
    exifStamps.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(cameraChannel, (call) async {
      switch (call.method) {
        case 'getTempDirectory':
          return tempDir.path;
        case 'getAvailableStorageBytes':
          return 20 * 1024 * 1024 * 1024; // 20 GiB free
        case 'getDevicePlatformInfo':
          return <String, Object?>{
            'os': 'Android',
            'release': '15',
            'sdkInt': 35,
            'manufacturer': 'vivo',
            'model': 'V2430A',
          };
        case 'getStringList':
          final key = (call.arguments as Map)['key'] as String;
          return fakePrefs[key] ?? const <String>[];
        case 'setStringList':
          final args = call.arguments as Map;
          fakePrefs[args['key'] as String] =
              (args['values'] as List).map((e) => e.toString()).toList();
          return null;
        case 'getAutoSleepOnClose':
          return true;
        case 'saveToGallery':
          return true;
        case 'stampJpegExif':
          exifStamps.add(Map<String, Object?>.from(call.arguments as Map));
          return true;
        case 'encodeJpeg':
          return (call.arguments as Map)['bytes'];
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(cameraChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('v0.6.0 Feature 1: Fast 2K Preview Import & Dual Ledger', () {
    test('JPEG SOF0 gate accepts 1620x1080 >=45KB and rejects 160x120 postage stamp', () {
      final good2k = _buildFakeJpegWithDimensions(
        width: 1620,
        height: 1080,
        totalBytes: 320 * 1024,
      );
      final tinyThumb = _buildFakeJpegWithDimensions(
        width: 160,
        height: 120,
        totalBytes: 12 * 1024,
      );
      final tinyBytesHighDim = _buildFakeJpegWithDimensions(
        width: 1620,
        height: 1080,
        totalBytes: 10 * 1024,
      );

      final dimsGood = RawPreviewExtractor.readJpegDimensions(good2k);
      expect(dimsGood?.width, 1620);
      expect(dimsGood?.height, 1080);
      expect(RawPreviewExtractor.meetsFast2kPreviewQuality(good2k), isTrue);
      expect(RawPreviewExtractor.meetsFast2kPreviewQuality(tinyThumb), isFalse);
      expect(
        RawPreviewExtractor.meetsFast2kPreviewQuality(tinyBytesHighDim),
        isFalse,
      );
    });

    test('Fast 2K imports valid 1620px preview with APP1 EXIF stamp and keeps RAW untransferred in original ledger', () async {
      final good2k = _buildFakeJpegWithDimensions(
        width: 1620,
        height: 1080,
        totalBytes: 120 * 1024,
      );
      final tinyPostageStamp = _buildFakeJpegWithDimensions(
        width: 160,
        height: 120,
        totalBytes: 12 * 1024,
      );
      final rawGood = CameraMediaItem(
        id: '0x29190001',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_0401.NEF',
        mediaKind: MediaKind.raw,
        formatTag: 'NEF',
        sizeBytes: 28 * 1024 * 1024,
        captureDate: DateTime(2026, 12, 12, 14, 30, 0),
      );
      final rawBadThumb = CameraMediaItem(
        id: '0x29190002',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_0402.NEF',
        mediaKind: MediaKind.raw,
        formatTag: 'NEF',
        sizeBytes: 28 * 1024 * 1024,
        captureDate: DateTime(2026, 12, 12, 14, 31, 0),
      );

      final session = _V060MockCameraSession(
        items: [rawBadThumb, rawGood],
        largePreviewById: {
          rawGood.id: good2k,
          rawBadThumb.id: tinyPostageStamp,
        },
      );
      final cam = CameraSessionController(simulatorStarter: (_) async => session);
      addTearDown(cam.dispose);
      await cam.init();
      await cam.connectBrandSimulator(CameraBrand.nikon);

      cam.enqueueItems([rawGood, rawBadThumb], mode: ImportQualityMode.fast2k);
      await Future<void>.delayed(const Duration(milliseconds: 250));

      // Good RAW succeeded as 2K preview: marked in preview2k ledger ONLY, NOT original ledger!
      expect(cam.isPreview2kTransferred(rawGood), isTrue);
      expect(cam.isTransferred(rawGood), isFalse);
      expect(exifStamps.isNotEmpty, isTrue);
      expect(exifStamps.first['dateTimeOriginal'], '2026:12:12 14:30:00');

      // Postage-stamp RAW failed honestly instead of writing a 160x120 blur
      final badTask = cam.tasks.firstWhere((t) => t.item.id == rawBadThumb.id);
      expect(badTask.status, TransferStatus.failed);
      expect(badTask.errorMessage, contains('2K'));
    });

    test('Video under Fast 2K mode honestly passes through full original download', () async {
      final mov = CameraMediaItem(
        id: '0x29190010',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_0410.MOV',
        mediaKind: MediaKind.video,
        formatTag: 'MOV',
        sizeBytes: 512 * 1024,
        captureDate: DateTime(2026, 12, 12, 15, 0, 0),
      );
      final session = _V060MockCameraSession(items: [mov]);
      final cam = CameraSessionController(simulatorStarter: (_) async => session);
      addTearDown(cam.dispose);
      await cam.init();
      await cam.connectBrandSimulator(CameraBrand.nikon);

      cam.enqueueItems([mov], mode: ImportQualityMode.fast2k);
      await Future<void>.delayed(const Duration(milliseconds: 250));

      expect(session.fullDownloadCalls, 1);
      expect(cam.isTransferred(mov), isTrue);
    });
  });

  group('v0.6.0 Feature 3: Resumable Large-File Downloads & vivo OTG Hint', () {
    test('computeSafeResumeOffset rewinds 64 KiB and aligns to 4 KiB pages', () {
      expect(computeSafeResumeOffset(0, 1000000), 0);
      expect(computeSafeResumeOffset(65536, 1000000), 0);
      expect(computeSafeResumeOffset(500000, 1000000), (500000 - 65536) & ~4095);
      expect(computeSafeResumeOffset(500000, 1000000) % 4096, 0);
    });

    test('prepareResumablePart validates 5-tuple and resumes interrupted video after retry', () async {
      final bigMov = CameraMediaItem(
        id: '0x29190020',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_0420.MOV',
        mediaKind: MediaKind.video,
        formatTag: 'MOV',
        sizeBytes: 1024 * 1024, // 1 MiB video triggers resumable candidate
        captureDate: DateTime(2026, 12, 12, 19, 31, 2),
      );
      final session = _V060MockCameraSession(
        items: [bigMov],
        failFirstDownloadAtBytes: 512 * 1024,
      );
      final cam = CameraSessionController(simulatorStarter: (_) async => session);
      addTearDown(cam.dispose);
      await cam.init();
      expect(cam.needsOtgToggleHint, isTrue); // mocked vivo V2430A with 0 USB cams
      await cam.connectBrandSimulator(CameraBrand.nikon);

      cam.enqueueItems([bigMov]);
      await Future<void>.delayed(const Duration(milliseconds: 300));

      // First run failed at 512 KiB and preserved the .part file in resumable/
      final failedTask = cam.tasks.firstWhere((t) => t.item.id == bigMov.id);
      expect(failedTask.status, TransferStatus.failed);
      expect(failedTask.resumableBytes, greaterThanOrEqualTo(512 * 1024));

      // Retry resumes via downloadMediaFromOffset with safe 64 KiB rewind
      cam.retryFailedTransfers();
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(session.resumedStartOffsetSeen, greaterThan(0));
      expect(session.resumedStartOffsetSeen % 4096, 0);
      final doneTask = cam.tasks.firstWhere((t) => t.item.id == bigMov.id);
      expect(doneTask.status, TransferStatus.completed);
      expect(doneTask.resumedFromPartial, isTrue);
      expect(cam.isTransferred(bigMov), isTrue);
    });
  });

  group('v0.6.0 Feature 2: Per-Day Grouping, 360dp Floating Bar & Batch Grade Sheet', () {
    test('groupMediaByCaptureDay partitions days cleanly with accurate flat indices', () {
      final now = DateTime(2026, 12, 14, 14, 0);
      final items = [
        CameraMediaItem(
          id: '1',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_1.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 1000,
          captureDate: DateTime(2026, 12, 14, 10, 0),
        ),
        CameraMediaItem(
          id: '2',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_2.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 1000,
          captureDate: DateTime(2026, 12, 12, 18, 0),
        ),
        CameraMediaItem(
          id: '3',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_3.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 1000,
          captureDate: DateTime(2026, 12, 12, 17, 0),
        ),
      ];
      final groups = groupMediaByCaptureDay(items, now: now);
      expect(groups.length, 2);
      expect(groups[0].label, contains('今天'));
      expect(groups[0].startFlatIndex, 0);
      expect(groups[1].label, '12月12日');
      expect(groups[1].startFlatIndex, 1);
      expect(groups[1].items.length, 2);
    });

    testWidgets('GalleryScreen renders day select-all and zero-overflow 360dp floating bar with 2K toggle + 套色', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      final items = [
        CameraMediaItem(
          id: 'p1',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_0001.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 500 * 1024,
          captureDate: DateTime(2026, 12, 12, 11, 0),
        ),
        CameraMediaItem(
          id: 'p2',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_0002.MOV',
          mediaKind: MediaKind.video,
          formatTag: 'MOV',
          sizeBytes: 5 * 1024 * 1024,
          captureDate: DateTime(2026, 12, 12, 11, 5),
        ),
      ];
      final session = _V060MockCameraSession(
        items: items,
        connectionKind: CameraConnectionKind.simulator,
      );
      final cam = CameraSessionController(simulatorStarter: (_) async => session);
      final flt = FilterLibraryController();
      addTearDown(() {
        cam.dispose();
        flt.dispose();
      });
      await cam.connectBrandSimulator(CameraBrand.nikon);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: AnimatedBuilder(
              animation: cam,
              builder: (_, __) => GalleryScreen(
                controller: cam,
                filterController: flt,
                onGoConnect: () {},
                onGoTransfers: () {},
                onOpenGuestDrop: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap per-day select-all header
      final dayBtn = find.byKey(const Key('btn_day_select_2026-12-12'));
      expect(dayBtn, findsOneWidget);
      await tester.tap(dayBtn);
      await tester.pumpAndSettle();

      expect(cam.selectedIds.length, 2);
      expect(find.byKey(const Key('btn_toggle_import_mode')), findsOneWidget);
      expect(find.byKey(const Key('btn_batch_grade_export')), findsOneWidget);
      expect(find.byKey(const Key('btn_batch_guest_drop')), findsOneWidget);
      expect(find.byKey(const Key('btn_batch_import_originals')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Toggle Original -> Fast 2K mode in place
      await tester.tap(find.byKey(const Key('btn_toggle_import_mode')));
      await tester.pumpAndSettle();
      expect(cam.importQualityMode, ImportQualityMode.fast2k);
      expect(find.text('2K 导 2 张'), findsOneWidget);

      // Open Batch Grade Export sheet and verify honest video skip note
      await tester.tap(find.byKey(const Key('btn_batch_grade_export')));
      await tester.pumpAndSettle();
      expect(find.byType(BatchGradeExportSheet), findsOneWidget);
      expect(find.textContaining('已自动跳过 1 个视频'), findsOneWidget);
    });
  });

  group('v0.6.0 Feature 4: Incremental Live Shoot Review (边拍边看)', () {
    test('ObjectAdded fetches single item incrementally without full listMedia reload', () async {
      final existing = CameraMediaItem(
        id: '0x29190001',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_0401.JPG',
        mediaKind: MediaKind.jpeg,
        formatTag: 'JPG',
        sizeBytes: 400 * 1024,
      );
      final fresh = CameraMediaItem(
        id: '0x29190099',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_0499.JPG',
        mediaKind: MediaKind.jpeg,
        formatTag: 'JPG',
        sizeBytes: 420 * 1024,
      );
      final session = _V060MockCameraSession(items: [existing])
        ..incrementalItems[fresh.id] = fresh;
      final cam = CameraSessionController(simulatorStarter: (_) async => session);
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);
      final initialListCalls = session.listMediaCalls;

      final liveEvents = <CameraMediaItem>[];
      final sub = cam.liveCaptureStream.listen(liveEvents.add);
      addTearDown(sub.cancel);

      session.emitEvent(const MediaAddedEvent(mediaId: '0x29190099'));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(session.fetchMediaItemCalls, 1);
      expect(session.listMediaCalls, initialListCalls); // NO full catalog reload!
      expect(cam.allMedia.first.id, fresh.id);
      expect(liveEvents.map((e) => e.id), [fresh.id]);
    });

    testWidgets('LiveShootReviewScreen renders lock toggle and strictly 2 bottom buttons', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final item = CameraMediaItem(
        id: '0x29190001',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_0401.JPG',
        mediaKind: MediaKind.jpeg,
        formatTag: 'JPG',
        sizeBytes: 400 * 1024,
      );
      final session = _V060MockCameraSession(items: [item]);
      final cam = CameraSessionController(simulatorStarter: (_) async => session);
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: LiveShootReviewScreen(
            controller: cam,
            onOpenGuestDrop: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('btn_live_review_lock_toggle')), findsOneWidget);
      expect(find.byKey(const Key('btn_live_review_guest_drop')), findsOneWidget);
      expect(find.byKey(const Key('btn_live_review_save_original')), findsOneWidget);
      expect(extractCaptureStem('DSC_0402.NEF'), extractCaptureStem('DSC_0402.JPG'));
    });
  });

  group('v0.6.0 Feature 5: Whitelist-Sanitized Diagnostic Log Export', () {
    test('redacts 00002007 GPS hex, 00002004 Wi-Fi creds, serials, MACs, SSIDs while allowing 2001/2005 status hex', () async {
      final store = SavedCameraStore();
      await store.upsert(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_99887766',
          wifiPassphrase: 'SUPER_SECRET_PASSWORD_123',
          lastGatewayHost: '192.168.1.1',
          wifiBssid: 'AA:BB:CC:DD:EE:FF',
          bleDeviceId: '11:22:33:44:55:66',
          lastConnectedAt: DateTime(2026, 12, 14),
        ),
      );
      final cam = CameraSessionController(savedCameras: store);
      final ble = BleGpsController();
      addTearDown(() {
        cam.dispose();
        ble.dispose();
      });

      // Verify whitelist helper directly
      final gpsPayload = NikonBleCodec.encodeGeoPayload(
        latitude: 31.2304,
        longitude: 121.4737,
        altitudeMeters: 15,
        utcTime: DateTime.utc(2026, 12, 14, 6, 0),
      );
      expect(
        DiagnosticLogExporter.formatSanitizedGattPayload(
          NikonBleUuids.geoCharacteristic,
          gpsPayload,
        ),
        '<redacted len=41B>',
      );
      expect(
        DiagnosticLogExporter.formatSanitizedGattPayload(
          NikonBleUuids.connectionConfigCharacteristic,
          Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
        ),
        '<redacted len=8B>',
      );
      expect(
        DiagnosticLogExporter.formatSanitizedGattPayload(
          NikonBleUuids.powerControlCharacteristic,
          Uint8List.fromList([0x03]),
        ),
        '03',
      );
      expect(
        DiagnosticLogExporter.formatSanitizedGattPayload(
          NikonBleUuids.connectionEstablishmentCharacteristic,
          Uint8List.fromList([0x01]),
        ),
        '01',
      );

      final report = DiagnosticLogExporter.buildSanitizedReport(
        cameraController: cam,
        bleController: ble,
        platformInfo: const {
          'os': 'Android',
          'release': '15',
          'sdkInt': 35,
          'manufacturer': 'vivo',
          'model': 'V2430A',
        },
      );

      expect(report, isNot(contains('SUPER_SECRET_PASSWORD_123')));
      expect(report, isNot(contains('Z_5_99887766')));
      expect(report, isNot(contains('AA:BB:CC:DD:EE:FF')));
      expect(report, isNot(contains('aa:bb:cc:dd:ee:ff')));
      expect(report, contains('Z_5_****66'));
      expect(report, contains('aa:**:**:**:**:ff'));
      expect(DiagnosticLogExporter.maskSerial('SN8012345'), '******345');
      expect(report, contains('vivo V2430A'));
    });

    test('redacts serial, classicName, 00002003, Chinese-quoted SSIDs, and keeps newest 80 GATT logs', () async {
      final rawLine =
          'Nikon 4-stage Blowfish auth OK (serial=8002847, classicName=Z5_8002847_BT, '
          '00002003=RAW_SECRET_TOKEN, ssid=Z_5_8002847) 已记住热点「Z_5_8002847」 '
          '无法绑定到相机 Wi-Fi "Z_5_8002847"';
      final cleaned = DiagnosticLogExporter.redactFreeText(rawLine);
      expect(cleaned, isNot(contains('8002847')));
      expect(cleaned, isNot(contains('Z5_8002847_BT')));
      expect(cleaned, isNot(contains('RAW_SECRET_TOKEN')));
      expect(cleaned, isNot(contains('Z_5_8002847')));
      expect(cleaned, contains('serial=****847'));
      expect(cleaned, contains('classicName=<redacted>'));
      expect(cleaned, contains('00002003=<redacted>'));
      expect(cleaned, contains('热点「Z_5_****47」'));

      // Verify unsigned 32-bit PTP handle/storage formatting (high bit set / signed -1)
      expect(PtpEngine.formatHandleId(0x80000001), '0x80000001');
      expect(PtpEngine.formatHandleId(-1), '0xffffffff');
      expect(PtpEngine.parseHandleId(PtpEngine.formatHandleId(0x80000001)), 0x80000001);
      expect(PtpEngine.formatStorageId(-1), '0xffffffff');

      // Verify newest 80 GATT logs are preserved (index 0 = newest in BleGpsController)
      final cam = CameraSessionController();
      final ble = BleGpsController();
      addTearDown(() {
        cam.dispose();
        ble.dispose();
      });
      await ble.connectSimulatedBle();
      for (var i = 1; i <= 85; i++) {
        await ble.pushGeoOnce(force: true);
      }
      final report = DiagnosticLogExporter.buildSanitizedReport(
        cameraController: cam,
        bleController: ble,
      );
      // Oldest entry (initial simulated pairing log at index 85) MUST be trimmed,
      // while the newest 80 GEO writes are retained with redacted 41B payloads.
      expect(report, isNot(contains('Simulated pairing & client ID write')));
      expect(
        RegExp(r'payload=<redacted len=41B>').allMatches(report).length,
        DiagnosticLogExporter.maxGattLogLines,
      );
    });

    testWidgets('ShellSettingsSheet exposes BLE GPS sync and diagnostic export entries', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final cam = CameraSessionController();
      final ble = BleGpsController();
      final theme = ThemeModeController();
      addTearDown(() {
        cam.dispose();
        ble.dispose();
        theme.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: ShellSettingsSheet(
              cameraController: cam,
              bleController: ble,
              themeModeController: theme,
              activeBrand: CameraBrand.nikon,
              onSelectBrand: (_) {},
              onGoGallery: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('row_settings_ble_gps')), findsOneWidget);
      expect(find.byKey(const Key('row_export_diagnostic_log')), findsOneWidget);
    });
  });
}
