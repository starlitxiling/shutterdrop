import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/main.dart';
import 'package:shutterdrop_app/src/state/ble_gps_controller.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';
import 'package:shutterdrop_app/src/ui/fullscreen_photo_viewer.dart';
import 'package:shutterdrop_app/src/ui/media_preview_dialog.dart';

class _MockGallerySession extends CameraSession {
  _MockGallerySession({required this.items})
      : _sampleJpeg = JpegFixtureGenerator.generateSceneJpeg(
          seed: 7,
          width: 320,
          height: 240,
          exif: const CameraExifInfo(
            make: 'NIKON CORPORATION',
            model: 'NIKON Z 5',
            lensModel: 'NIKKOR Z 50mm f/1.8 S',
            focalLength: '50mm',
            aperture: 'f/1.8',
            shutterSpeed: '1/1600s',
            iso: 100,
          ),
        );

  final List<CameraMediaItem> items;
  final Uint8List _sampleJpeg;
  final List<String> downloadedIds = <String>[];

  @override
  CameraBrand get brand => CameraBrand.nikon;

  @override
  String get cameraModel => 'NIKON Z 5';

  @override
  String get transportLabel => 'PTP/IP';

  @override
  CameraConnectionKind get connectionKind => CameraConnectionKind.simulator;

  @override
  CameraCapabilities get capabilities => const CameraCapabilities(
        supportsLargePreview: true,
      );

  @override
  bool get isConnected => true;

  @override
  Stream<CameraSessionEvent> get events =>
      const Stream<CameraSessionEvent>.empty();

  @override
  Future<void> disconnect() async {}

