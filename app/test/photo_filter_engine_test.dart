import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/src/share/exif_watermark_renderer.dart';
import 'package:shutterdrop_app/src/share/guest_drop_types.dart';
import 'package:shutterdrop_app/src/share/photo_filter_engine.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';
import 'package:shutterdrop_app/src/state/filter_library_controller.dart';
import 'package:shutterdrop_app/src/state/guest_drop_controller.dart';
import 'package:shutterdrop_app/src/theme/shutterdrop_theme.dart';
import 'package:shutterdrop_app/src/ui/fullscreen_photo_viewer.dart';
import 'package:shutterdrop_app/src/ui/guest_drop_screen.dart';
import 'package:shutterdrop_app/src/ui/media_preview_dialog.dart';

class _FilterTestCameraSession extends CameraSession {
  _FilterTestCameraSession({
    required this.items,
    required this.previewBytes,
    this.fullBytes,
    this.connectionKind = CameraConnectionKind.simulator,
  });

  final List<CameraMediaItem> items;
  final Uint8List previewBytes;
  final Uint8List? fullBytes;
  @override
  final CameraConnectionKind connectionKind;

  int downloadMediaCalls = 0;

  @override
  CameraBrand get brand => CameraBrand.nikon;

  @override
  String get cameraModel => 'NIKON Z 5';

  @override
  String get transportLabel => 'Test Transport';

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
          id: 'slot1',
          label: 'SD 卡 1',
          maxCapacityBytes: 64 * 1024 * 1024 * 1024,
          freeSpaceBytes: 48 * 1024 * 1024 * 1024,
        ),
      ];

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    final scoped = storageId == null
        ? items
        : items.where((m) => m.storageId == storageId).toList(growable: false);
    if (offset >= scoped.length) return const <CameraMediaItem>[];
    final end = math.min(offset + limit, scoped.length);
    return scoped.sublist(offset, end);
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async => previewBytes;

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async => previewBytes;

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    downloadMediaCalls++;
    final bytes = fullBytes ?? previewBytes;
    await onChunk(bytes);
    onProgress?.call(
      TransferProgress(
        bytesReceived: bytes.length,
        totalBytes: bytes.length,
        bytesPerSecond: 1024 * 1024,
      ),
    );
  }
}

Future<({int width, int height, Uint8List rgba})> _decodeRgba(
  Uint8List encodedBytes,
) async {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromList(encodedBytes, completer.complete);
  final img = await completer.future;
  try {
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    return (
      width: img.width,
      height: img.height,
      rgba: Uint8List.fromList(bd!.buffer.asUint8List()),
    );
  } finally {
    img.dispose();
  }
}