  @override
  Future<List<CameraStorage>> listStorages() async => const [
        CameraStorage(
          id: 's1',
          label: 'SD 卡槽 1',
          maxCapacityBytes: 64 * 1024 * 1024 * 1024,
          freeSpaceBytes: 48 * 1024 * 1024 * 1024,
        ),
      ];

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 36,
  }) async {
    final scoped = storageId == null
        ? items
        : items.where((m) => m.storageId == storageId).toList(growable: false);
    if (offset >= scoped.length) return const [];
    final end = (offset + limit).clamp(0, scoped.length);
    return scoped.sublist(offset, end);
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async => _sampleJpeg;

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async => _sampleJpeg;

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    downloadedIds.add(mediaId);
    await onChunk(_sampleJpeg);
    onProgress?.call(
      TransferProgress(
        bytesReceived: _sampleJpeg.length,
        totalBytes: _sampleJpeg.length,
        bytesPerSecond: _sampleJpeg.length.toDouble(),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const nativeChannel = MethodChannel('dev.shutterdrop.app/camera');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async {
      if (call.method == 'getStringList' ||
          call.method == 'getStringListStrict') {
        return const <String>[];
      }
      if (call.method == 'setStringList' ||
          call.method == 'setStringListStrict') {
        return true;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
  });

  group('JPEG-first Gallery & RAW moved to back', () {
    testWidgets(
        'Defaults to JPEG only (hiding duplicate RAW+JPG pairs), places RAW/全部 capsules at the back, and deduplicates companion RAWs in 未导入',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final day = DateTime(2026, 12, 27, 14, 0);
      final items = <CameraMediaItem>[
        CameraMediaItem(
          id: 'raw_1',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_1001.NEF',
          mediaKind: MediaKind.raw,
          formatTag: 'NEF',
          sizeBytes: 26 * 1024 * 1024,
          captureDate: day,
        ),
        CameraMediaItem(
          id: 'jpg_1',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_1001.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 6 * 1024 * 1024,
          captureDate: day,
        ),
        CameraMediaItem(
          id: 'raw_2',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_1002.NEF',
          mediaKind: MediaKind.raw,
          formatTag: 'NEF',
          sizeBytes: 25 * 1024 * 1024,
          captureDate: day.subtract(const Duration(minutes: 2)),
        ),
        CameraMediaItem(
          id: 'jpg_2',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_1002.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 5 * 1024 * 1024,
          captureDate: day.subtract(const Duration(minutes: 2)),
        ),
        CameraMediaItem(
          id: 'raw_only_3',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_1003.NEF',
          mediaKind: MediaKind.raw,
          formatTag: 'NEF',
          sizeBytes: 27 * 1024 * 1024,
          captureDate: day.subtract(const Duration(minutes: 5)),
        ),
        CameraMediaItem(
          id: 'mov_4',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_1004.MOV',
          mediaKind: MediaKind.video,
          formatTag: 'MOV',
          sizeBytes: 120 * 1024 * 1024,
          captureDate: day.subtract(const Duration(minutes: 8)),
        ),
      ];

      final session = _MockGallerySession(items: items);
      final cam = CameraSessionController(
        simulatorStarter: (_) async => session,
      );
      final ble = BleGpsController();
      addTearDown(() {
        cam.dispose();
        ble.dispose();
      });

      await tester.pumpWidget(
        ShutterDropApp(
          cameraController: cam,
          bleController: ble,
          enableDeveloperTools: true,
        ),
      );
      await tester.pumpAndSettle();

      await cam.connectBrandSimulator(CameraBrand.nikon);
      await tester.pumpAndSettle();
      await tester.tap(find.text('浏览照片'));
      await tester.pumpAndSettle();

      // 1. Default filter is strictly JPEG: only JPGs shown, zero RAW/MOV clutter
      expect(cam.mediaFilter, MediaFilter.jpeg);
      expect(
        cam.filteredMedia.map((m) => m.filename).toList(),
        ['DSC_1001.JPG', 'DSC_1002.JPG'],
      );
      expect(find.text('DSC_1001.JPG'), findsOneWidget);
      expect(find.text('DSC_1002.JPG'), findsOneWidget);
      expect(find.text('DSC_1001.NEF'), findsNothing);

      // 2. Filter bar capsule order places JPEG first and RAW / 全部 at the back
      final xJpeg =
          tester.getTopLeft(find.byKey(const Key('filter_capsule_jpeg'))).dx;
      final xUntransferred = tester
          .getTopLeft(find.byKey(const Key('filter_capsule_untransferred')))
          .dx;
      final xPicked =
          tester.getTopLeft(find.byKey(const Key('filter_capsule_picked'))).dx;
      final xVideo =
          tester.getTopLeft(find.byKey(const Key('filter_capsule_video'))).dx;
      final xRaw =
          tester.getTopLeft(find.byKey(const Key('filter_capsule_raw'))).dx;
      final xAll =
          tester.getTopLeft(find.byKey(const Key('filter_capsule_all'))).dx;

      expect(xJpeg, lessThan(xUntransferred));
      expect(xUntransferred, lessThan(xPicked));
      expect(xPicked, lessThan(xVideo));
      expect(xVideo, lessThan(xRaw));
      expect(xRaw, lessThan(xAll));

      // 3. `未导入` deduplicates companion RAWs when paired JPG exists, while keeping standalone RAW & video
      await tester.tap(find.byKey(const Key('filter_capsule_untransferred')));
      await tester.pumpAndSettle();
      expect(
        cam.filteredMedia.map((m) => m.filename).toList(),
        ['DSC_1001.JPG', 'DSC_1002.JPG', 'DSC_1003.NEF', 'DSC_1004.MOV'],
      );

      // 4. `全部` places non-RAW items ahead of RAW items within the same capture day
      cam.setMediaFilter(MediaFilter.all);
      await tester.pumpAndSettle();
      expect(
        cam.filteredMedia.map((m) => m.filename).toList(),
        [
          'DSC_1001.JPG',
          'DSC_1002.JPG',
          'DSC_1004.MOV',
          'DSC_1001.NEF',
          'DSC_1002.NEF',
          'DSC_1003.NEF',
        ],
      );
    });

    testWidgets(
        'Pure-RAW SD card (0 JPEGs) auto-falls back to RAW and shows 查看 RAW 照片 CTA when JPEG is manually tapped',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final items = List<CameraMediaItem>.generate(
        40,
        (i) => CameraMediaItem(
          id: 'raw_card_$i',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_${(2000 + i)}.NEF',
          mediaKind: MediaKind.raw,
          formatTag: 'NEF',
          sizeBytes: 24 * 1024 * 1024,
          captureDate: DateTime(2026, 12, 27, 10, 0)
              .subtract(Duration(minutes: i)),
        ),
      );
      final session = _MockGallerySession(items: items);
      final cam = CameraSessionController(
        simulatorStarter: (_) async => session,
      );
      final ble = BleGpsController();
      addTearDown(() {
        cam.dispose();
        ble.dispose();
      });

      await tester.pumpWidget(
        ShutterDropApp(
          cameraController: cam,
          bleController: ble,
          enableDeveloperTools: true,
        ),
      );
      await tester.pumpAndSettle();

      await cam.connectBrandSimulator(CameraBrand.nikon);
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (cam.isScanningFilteredMedia &&
          DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      // Auto-fell back to RAW after confirming 0 JPEGs across card pages
      expect(cam.mediaFilter, MediaFilter.raw);
      expect(cam.filteredMedia.length, 40);

      await tester.tap(find.text('浏览照片'));
      await tester.pumpAndSettle();

      // Manually tapping JPEG shows dedicated guidance & 1-tap 查看 RAW 照片
      await tester.tap(find.byKey(const Key('filter_capsule_jpeg')));
      await tester.pumpAndSettle();
      expect(find.text('当前卡内没有 JPEG 照片'), findsOneWidget);
      expect(find.byKey(const Key('btn_empty_view_raw_or_all')), findsOneWidget);

      await tester.tap(find.byKey(const Key('btn_empty_view_raw_or_all')));
      await tester.pumpAndSettle();
      expect(cam.mediaFilter, MediaFilter.raw);
      expect(find.text('DSC_2000.NEF'), findsOneWidget);
    });
  });

  group('FullscreenPhotoViewer full-screen zoom, swipe, and darkroom bridge',
      () {
    testWidgets(
        'Supports double-tap focal zoom (1.0x <-> 2.8x) with PageView lock, horizontal page swipe, single-tap HUD toggle, star pick, and darkroom full-screen expand',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final day = DateTime(2026, 12, 27, 15, 0);
      final items = <CameraMediaItem>[
        CameraMediaItem(
          id: 'p1',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_5001.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 4 * 1024 * 1024,
          captureDate: day,
          exif: const CameraExifInfo(
            make: 'NIKON CORPORATION',
            model: 'NIKON Z 5',
            focalLength: '50mm',
            aperture: 'f/1.8',
            shutterSpeed: '1/1600s',
            iso: 100,
          ),
        ),
        CameraMediaItem(
          id: 'p2',
          storageId: 's1',
          storageLabel: 'SD 1',
          filename: 'DSC_5002.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 5 * 1024 * 1024,
          captureDate: day.subtract(const Duration(minutes: 1)),
        ),
      ];

      final session = _MockGallerySession(items: items);
      final cam = CameraSessionController(
        simulatorStarter: (_) async => session,
      );
      final ble = BleGpsController();
      addTearDown(() {
        cam.dispose();
        ble.dispose();
      });

      await tester.pumpWidget(
        ShutterDropApp(
          cameraController: cam,
          bleController: ble,
          enableDeveloperTools: true,
        ),
      );
      await tester.pumpAndSettle();

      await cam.connectBrandSimulator(CameraBrand.nikon);
      await tester.pumpAndSettle();
      await tester.tap(find.text('浏览照片'));
      await tester.pumpAndSettle();

      // 1. Tap photo tile -> opens full-screen viewer occupying entire 360x800 viewport
      await tester.tap(find.text('DSC_5001.JPG'));
      await tester.pumpAndSettle();

      final viewerFinder = find.byKey(const Key('fullscreen_photo_viewer'));
      expect(viewerFinder, findsOneWidget);
      expect(tester.getSize(viewerFinder), const Size(360, 800));
      expect(find.textContaining('1 / 2'), findsOneWidget);

      // 2. Double-tap zooms to 2.8x, surfaces zoom reset pill, and locks PageView scroll
      final gestureP1 = find.byKey(const Key('fullscreen_gesture_p1'));
      final center = tester.getCenter(gestureP1);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();

      final ivWidget = tester.widget<InteractiveViewer>(
        find.byKey(const Key('fullscreen_iv_p1')),
      );
      final zoomedScale =
          ivWidget.transformationController!.value.getMaxScaleOnAxis();
      expect(zoomedScale, closeTo(2.8, 0.05));
      expect(
        find.byKey(const Key('pill_fullscreen_zoom_reset')),
        findsOneWidget,
      );

      final lockedPageView = tester.widget<PageView>(
        find.byKey(const Key('fullscreen_photo_page_view')),
      );
      expect(lockedPageView.physics, isA<NeverScrollableScrollPhysics>());

      // 3. Tap zoom reset pill -> animates back to 1.0x and unlocks PageView
      await tester.tap(find.byKey(const Key('pill_fullscreen_zoom_reset')));
      await tester.pumpAndSettle();
      expect(
        ivWidget.transformationController!.value.getMaxScaleOnAxis(),
        closeTo(1.0, 0.02),
      );
      expect(find.byKey(const Key('pill_fullscreen_zoom_reset')), findsNothing);

      // 4. Single tap toggles immersive chrome visibility (1.0 -> 0.0 -> 1.0)
      await tester.tapAt(center);
      // Advance past double-tap recognition timeout (~300ms) + fade animation
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      final fadedOpacities = tester
          .widgetList<AnimatedOpacity>(
            find.descendant(
              of: viewerFinder,
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .map((w) => w.opacity)
          .toList();
      expect(fadedOpacities, everyElement(0.0));

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      final restoredOpacities = tester
          .widgetList<AnimatedOpacity>(
            find.descendant(
              of: viewerFinder,
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .map((w) => w.opacity)
          .toList();
      expect(restoredOpacities, everyElement(1.0));

      // 5. Horizontal swipe at 1.0x advances to Photo #2 (`DSC_5002.JPG`)
      await tester.fling(
        find.byKey(const Key('fullscreen_photo_page_view')),
        const Offset(-280, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('DSC_5002.JPG'), findsWidgets);
      expect(find.textContaining('2 / 2'), findsOneWidget);

      // 6. Toggle star pick & open Darkroom Studio -> expand graded full-screen loupe
      await tester.tap(find.byKey(const Key('btn_fullscreen_pick')));
      await tester.pumpAndSettle();
      expect(cam.isPicked(items[1]), isTrue);

      await tester.tap(find.byKey(const Key('btn_fullscreen_open_darkroom')));
      await tester.pumpAndSettle();
      expect(find.byType(MediaPreviewDialog), findsOneWidget);
      expect(
        find.byKey(const Key('btn_darkroom_expand_fullscreen')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('btn_darkroom_expand_fullscreen')));
      await tester.pumpAndSettle();
      // Opaque full-screen route marks lower routes offstage; 1 onstage, 2 in stack
      expect(find.byType(FullscreenPhotoViewer), findsOneWidget);
      expect(
        find.byType(FullscreenPhotoViewer, skipOffstage: false),
        findsNWidgets(2),
      );
      // Recursive "调色 / 画框" button is suppressed inside graded single-item loupe
      expect(
        find.byKey(const Key('btn_fullscreen_open_darkroom')),
        findsNothing,
      );
    });
  });
}