Future<Uint8List> _uiImageToRgba(ui.Image img) async {
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return Uint8List.fromList(bd!.buffer.asUint8List());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PhotoFilterEngine preview/export consistency & matrix composition', () {
    test('crossBrandMatch scales smoothly with intensity (no 2%->0% color jump)', () {
      final matrixAt2Pct = PhotoFilterEngine.buildComposedColorMatrix(
        BuiltInFilterPresets.hncs,
        0.02,
        sourceCameraBrand: CameraBrand.nikon,
        crossBrandMatch: true,
      );
      expect(matrixAt2Pct, isNotNull);

      for (final (sr, sg, sb) in const [
        (224, 180, 158),
        (50, 180, 90),
        (240, 240, 240),
      ]) {
        final rgba = Uint8List.fromList([sr, sg, sb, 255]);
        CrossBrandColorProfile.applyMatrixToRgbaInPlace(rgba, matrixAt2Pct!);
        final maxDiff = math.max(
          (rgba[0] - sr).abs(),
          math.max((rgba[1] - sg).abs(), (rgba[2] - sb).abs()),
        );
        expect(
          maxDiff,
          lessThanOrEqualTo(3),
          reason:
              '2% intensity jumped too far on ($sr,$sg,$sb) -> (${rgba[0]},${rgba[1]},${rgba[2]})',
        );
      }
    });

    test('blendColorMatrix short-circuits at 1.0 so monochrome stays strictly neutral gray', () {
      final m = PhotoFilterEngine.blendColorMatrix(
        BuiltInFilterPresets.streetMono.colorMatrix!,
        1.0,
      );
      final rgba = Uint8List.fromList([0, 0, 255, 255]);
      CrossBrandColorProfile.applyMatrixToRgbaInPlace(rgba, m);
      expect(rgba[0], rgba[1]);
      expect(rgba[1], rgba[2]);
    });

    test(
      'preview (renderFilteredUiImage) and export (renderCompositePng) have pixel parity across 0%, 50%, 100% and crossBrandMatch ON/OFF',
      () async {
        final jpeg = JpegFixtureGenerator.generateSceneJpeg(
          seed: 19,
          width: 48,
          height: 36,
        );
        final original = await _decodeRgba(jpeg);

        final natureByLinks = BuiltInFilterPresets.all.firstWhere(
          (p) => p.id == 'nature_by_links',
        );
        for (final preset in <ColorFilterPreset>[
          BuiltInFilterPresets.hncs,
          natureByLinks,
        ]) {
          for (final crossBrandMatch in const [true, false]) {
            // 0% intensity must be exact identity for both preview & export.
            final previewZero = await PhotoFilterEngine.renderFilteredUiImage(
              sourceImageBytes: jpeg,
              preset: preset,
              intensity: 0.0,
              sourceCameraBrand: CameraBrand.sony,
              crossBrandMatch: crossBrandMatch,
            );
            expect(previewZero, isNull);
            final exportZero = await ExifWatermarkRenderer.renderCompositePng(
              sourceImageBytes: jpeg,
              style: WatermarkStyle.none,
              brand: CameraBrand.sony,
              filename: 'DSC0001.JPG',
              filterPreset: preset,
              filterIntensity: 0.0,
              crossBrandMatch: crossBrandMatch,
            );
            expect(exportZero, jpeg);

            // 50% and 100% must match pixel-for-pixel between preview ui.Image and exported PNG.
            for (final intensity in const [0.5, 1.0]) {
              final previewImg = await PhotoFilterEngine.renderFilteredUiImage(
                sourceImageBytes: jpeg,
                preset: preset,
                intensity: intensity,
                sourceCameraBrand: CameraBrand.sony,
                crossBrandMatch: crossBrandMatch,
              );
              expect(previewImg, isNotNull);
              final previewRgba = await _uiImageToRgba(previewImg!);
              previewImg.dispose();

              final exportPng = await ExifWatermarkRenderer.renderCompositePng(
                sourceImageBytes: jpeg,
                style: WatermarkStyle.none,
                brand: CameraBrand.sony,
                filename: 'DSC0001.JPG',
                filterPreset: preset,
                filterIntensity: intensity,
                crossBrandMatch: crossBrandMatch,
              );
              expect(exportPng.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
              final exported = await _decodeRgba(exportPng);
              expect(exported.width, original.width);
              expect(exported.height, original.height);
              expect(exported.rgba, previewRgba);
            }
          }

          // Cross-brand ON vs OFF on Sony body with non-Sony preset must differ.
          final onPng = await ExifWatermarkRenderer.renderCompositePng(
            sourceImageBytes: jpeg,
            style: WatermarkStyle.none,
            brand: CameraBrand.sony,
            filename: 'DSC0001.JPG',
            filterPreset: preset,
            filterIntensity: 1.0,
            crossBrandMatch: true,
          );
          final offPng = await ExifWatermarkRenderer.renderCompositePng(
            sourceImageBytes: jpeg,
            style: WatermarkStyle.none,
            brand: CameraBrand.sony,
            filename: 'DSC0001.JPG',
            filterPreset: preset,
            filterIntensity: 1.0,
            crossBrandMatch: false,
          );
          final onRgba = (await _decodeRgba(onPng)).rgba;
          final offRgba = (await _decodeRgba(offPng)).rgba;
          var diffCount = 0;
          for (var i = 0; i < onRgba.length; i += 4) {
            if (onRgba[i] != offRgba[i] ||
                onRgba[i + 1] != offRgba[i + 1] ||
                onRgba[i + 2] != offRgba[i + 2]) {
              diffCount++;
            }
          }
          expect(
            diffCount,
            greaterThan(20),
            reason: '${preset.id} crossBrandMatch ON vs OFF must produce distinct pixels on Sony',
          );
        }
      },
    );

    test(
      'ExifWatermarkRenderer stamps photographerCard credit onto framed PNG when enabled',
      () async {
        final jpeg = JpegFixtureGenerator.generateSceneJpeg(
          seed: 31,
          width: 240,
          height: 160,
        );
        const card = PhotographerCard(
          enabled: true,
          displayName: '西陵快门',
          handle: '@xiling',
          stampOnWatermarkFrame: true,
        );

        final withoutCard = await ExifWatermarkRenderer.renderCompositePng(
          sourceImageBytes: jpeg,
          style: WatermarkStyle.classicWhite,
          brand: CameraBrand.nikon,
          filename: 'DSC_0001.JPG',
        );
        final withCard = await ExifWatermarkRenderer.renderCompositePng(
          sourceImageBytes: jpeg,
          style: WatermarkStyle.classicWhite,
          brand: CameraBrand.nikon,
          filename: 'DSC_0001.JPG',
          photographerCard: card,
        );
        final a = await _decodeRgba(withoutCard);
        final b = await _decodeRgba(withCard);
        expect(b.width, a.width);
        expect(b.height, a.height);
        var changedPixels = 0;
        for (var i = 0; i < a.rgba.length; i += 4) {
          if (a.rgba[i] != b.rgba[i] ||
              a.rgba[i + 1] != b.rgba[i + 1] ||
              a.rgba[i + 2] != b.rgba[i + 2]) {
            changedPixels++;
          }
        }
        expect(changedPixels, greaterThan(15));
      },
    );
  });

  group('FilterLibraryController .NP3 sourceBrand, cache eviction & crash-safe persistence', () {
    const channel = MethodChannel('dev.shutterdrop.app/camera');

    test(
      'stores imported .NP3 and .xmp as compact recipeJson, preserves sourceBrand across cold reload, and neutralizes cross-brand',
      () async {
        final prefsStore = <String, List<String>>{};

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          if (call.method == 'setStringList') {
            final key = args['key']?.toString() ?? '';
            final values = (args['values'] as List?)
                    ?.map((e) => e.toString())
                    .toList() ??
                <String>[];
            prefsStore[key] = values;
            return true;
          }
          if (call.method == 'getStringList') {
            final key = args['key']?.toString() ?? '';
            return prefsStore[key] ?? <String>[];
          }
          return null;
        });
        addTearDown(() {
          ColorFilterPreset.clearCachedLuts();
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final ctrl = FilterLibraryController();
        await ctrl.init();
        final np3Preset = await ctrl.importSampleNp3Links();
        final xmpPreset = await ctrl.importSampleXmpCanonPortrait();

        expect(np3Preset, isNotNull);
        expect(xmpPreset, isNotNull);
        expect(np3Preset!.sourceBrand, CameraBrand.nikon);
        expect(xmpPreset!.sourceBrand, isNull);
        expect(np3Preset.recipe, isNotNull);
        expect(xmpPreset.recipe, isNotNull);
        expect(np3Preset.lut!.size, 33);
        expect(xmpPreset.lut!.size, 33);

        // Verify compact JSON storage (~400–800 B per recipe, NOT 60 KB baked .cube text!).
        final persisted =
            prefsStore['shutterdrop_custom_luts_v1'] ?? const <String>[];
        expect(persisted.length, 2);
        expect(persisted[0], contains('"sourceBrand":"nikon"'));
        for (final item in persisted) {
          expect(item.length, lessThan(2500));
          expect(item, contains('"recipeJson"'));
          expect(item, isNot(contains('"cubeText"')));
        }

        // Append a legacy .NP3 record (without sourceBrand field) and a future-version unparseable record.
        final legacyRecipe = NikonNp3Parser.parse(
          BuiltInFilterPresets.sampleNatureByLinksNp3Bytes(),
          fallbackName: 'Legacy_NP3',
        );
        const futureRecordRaw =
            '{"id":"future_v2","name":"Future","schemaVersion":99,"unknownPayload":true}';
        prefsStore['shutterdrop_custom_luts_v1'] = <String>[
          ...persisted,
          jsonEncode(<String, Object?>{
            'id': 'np3_legacy_001',
            'name': 'Legacy NP3',
            'subtitle': '尼康云创 .NP3 · 灵活色彩',
            'category': '尼康云创 .NP3',
            'recipeJson': legacyRecipe.toJson(),
          }),
          futureRecordRaw,
        ];

        // Cold reload: clear cached LUTs & construct a fresh FilterLibraryController.
        ColorFilterPreset.clearCachedLuts();
        final reloaded = FilterLibraryController();
        await reloaded.init();
        expect(reloaded.isLoaded, isTrue);
        expect(reloaded.customPresets.length, 3);
        expect(reloaded.customPresets[0].sourceBrand, CameraBrand.nikon);
        expect(reloaded.customPresets[0].lut!.size, 33);
        expect(reloaded.customPresets[1].sourceBrand, isNull);
        expect(reloaded.customPresets[1].lut!.size, 33);
        expect(reloaded.customPresets[2].id, 'np3_legacy_001');
        expect(reloaded.customPresets[2].sourceBrand, CameraBrand.nikon);

        // Verify cross-brand matrix neutralization is active for reloaded .NP3 on Sony body.
        final neutralMatrix = CrossBrandColorProfile.neutralizationMatrix(
          sourceBrand: CameraBrand.sony,
          targetBrand: reloaded.customPresets[0].sourceBrand!,
        );
        expect(neutralMatrix, isNotNull);

        // Removing a custom preset persists deletion, evicts cached LUT, and preserves futureRecordRaw.
        final removedId = reloaded.customPresets[0].id;
        await reloaded.removeCustomPreset(removedId);
        expect(
          reloaded.customPresets.any((p) => p.id == removedId),
          isFalse,
        );
        final afterRemove =
            prefsStore['shutterdrop_custom_luts_v1'] ?? const <String>[];
        expect(afterRemove, contains(futureRecordRaw));
        expect(afterRemove.length, 3); // futureRecordRaw + xmp + legacy np3
      },
    );

    test(
      'blocks storage overwrite on read PlatformException and rolls back in-memory state on write PlatformException',
      () async {
        final existingData = <String>['{"id":"existing_1","name":"KeepMe","subtitle":"","category":"自定义","cubeText":"LUT_1D_SIZE 2\\n0 0 0\\n1 1 1\\n"}'];
        final prefsStore = <String, List<String>>{
          'shutterdrop_custom_luts_v1': List<String>.from(existingData),
        };
        var failRead = true;
        var failWrite = false;
        var writeCalls = 0;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          if (call.method == 'getStringList') {
            if (failRead) {
              throw PlatformException(code: 'IO_READ_FAIL', message: 'disk busy');
            }
            final key = args['key']?.toString() ?? '';
            return prefsStore[key] ?? <String>[];
          }
          if (call.method == 'setStringList') {
            writeCalls++;
            if (failWrite) {
              throw PlatformException(code: 'IO_WRITE_FAIL', message: 'disk full');
            }
            final key = args['key']?.toString() ?? '';
            final values = (args['values'] as List?)
                    ?.map((e) => e.toString())
                    .toList() ??
                <String>[];
            prefsStore[key] = values;
            return true;
          }
          return null;
        });
        addTearDown(() {
          ColorFilterPreset.clearCachedLuts();
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        // 1. Read failure leaves isLoaded == false and refuses to overwrite storage!
        final ctrl = FilterLibraryController();
        await ctrl.init();
        expect(ctrl.isLoaded, isFalse);
        expect(ctrl.lastError, isNotNull);

        final blocked = await ctrl.importSampleNp3Links();
        expect(blocked, isNull);
        expect(writeCalls, 0);
        expect(prefsStore['shutterdrop_custom_luts_v1'], existingData);

        // 2. Once storage read recovers, init() loads existing records, and write failure rolls back import!
        failRead = false;
        failWrite = true;
        final prevActiveId = ctrl.activePreset.id;
        final failedWrite = await ctrl.importSampleNp3Links();
        expect(failedWrite, isNull);
        expect(ctrl.isLoaded, isTrue);
        expect(ctrl.customPresets.length, 1);
        expect(ctrl.customPresets.first.id, 'existing_1');
        expect(ctrl.activePreset.id, prevActiveId);
        expect(ctrl.lastError, contains('保存自定义配方失败'));
        expect(writeCalls, 1);
        expect(prefsStore['shutterdrop_custom_luts_v1'], existingData);
      },
    );
  });

  group('Single export high-res SOF upgrade', () {
    test(
      'saveFilteredExportToGallery pulls original JPEG when preview SOF long edge is below 4096 on non-simulator session',
      () async {
        final tinyThumb = JpegFixtureGenerator.generateSceneJpeg(
          seed: 4,
          width: 320,
          height: 240,
        );
        final hiResJpeg = JpegFixtureGenerator.generateSceneJpeg(
          seed: 4,
          width: 1280,
          height: 960,
        );
        final item = CameraMediaItem(
          id: 'img_1',
          storageId: 'slot1',
          storageLabel: 'SD 卡 1',
          filename: 'DSC_0100.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: hiResJpeg.length,
        );
        final session = _FilterTestCameraSession(
          items: [item],
          previewBytes: tinyThumb,
          fullBytes: hiResJpeg,
          connectionKind: CameraConnectionKind.wifiPtpIp,
        );
        final cam = CameraSessionController(
          simulatorStarter: (_) async => session,
        );
        addTearDown(cam.dispose);
        await cam.connectBrandSimulator(CameraBrand.nikon);

        final feedback = await cam.saveFilteredExportToGallery(
          item: item,
          style: WatermarkStyle.none,
          filterPreset: BuiltInFilterPresets.original,
        );
        expect(session.downloadMediaCalls, 1);
        expect(feedback, contains('DSC_0100_export.jpg'));
      },
    );
  });

  group('MediaPreviewDialog -> GuestDrop watermark handoff, photographerCard preview & original-mode copy', () {
    const channel = MethodChannel('dev.shutterdrop.app/camera');

    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => null);
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    testWidgets(
      'MediaPreviewDialog and FullscreenPhotoViewer render photographerCard credit stamp in WatermarkPreviewFrame',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final jpeg = JpegFixtureGenerator.generateSceneJpeg(
          seed: 12,
          width: 320,
          height: 240,
        );
        final item = CameraMediaItem(
          id: 'p1',
          storageId: 'slot1',
          storageLabel: 'SD 卡 1',
          filename: 'DSC_0201.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: jpeg.length,
        );
        final cam = CameraSessionController(
          simulatorStarter: (_) async => _FilterTestCameraSession(
            items: [item],
            previewBytes: jpeg,
          ),
        );
        final flt = FilterLibraryController();
        addTearDown(() {
          cam.dispose();
          flt.dispose();
        });
        await cam.connectBrandSimulator(CameraBrand.nikon);

        const card = PhotographerCard(
          enabled: true,
          displayName: '西陵快门',
          handle: '@xiling',
          stampOnWatermarkFrame: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildShutterDropTheme(),
            home: Scaffold(
              body: MediaPreviewDialog(
                item: item,
                controller: cam,
                filterController: flt,
                onQueuedDownload: () {},
                photographerCard: card,
                photographerCardEnabled: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Select classicWhite watermark frame and verify credit stamp appears in MediaPreviewDialog.
        final classicChip = find.byKey(const Key('wm_classicWhite'));
        await tester.ensureVisible(classicChip);
        await tester.tap(classicChip);
        await tester.pumpAndSettle();

        final previewFrame = tester.widget<WatermarkPreviewFrame>(
          find.byType(WatermarkPreviewFrame),
        );
        expect(previewFrame.photographerCard, card);
        expect(find.text(card.watermarkCreditText), findsOneWidget);

        // Expand into FullscreenPhotoViewer and verify photographerCard is threaded there too.
        final expandBtn = find.byKey(const Key('btn_darkroom_expand_fullscreen'));
        await tester.ensureVisible(expandBtn);
        await tester.tap(expandBtn);
        await tester.pumpAndSettle();

        expect(find.byType(FullscreenPhotoViewer), findsOneWidget);
        final fullscreenFrames = tester
            .widgetList<WatermarkPreviewFrame>(find.byType(WatermarkPreviewFrame))
            .toList(growable: false);
        expect(fullscreenFrames.last.photographerCard, card);
      },
    );

    testWidgets(
      'MediaPreviewDialog passes selected WatermarkStyle (classicWhite and explicit none) into GuestDropScreen & GuestDropController',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final jpeg = JpegFixtureGenerator.generateSceneJpeg(
          seed: 22,
          width: 240,
          height: 160,
        );
        final item = CameraMediaItem(
          id: 'p2',
          storageId: 'slot1',
          storageLabel: 'SD 卡 1',
          filename: 'DSC_0202.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: jpeg.length,
        );
        final cam = CameraSessionController(
          simulatorStarter: (_) async => _FilterTestCameraSession(
            items: [item],
            previewBytes: jpeg,
          ),
        );
        final flt = FilterLibraryController();
        final uploadedPhotos = <List<({String filename, Uint8List bytes})>>[];
        final gd = GuestDropController(
          cloudUploader: ({
            required relayBaseUrl,
            required photos,
            required photographerCard,
            required ttlMinutes,
          }) async {
            uploadedPhotos.add(
              photos
                  .map(
                    (p) => (
                      filename: p.filename,
                      bytes: p.hasDiskFile
                          ? File(p.filePath!).readAsBytesSync()
                          : Uint8List.fromList(p.bytes),
                    ),
                  )
                  .toList(growable: false),
            );
            return CloudDropUploadResult(
              token: 'tok',
              shareUrl: 'https://d.tmpfile.link/public/tok/a.jpg',
              expiresAt: DateTime.now().add(const Duration(minutes: 60)),
              photoLinks: photos
                  .map(
                    (p) => GuestDropShareLink(
                      filename: p.filename,
                      url: 'https://d.tmpfile.link/public/tok/${p.filename}',
                    ),
                  )
                  .toList(growable: false),
            );
          },
        );
        addTearDown(() {
          cam.dispose();
          flt.dispose();
          gd.dispose();
        });
        await cam.connectBrandSimulator(CameraBrand.nikon);

        // Case A: User selects classicWhite in MediaPreviewDialog while gd default is none.
        WatermarkStyle? capturedStyle;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildShutterDropTheme(),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: TextButton(
                    key: const Key('open_dialog'),
                    onPressed: () {
                      showDialog<void>(
                        context: ctx,
                        useSafeArea: false,
                        builder: (_) => MediaPreviewDialog(
                          item: item,
                          controller: cam,
                          filterController: flt,
                          onQueuedDownload: () {},
                          onOpenGuestDropWithWatermark: (_, style) {
                            capturedStyle = style;
                          },
                        ),
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('open_dialog')));
        await tester.pumpAndSettle();

        final classicChip = find.byKey(const Key('wm_classicWhite'));
        await tester.ensureVisible(classicChip);
        await tester.tap(classicChip);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('btn_graded_actions')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('btn_preview_guest_drop')));
        await tester.pumpAndSettle();

        expect(capturedStyle, WatermarkStyle.classicWhite);

        // Launch GuestDropScreen with initialWatermarkStyleOverride = classicWhite.
        // Run startDropFromMedia inside tester.runAsync so dart:ui Skia image codecs
        // execute in the real async zone rather than FakeAsync.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildShutterDropTheme(),
            home: GuestDropScreen(
              cameraController: cam,
              filterController: flt,
              guestDropController: gd,
              initialItems: [item],
              autoStart: false,
              initialWatermarkStyleOverride: capturedStyle,
              onGoConnect: () {},
              onGoGallery: () {},
            ),
          ),
        );
        await tester.pump();
        final startedA = await tester.runAsync(
          () => gd.startDropFromMedia(
            items: [item],
            cam: cam,
            filters: flt,
          ),
        );
        expect(startedA, isTrue);
        await tester.pump(const Duration(milliseconds: 300));

        expect(gd.effectiveWatermarkStyle, WatermarkStyle.classicWhite);
        expect(gd.watermarkStyle, WatermarkStyle.none);
        await tester.tap(find.byKey(const Key('btn_appbar_filter_tune')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining('经典白边'), findsAtLeastNWidgets(1));
        expect(uploadedPhotos.length, 1);
        final framedPhoto = uploadedPhotos.last.first;
        expect(framedPhoto.filename, contains('_drop.'));
        final framedDecoded =
            await tester.runAsync(() => _decodeRgba(framedPhoto.bytes));
        expect(framedDecoded!.height, greaterThan(160));

        // Case B: gd default is nikonOfficial, user leaves none in MediaPreviewDialog -> GuestDrop must honor explicit none!
        await tester.runAsync(() => gd.destroySession());
        await tester.pump();
        gd.setWatermarkStyle(WatermarkStyle.nikonOfficial);
        capturedStyle = null;
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('case_b_dialog_app'),
            theme: buildShutterDropTheme(),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: TextButton(
                    key: const Key('open_dialog_b'),
                    onPressed: () {
                      showDialog<void>(
                        context: ctx,
                        useSafeArea: false,
                        builder: (_) => MediaPreviewDialog(
                          item: item,
                          controller: cam,
                          filterController: flt,
                          onQueuedDownload: () {},
                          onOpenGuestDropWithWatermark: (_, style) {
                            capturedStyle = style;
                          },
                        ),
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('open_dialog_b')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('btn_graded_actions')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('btn_preview_guest_drop')));
        await tester.pumpAndSettle();
        expect(capturedStyle, WatermarkStyle.none);

        gd.clearSessionOverrides();
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('case_b_drop_app'),
            theme: buildShutterDropTheme(),
            home: GuestDropScreen(
              cameraController: cam,
              filterController: flt,
              guestDropController: gd,
              initialItems: [item],
              autoStart: false,
              initialWatermarkStyleOverride: capturedStyle,
              onGoConnect: () {},
              onGoGallery: () {},
            ),
          ),
        );
        await tester.pump();
        final startedB = await tester.runAsync(
          () => gd.startDropFromMedia(
            items: [item],
            cam: cam,
            filters: flt,
          ),
        );
        expect(startedB, isTrue);
        await tester.pump(const Duration(milliseconds: 300));

        expect(gd.effectiveWatermarkStyle, WatermarkStyle.none);
        expect(gd.watermarkStyle, WatermarkStyle.nikonOfficial);
        await tester.tap(find.byKey(const Key('btn_appbar_filter_tune')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining('无水印'), findsAtLeastNWidgets(1));
        expect(uploadedPhotos.length, 2);
        final unframedPhoto = uploadedPhotos.last.first;
        expect(unframedPhoto.filename, 'DSC_0202.jpg');
        final unframedDecoded =
            await tester.runAsync(() => _decodeRgba(unframedPhoto.bytes));
        expect(unframedDecoded!.height, 160);

        await tester.runAsync(() => gd.destroySession());
        await tester.pump();
      },
    );

    testWidgets(
      'GuestDropScreen in GuestDropQuality.original mode shows honest original copy and suppresses false frame-stamp claim',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final jpeg = JpegFixtureGenerator.generateSceneJpeg(
          seed: 44,
          width: 240,
          height: 160,
        );
        final item = CameraMediaItem(
          id: 'p3',
          storageId: 'slot1',
          storageLabel: 'SD 卡 1',
          filename: 'DSC_0203.NEF',
          mediaKind: MediaKind.raw,
          formatTag: 'NEF',
          sizeBytes: jpeg.length,
        );
        final cam = CameraSessionController(
          simulatorStarter: (_) async => _FilterTestCameraSession(
            items: [item],
            previewBytes: jpeg,
            fullBytes: jpeg,
          ),
        );
        final flt = FilterLibraryController();
        final gd = GuestDropController(
          cloudUploader: ({
            required relayBaseUrl,
            required photos,
            required photographerCard,
            required ttlMinutes,
          }) async {
            return CloudDropUploadResult(
              token: 'orig',
              shareUrl: 'https://d.tmpfile.link/public/orig/DSC_0203.NEF',
              expiresAt: DateTime.now().add(const Duration(minutes: 60)),
              photoLinks: const [
                GuestDropShareLink(
                  filename: 'DSC_0203.NEF',
                  url: 'https://d.tmpfile.link/public/orig/DSC_0203.NEF',
                ),
              ],
            );
          },
        );
        addTearDown(() {
          cam.dispose();
          flt.dispose();
          gd.dispose();
        });
        await cam.connectBrandSimulator(CameraBrand.nikon);
        gd.setWatermarkStyle(WatermarkStyle.classicWhite);
        gd.setDefaultQuality(GuestDropQuality.original, persist: false);
        await gd.updatePhotographerCard(
          const PhotographerCard(
            enabled: true,
            displayName: '西陵快门',
            platform: '小红书',
            handle: '@xiling',
            stampOnWatermarkFrame: true,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildShutterDropTheme(),
            home: GuestDropScreen(
              cameraController: cam,
              filterController: flt,
              guestDropController: gd,
              initialItems: [item],
              autoStart: false,
              onGoConnect: () {},
              onGoGallery: () {},
            ),
          ),
        );
        await tester.pump();
        final startedOrig = await tester.runAsync(
          () => gd.startDropFromMedia(
            items: [item],
            cam: cam,
            filters: flt,
          ),
        );
        expect(startedOrig, isTrue);
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('原片直传（不套滤镜与画框）'), findsOneWidget);
        expect(
          find.text('名片已印在画框上，对方保存的图里可见'),
          findsNothing,
        );
        expect(
          find.text('5G 快传原片不合成画框；名片显示在你的屏幕上'),
          findsOneWidget,
        );

        // Open options sheet and confirm honest original-mode copy there too.
        await tester.tap(find.byKey(const Key('btn_appbar_filter_tune')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('原片直传（不套滤镜与画框）'), findsAtLeastNWidgets(2));

        await tester.runAsync(() => gd.destroySession());
        await tester.pump();
      },
    );
  });
}
