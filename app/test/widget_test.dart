import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';
import 'package:shutterdrop_app/main.dart';
import 'package:shutterdrop_app/src/share/exif_watermark_renderer.dart';
import 'package:shutterdrop_app/src/share/photo_filter_engine.dart';
import 'package:shutterdrop_app/src/state/app_update_service.dart';
import 'package:shutterdrop_app/src/state/ble_gps_controller.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';
import 'package:shutterdrop_app/src/state/filter_library_controller.dart';
import 'package:shutterdrop_app/src/state/theme_mode_controller.dart';
import 'package:shutterdrop_app/src/theme/shutterdrop_theme.dart';
import 'package:shutterdrop_app/src/ui/app_update_sheet.dart';
import 'package:shutterdrop_app/src/ui/ble_gps_screen.dart';
import 'package:shutterdrop_app/src/ui/fullscreen_photo_viewer.dart';
import 'package:shutterdrop_app/src/ui/media_preview_dialog.dart';
import 'package:shutterdrop_app/src/ui/shell_sheets.dart';
import 'package:shutterdrop_app/src/ui/widgets/optical_craft_widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const nativeChannel = MethodChannel('dev.shutterdrop.app/camera');
  final recordedNativeCalls = <MethodCall>[];
  Future<Object?> Function(MethodCall call)? nativeCallOverride;

  setUp(() {
    recordedNativeCalls.clear();
    nativeCallOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async {
      recordedNativeCalls.add(call);
      if (nativeCallOverride != null) {
        return nativeCallOverride!(call);
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
  });

  test('ExifWatermarkRenderer generates valid PNGs for all preset styles',
      () async {
    const exif = CameraExifInfo(
      make: 'HASSELBLAD',
      model: 'X2D 100C',
      lensModel: 'XCD 55V f/2.5',
      focalLength: '55mm',
      aperture: 'f/2.5',
      shutterSpeed: '1/1000s',
      iso: 64,
    );
    final jpeg = JpegFixtureGenerator.generateSceneJpeg(
      seed: 5,
      width: 240,
      height: 160,
      exif: exif,
    );

    expect(
      WatermarkStyle.values,
      const [
        WatermarkStyle.none,
        WatermarkStyle.nikonOfficial,
        WatermarkStyle.classicWhite,
        WatermarkStyle.darkFilm,
        WatermarkStyle.minimalBadge,
      ],
    );

    for (final style in [
      WatermarkStyle.nikonOfficial,
      WatermarkStyle.classicWhite,
      WatermarkStyle.darkFilm,
      WatermarkStyle.minimalBadge,
    ]) {
      final png = await ExifWatermarkRenderer.renderCompositePng(
        sourceImageBytes: jpeg,
        style: style,
        brand: style == WatermarkStyle.nikonOfficial
            ? CameraBrand.nikon
            : CameraBrand.hasselblad,
        filename: style == WatermarkStyle.nikonOfficial
            ? 'DSC_0406_BKP.JPG'
            : 'B000101.3FR',
        exif: exif,
      );
      expect(png.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47],
          reason: '$style PNG magic');
    }

    // Verify Nikon Official PNG has pure white #FFFFFF frame & Nikon yellow #FFE600 badge pixels
    const nikonExif = CameraExifInfo(
      make: 'NIKON CORPORATION',
      model: 'NIKON Z 5',
      lensModel: 'NIKKOR Z 35mm f/1.8 S',
      focalLength: '35mm',
      aperture: 'f/4',
      shutterSpeed: '1/640s',
      iso: 100,
    );
    final nikonPng = await ExifWatermarkRenderer.renderCompositePng(
      sourceImageBytes: jpeg,
      style: WatermarkStyle.nikonOfficial,
      brand: CameraBrand.nikon,
      filename: 'DSC_0406_BKP.JPG',
      exif: nikonExif,
    );
    final nikonCompleter = Completer<ui.Image>();
    ui.decodeImageFromList(nikonPng, nikonCompleter.complete);
    final nikonImg = await nikonCompleter.future;
    final nikonRgba =
        await nikonImg.toByteData(format: ui.ImageByteFormat.rawRgba);
    final nikonW = nikonImg.width;
    final nikonH = nikonImg.height;
    nikonImg.dispose();
    expect(nikonRgba, isNotNull);
    expect(nikonRgba!.getUint8(0), 0xFF);
    expect(nikonRgba.getUint8(1), 0xFF);
    expect(nikonRgba.getUint8(2), 0xFF);

    var yellowPixels = 0;
    for (var i = 0; i < nikonW * nikonH * 4; i += 4) {
      final r = nikonRgba.getUint8(i);
      final g = nikonRgba.getUint8(i + 1);
      final b = nikonRgba.getUint8(i + 2);
      if (r >= 0xF5 && g >= 0xDC && g <= 0xEE && b <= 0x18) {
        yellowPixels++;
      }
    }
    expect(
      yellowPixels,
      greaterThan(25),
      reason: 'Nikon Official watermark PNG must contain #FFE600 badge pixels',
    );

    final plain = await ExifWatermarkRenderer.renderCompositePng(
      sourceImageBytes: jpeg,
      style: WatermarkStyle.none,
      brand: CameraBrand.hasselblad,
      filename: 'B000101.3FR',
      exif: exif,
    );
    expect(plain, jpeg);
  });

  test('CameraSessionController supports Hasselblad simulator & star pick',
      () async {
    final cam = CameraSessionController();
    await cam.init();

    expect(await cam.connectBrandSimulator(CameraBrand.hasselblad), isTrue);
    expect(cam.activeBrand, CameraBrand.hasselblad);
    expect(cam.storages.map((s) => s.label), contains('内置 1TB SSD'));
    expect(cam.mediaFilter, MediaFilter.jpeg);
    expect(
      cam.filteredMedia.every((m) => m.mediaKind == MediaKind.jpeg),
      isTrue,
    );

    cam.setMediaFilter(MediaFilter.raw);
    final raw3fr = cam.filteredMedia.firstWhere((m) => m.formatTag == '3FR');
    await cam.togglePick(raw3fr);
    expect(cam.isPicked(raw3fr), isTrue);

    final preview = await cam.fetchInstantPreview(raw3fr);
    expect(preview, isNotNull);
    expect(preview!.exif?.model, 'X2D 100C');

    cam.enqueueItems([raw3fr]);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(cam.completedTransferCount, 1);

    await cam.disconnect();
    cam.dispose();
  });

  test('formatCleanCameraModel deduplicates adjacent brand tokens safely', () {
    expect(
      formatCleanCameraModel('Nikon NIKON Z 5', CameraBrand.nikon),
      'NIKON Z 5',
    );
    expect(
      formatCleanCameraModel('Hasselblad X2D 100C', CameraBrand.hasselblad),
      'Hasselblad X2D 100C',
    );
    expect(
      formatCleanCameraModel('  ', CameraBrand.nikon),
      'NIKON',
    );
  });

  testWidgets(
      'Editorial 2-tab minimal UI: hides GuestDrop/brand-chips/QR/FTP, 2-step pairing sheet, Light/Dark theme switch',
      (tester) async {
    for (final size in const [Size(360, 640), Size(390, 844)]) {
      await tester.binding.setSurfaceSize(size);
      final cam = CameraSessionController();
      final ble = BleGpsController();
      final themeCtrl = ThemeModeController();

      await tester.pumpWidget(
        ShutterDropApp(
          cameraController: cam,
          bleController: ble,
          themeModeController: themeCtrl,
          enableDeveloperTools: false,
        ),
      );
      await tester.pumpAndSettle();

      // 1. Strictly 2 tabs ('相机' / '照片'), ZERO GuestDrop / 5-brand home strip / Debug tools
      expect(find.text('ShutterDrop'), findsOneWidget);
      expect(find.text('相机'), findsOneWidget);
      expect(find.text('照片'), findsOneWidget);
      expect(find.text('送图'), findsNothing);
      expect(find.byKey(const Key('brand_chip_nikon')), findsNothing);
      expect(find.byKey(const Key('btn_open_debug_tools')), findsNothing);

      // Unpaired Editorial Magazine cover shows '添加相机'
      expect(find.byKey(const Key('card_my_camera_hero')), findsOneWidget);
      expect(find.text('连接你的相机'), findsOneWidget);
      expect(find.byKey(const Key('btn_guided_pair_camera')), findsOneWidget);

      // 2. Tap '添加相机' -> Step 1 Brand Selector -> tap '索尼' -> Step 2 Guided Pairing
      await tester.tap(find.byKey(const Key('btn_guided_pair_camera')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sheet_camera_pairing')), findsOneWidget);
      expect(find.text('选择你的相机品牌'), findsOneWidget);
      expect(find.byKey(const Key('pairing_brand_nikon')), findsOneWidget);
      expect(find.byKey(const Key('pairing_brand_sony')), findsOneWidget);

      await tester.tap(find.byKey(const Key('pairing_brand_sony')));
      await tester.pumpAndSettle();
      expect(find.text('配对索尼相机'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const Key('btn_pairing_rescan')),
        120,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('sheet_camera_pairing')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.byKey(const Key('btn_pairing_rescan')), findsOneWidget);

      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      // 3. Open Settings: ZERO QR / FTP / Wi-Fi panel, has Light/Dark/System ThemeMode switcher
      await tester.tap(find.byKey(const Key('btn_open_settings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('row_camera_qr_connect')), findsNothing);
      expect(find.byKey(const Key('btn_start_ftp_receiver')), findsNothing);
      expect(find.byKey(const Key('row_open_wifi_panel')), findsNothing);
      expect(find.byKey(const Key('theme_mode_dark')), findsOneWidget);
      expect(find.byKey(const Key('theme_mode_light')), findsOneWidget);

      await tester.tap(find.byKey(const Key('theme_mode_dark')));
      await tester.pumpAndSettle();
      expect(themeCtrl.themeMode, ThemeMode.dark);
      final darkApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(darkApp.themeMode, ThemeMode.dark);
      // Verify open Settings bottom sheet dynamically switches its own canvas color to Dark (P0 fix)
      final sheetScaffold = find.byType(EditorialModalSheetScaffold);
      expect(sheetScaffold, findsOneWidget);
      final sheetDecorated = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: sheetScaffold,
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      expect(
        (sheetDecorated.decoration as BoxDecoration).color,
        ShutterDropPalette.dark.canvas,
      );

      await tester.tap(find.byKey(const Key('theme_mode_light')));
      await tester.pumpAndSettle();
      expect(themeCtrl.themeMode, ThemeMode.light);
      final sheetDecoratedLight = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: sheetScaffold,
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      expect(
        (sheetDecoratedLight.decoration as BoxDecoration).color,
        ShutterDropPalette.light.canvas,
      );

      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      // 4. Switch to Photos empty state -> verify ContactSheetEmptyArtwork spans full card width (not 0px)
      await tester.tap(find.text('照片'));
      await tester.pumpAndSettle();
      final contactArtwork = find.byType(ContactSheetEmptyArtwork);
      expect(contactArtwork, findsOneWidget);
      final artworkSize = tester.getSize(contactArtwork);
      expect(artworkSize.width, greaterThanOrEqualTo(240));
      expect(artworkSize.height, 108);

      await tester.runAsync(() => cam.disconnect());
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      cam.dispose();
      ble.dispose();
      themeCtrl.dispose();
    }
  });

  testWidgets(
      'Hasselblad .3FR preview + watermark download, power-off wakeup, and BLE companion diagnostics in Debug mode',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    final cam = CameraSessionController();
    final ble = BleGpsController();

    await tester.pumpWidget(
      ShutterDropApp(
        cameraController: cam,
        bleController: ble,
        enableDeveloperTools: true,
      ),
    );
    await tester.pumpAndSettle();

    Future<void> openDebugTools() async {
      await tester.tap(find.byKey(const Key('btn_open_settings')));
      await tester.pumpAndSettle();
      final devRow = find.byKey(const Key('btn_open_debug_tools'));
      final settingsScroll = find.descendant(
        of: find.byType(ShellSettingsSheet),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        devRow,
        240,
        scrollable: settingsScroll.first,
      );
      await tester.pumpAndSettle();
      await tester.tap(devRow);
      await tester.pumpAndSettle();
    }

    // 1. Open Developer Tools sheet (from Settings -> About) and connect Hasselblad X2D 100C simulator
    await openDebugTools();

    expect(find.text('五品牌离线虚拟相机'), findsOneWidget);
    final hasselbladBtn = find.byKey(const Key('btn_sim_hasselblad'));
    await Scrollable.ensureVisible(
      tester.element(hasselbladBtn),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(hasselbladBtn);
    await tester.pumpAndSettle();

    // Default gallery view only shows JPEGs; switch to RAW capsule at the back to inspect .3FR
    expect(find.text('B000101.JPG'), findsOneWidget);
    expect(find.text('B000101.3FR'), findsNothing);
    final rawCapsule1 = find.byKey(const Key('filter_capsule_raw'));
    await Scrollable.ensureVisible(tester.element(rawCapsule1));
    await tester.pumpAndSettle();
    await tester.tap(rawCapsule1);
    await tester.pumpAndSettle();
    expect(find.text('B000101.3FR'), findsOneWidget);

    // 2. Tap .3FR -> opens FullscreenPhotoViewer -> tap 调色 / 画框 -> switch watermark preset -> download original
    await tester.tap(find.text('B000101.3FR'));
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenPhotoViewer), findsOneWidget);
    await tester.tap(find.byKey(const Key('btn_fullscreen_open_darkroom')));
    await tester.pumpAndSettle();

    expect(find.text('3FR 内嵌高清预览'), findsOneWidget);
    expect(find.byKey(const Key('btn_graded_actions')), findsOneWidget);
    final wmDarkFilm = find.byKey(const Key('wm_darkFilm'));
    await tester.ensureVisible(wmDarkFilm);
    await tester.pumpAndSettle();
    await tester.tap(wmDarkFilm);
    await tester.pumpAndSettle();
    expect(find.text('SHUTTERDROP'), findsOneWidget);

    final dlOrigBtn = find.byKey(const Key('btn_download_original'));
    await tester.ensureVisible(dlOrigBtn);
    await tester.pumpAndSettle();
    await tester.tap(dlOrigBtn);
    for (var i = 0; i < 40 && !cam.isTransferred(cam.allMedia.first); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    // Stays in preview and button shows ✓ 原片已导入
    expect(find.text('✓ 原片已导入'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭预览'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_fullscreen_close')));
    await tester.pumpAndSettle();

    // Unified TransferSheet now reachable from AppBar ⇅ button
    await tester.tap(find.byKey(const Key('btn_open_transfers')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('sheet_transfer_progress')), findsOneWidget);
    expect(find.textContaining('B000101.3FR'), findsWidgets);

    await tester.tap(find.byKey(const Key('btn_transfer_done_close')));
    await tester.pumpAndSettle();

    // 3. Switch back to 相机 tab -> trigger Simulated Power-Off Wake -> verify 休眠相机
    await tester.tap(find.text('相机'));
    await tester.pumpAndSettle();
    await openDebugTools();
    final powerOffBtn = find.byKey(const Key('btn_sim_power_off_wake'));
    await tester.ensureVisible(powerOffBtn);
    await tester.pumpAndSettle();
    await tester.tap(powerOffBtn);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(cam.isConnected, isTrue);
    expect(cam.isPowerOffSession, isTrue);
    expect(
      ble.logs.any((l) => l.note.contains('BLE Wi-Fi high-speed wakeup')),
      isTrue,
    );

    await tester.tap(find.text('相机'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_remote_sleep')));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(cam.isPowerOffSession, isFalse);
    expect(cam.lastSleepNotice, isNotNull);

    // 4. Open BLE Companion from Developer Tools, disconnect power-off BLE link, then verify simulated pair + GPS push
    await openDebugTools();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_open_ble_gps')));
    await tester.pumpAndSettle();
    expect(find.text('蓝牙伴侣'), findsWidgets);
    if (ble.isConnected) {
      await tester.tap(find.byKey(const Key('btn_ble_disconnect')));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(const Key('btn_ble_sim_pair')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('btn_ble_scan')), findsNothing);
    expect(find.byKey(const Key('btn_ble_disconnect')), findsOneWidget);

    await tester.tap(find.byKey(const Key('btn_push_gps')));
    await tester.pumpAndSettle();
    expect(ble.logs.any((l) => l.note.contains('Simulated GEO push')), isTrue);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    await cam.disconnect();
    await tester.pumpAndSettle();
  });

  test(
      'PhotoFilterEngine & ExifWatermarkRenderer apply .cube LUT while keeping border clean',
      () async {
    const exif = CameraExifInfo(
      make: 'HASSELBLAD',
      model: 'X2D 100C',
      lensModel: 'XCD 55V',
      focalLength: '55mm',
      aperture: 'f/2.5',
      shutterSpeed: '1/1000s',
      iso: 64,
    );
    final jpeg = JpegFixtureGenerator.generateSceneJpeg(
      seed: 12,
      width: 160,
      height: 120,
      exif: exif,
    );
    final lut = CubeLut.parse(BuiltInFilterPresets.sampleTokyoCubeText());
    final lutPreset = ColorFilterPreset(
      id: 'test_lut',
      name: 'Tokyo Test',
      subtitle: '3D LUT',
      category: '自定义 LUT',
      isCustom: true,
      lut: lut,
    );

    final gradedOnly = await PhotoFilterEngine.renderFilteredPng(
      sourceImageBytes: jpeg,
      preset: lutPreset,
      intensity: 1.0,
    );
    expect(gradedOnly.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);

    final framedPng = await ExifWatermarkRenderer.renderCompositePng(
      sourceImageBytes: jpeg,
      style: WatermarkStyle.classicWhite,
      brand: CameraBrand.hasselblad,
      filename: 'B000101.3FR',
      exif: exif,
      filterPreset: lutPreset,
      filterIntensity: 0.85,
    );
    expect(framedPng.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);

    // Verify top-left corner pixel remains classicWhite (#FAFAFC), untinted by LUT.
    final c = Completer<ui.Image>();
    ui.decodeImageFromList(framedPng, c.complete);
    final uiImg = await c.future;
    final rgba = await uiImg.toByteData(format: ui.ImageByteFormat.rawRgba);
    uiImg.dispose();
    expect(rgba, isNotNull);
    expect(rgba!.getUint8(0), 0xFA);
    expect(rgba.getUint8(1), 0xFA);
    expect(rgba.getUint8(2), 0xFC);
  });

  testWidgets(
      'Filter Studio (45 presets, .xmp import, cross-brand calibration, original compare)',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    final cam = CameraSessionController();
    final filters = FilterLibraryController();
    final ble = BleGpsController();

    expect(BuiltInFilterPresets.all.length, 45);

    await tester.pumpWidget(
      ShutterDropApp(
        cameraController: cam,
        filterController: filters,
        bleController: ble,
        enableDeveloperTools: true,
      ),
    );
    await tester.pumpAndSettle();

    // Connect Hasselblad simulator via Settings -> Developer Tools
    await tester.tap(find.byKey(const Key('btn_open_settings')));
    await tester.pumpAndSettle();
    final devToolsRow = find.byKey(const Key('btn_open_debug_tools'));
    final settingsScroll = find.descendant(
      of: find.byType(ShellSettingsSheet),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      devToolsRow,
      240,
      scrollable: settingsScroll.first,
    );
    await tester.pumpAndSettle();
    await tester.tap(devToolsRow);
    await tester.pumpAndSettle();
    final hasselbladBtn = find.byKey(const Key('btn_sim_hasselblad'));
    await Scrollable.ensureVisible(
      tester.element(hasselbladBtn),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(hasselbladBtn);
    await tester.pumpAndSettle();

    // Switch to RAW capsule -> tap .3FR -> FullscreenPhotoViewer -> open Darkroom Studio
    final rawCapsule2 = find.byKey(const Key('filter_capsule_raw'));
    await Scrollable.ensureVisible(tester.element(rawCapsule2));
    await tester.pumpAndSettle();
    await tester.tap(rawCapsule2);
    await tester.pumpAndSettle();
    await tester.tap(find.text('B000101.3FR'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_fullscreen_open_darkroom')));
    await tester.pumpAndSettle();

    for (final key in [
      'cat_大师·拍景',
      'cat_大师·拍人',
      'cat_理光·徕卡',
      'cat_氛围电影',
      'cat_富士胶片',
      'cat_全部',
    ]) {
      final catFinder = find.byKey(Key(key));
      await tester.ensureVisible(catFinder);
      await tester.pumpAndSettle();
      await tester.tap(catFinder);
      await tester.pumpAndSettle();
    }

    final linksChip = find.byKey(const Key('flt_nature_by_links'));
    await tester.ensureVisible(linksChip);
    await tester.pumpAndSettle();
    await tester.tap(linksChip);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slider_filter_intensity')), findsOneWidget);
    expect(find.byKey(const Key('cross_brand_banner')), findsOneWidget);
    expect(find.byKey(const Key('switch_cross_brand_match')), findsOneWidget);

    await tester.tap(find.byKey(const Key('btn_compare_original')));
    await tester.pumpAndSettle();
    expect(find.text('原图对比'), findsOneWidget);
    await tester.tap(find.byKey(const Key('btn_compare_original')));
    await tester.pumpAndSettle();

    final importCubeBtn = find.byKey(const Key('btn_import_cube_in_preview'));
    await tester.ensureVisible(importCubeBtn);
    await tester.pumpAndSettle();
    await tester.tap(importCubeBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_import_sample_xmp')));
    await tester.runAsync(() async {
      for (var i = 0; i < 40 && filters.customPresets.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(filters.customPresets, isNotEmpty);

    await tester.tap(find.byTooltip('关闭预览'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_fullscreen_close')));
    await tester.pumpAndSettle();

    await tester.runAsync(() => cam.disconnect());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'MediaPreviewDialog pins 存原图 and 导出成片 cleanly inside 360x640 viewport without scrolling or GuestDrop clutter',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    final cam = CameraSessionController();
    final ble = BleGpsController();

    await tester.pumpWidget(
      ShutterDropApp(
        cameraController: cam,
        bleController: ble,
        enableDeveloperTools: true,
      ),
    );
    await tester.pumpAndSettle();

    await cam.connectBrandSimulator(CameraBrand.hasselblad);
    await tester.pumpAndSettle();
    await tester.tap(find.text('浏览照片'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('B000101.JPG'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_fullscreen_open_darkroom')));
    await tester.pumpAndSettle();

    final pinnedBar = find.byKey(const Key('preview_pinned_action_bar'));
    final gradedBtn = find.byKey(const Key('btn_graded_actions'));
    final dlBtn = find.byKey(const Key('btn_download_original'));
    expect(pinnedBar, findsOneWidget);
    expect(gradedBtn, findsOneWidget);
    expect(dlBtn, findsOneWidget);
    expect(find.text('成片 ···'), findsOneWidget);

    final gradedRect = tester.getRect(gradedBtn);
    final dlRect = tester.getRect(dlBtn);
    expect(gradedRect.top, greaterThanOrEqualTo(0));
    expect(gradedRect.bottom, lessThanOrEqualTo(640));
    expect(dlRect.bottom, lessThanOrEqualTo(640));

    await tester.runAsync(() => cam.disconnect());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'BleGpsScreen shows waiting-for-GPS state without fake coordinates and surfaces permission error',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    nativeCallOverride = (call) async {
      if (call.method == 'requestBlePermissions' ||
          call.method == 'requestLocationPermission') {
        return false;
      }
      return null;
    };

    final ble = BleGpsController();
    addTearDown(ble.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildShutterDropTheme(),
        home: Scaffold(
          body: BleGpsScreen(controller: ble),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(ble.hasRealLocationFix, isFalse);
    expect(find.text('等待获取真实 GPS 定位'), findsNWidgets(2));
    expect(find.textContaining('35°'), findsNothing);
    expect(find.textContaining('42.3'), findsNothing);

    await tester.tap(find.byKey(const Key('btn_ble_scan')));
    await tester.pumpAndSettle();
    expect(ble.isScanning, isFalse);
    expect(ble.lastError, isNotNull);
    expect(find.byKey(const Key('banner_ble_error')), findsOneWidget);
    expect(find.textContaining('蓝牙'), findsWidgets);

    await ble.pushGeoOnce();
    await tester.pumpAndSettle();
    expect(ble.lastPushTime, isNull);
    expect(ble.lastError, contains('定位权限'));
  });

  test(
      'CameraSessionController disconnect() and cancelSmartConnect() safely unbind Wi-Fi',
      () async {
    final cam = CameraSessionController();
    addTearDown(cam.dispose);

    expect(cam.isConnected, isFalse);
    recordedNativeCalls.clear();
    await cam.disconnect();
    expect(
      recordedNativeCalls.any((c) => c.method == 'unbindCameraWifi'),
      isTrue,
      reason: 'disconnect() must unbind camera Wi-Fi even when _session is null',
    );

    recordedNativeCalls.clear();
    await cam.cancelSmartConnect();
    expect(cam.isConnecting, isFalse);
    expect(cam.smartConnectStepMessage, isNull);
    expect(cam.statusError, '已取消连接');
    expect(
      recordedNativeCalls.any((c) => c.method == 'cancelWifiBind'),
      isTrue,
    );
    expect(
      recordedNativeCalls.any((c) => c.method == 'unbindCameraWifi'),
      isTrue,
    );
  });

  testWidgets(
      'AppUpdateSheet opens browser download URL in Light and Dark themes',
      (tester) async {
    String? openedUrl;
    final service = AppUpdateService(
      versionLoader: () async => '0.2.0',
      fetcher: (url, {required userAgent, timeout = const Duration(seconds: 10)}) async => {
        'tag_name': 'v0.2.1',
        'name': 'ShutterDrop v0.2.1',
        'html_url':
            'https://github.com/starlitxiling/shutterdrop/releases/tag/v0.2.1',
        'body': '新增应用内检查更新并支持跳转浏览器下载 APK',
        'assets': [
          {
            'name': 'ShutterDrop-v0.2.1-arm64.apk',
            'size': 9350000,
            'browser_download_url':
                'https://github.com/starlitxiling/shutterdrop/releases/download/v0.2.1/ShutterDrop-v0.2.1-arm64.apk',
          },
        ],
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildShutterDropDarkTheme(),
        home: Scaffold(
          body: AppUpdateSheet(
            updateService: service,
            openUrlHandler: (url) async {
              openedUrl = url;
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('发现新版本 v0.2.1'), findsOneWidget);
    expect(find.byKey(const Key('btn_open_update_download')), findsOneWidget);

    await tester.tap(find.byKey(const Key('btn_open_update_download')));
    await tester.pumpAndSettle();

    expect(
      openedUrl,
      'https://github.com/starlitxiling/shutterdrop/releases/download/v0.2.1/ShutterDrop-v0.2.1-arm64.apk',
    );
    expect(find.text('已在浏览器中打开下载链接'), findsOneWidget);
  });

  testWidgets(
      'Gallery checkbox & multi-select mode prevent accidental preview popup; preview defaults to no-watermark and supports Nikon Official frame',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    final cam = CameraSessionController();
    final ble = BleGpsController();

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

    expect(cam.filteredMedia.length, greaterThanOrEqualTo(2));
    final firstItem = cam.filteredMedia[0];
    final secondItem = cam.filteredMedia[1];

    // 1. Always-visible checkbox selects without opening MediaPreviewDialog
    final firstCheckbox = find.byKey(Key('tile_select_${firstItem.id}'));
    expect(firstCheckbox, findsOneWidget);
    await tester.tap(firstCheckbox);
    await tester.pumpAndSettle();

    expect(cam.selectedIds, contains(firstItem.id));
    expect(find.byType(MediaPreviewDialog), findsNothing);
    expect(find.text('已选 1 项'), findsOneWidget);
    expect(find.byKey(const Key('btn_batch_import_originals')), findsOneWidget);
    expect(find.byKey(const Key('btn_batch_guest_drop')), findsOneWidget);

    // 2. While selection is non-empty, tapping second photo body selects it
    await tester.tap(find.text(secondItem.filename));
    await tester.pumpAndSettle();
    expect(cam.selectedIds, containsAll([firstItem.id, secondItem.id]));
    expect(find.byType(MediaPreviewDialog), findsNothing);
    expect(find.text('已选 2 项'), findsOneWidget);

    // 3. Tapping ✕ exits multi-select mode and clears selection
    final toggleSelectBtn = find.byKey(const Key('btn_toggle_select_mode'));
    expect(find.text('全选未导入'), findsOneWidget);
    await tester.tap(toggleSelectBtn);
    await tester.pumpAndSettle();
    expect(cam.selectedIds, isEmpty);
    expect(find.text('全选未导入'), findsNothing);

    // 4. Explicit 多选 mode prevents accidental preview popup on tile tap
    await tester.tap(toggleSelectBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.text(firstItem.filename));
    await tester.pumpAndSettle();
    expect(cam.selectedIds, contains(firstItem.id));
    expect(find.byType(MediaPreviewDialog), findsNothing);

    await tester.tap(toggleSelectBtn);
    await tester.pumpAndSettle();
    expect(cam.selectedIds, isEmpty);

    // 5. Single tap opens FullscreenPhotoViewer first; 调色 / 画框 opens MediaPreviewDialog
    await tester.tap(find.text(firstItem.filename));
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenPhotoViewer), findsOneWidget);
    await tester.tap(find.byKey(const Key('btn_fullscreen_open_darkroom')));
    await tester.pumpAndSettle();
    expect(find.byType(MediaPreviewDialog), findsOneWidget);

    final previewFrameInitial = tester.widget<WatermarkPreviewFrame>(
      find.byType(WatermarkPreviewFrame),
    );
    expect(previewFrameInitial.style, WatermarkStyle.none);

    final wmNikonBtn = find.byKey(const Key('wm_nikonOfficial'));
    await tester.ensureVisible(wmNikonBtn);
    await tester.pumpAndSettle();
    await tester.tap(wmNikonBtn);
    await tester.pumpAndSettle();

    final previewFrameNikon = tester.widget<WatermarkPreviewFrame>(
      find.byType(WatermarkPreviewFrame),
    );
    expect(previewFrameNikon.style, WatermarkStyle.nikonOfficial);
    expect(find.textContaining('NIKON'), findsWidgets);

    await tester.tap(find.byTooltip('关闭预览'));
    await tester.pumpAndSettle();
    expect(find.byType(MediaPreviewDialog), findsNothing);
    await tester.tap(find.byKey(const Key('btn_fullscreen_close')));
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenPhotoViewer), findsNothing);

    await tester.runAsync(() => cam.disconnect());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'Native local RAW workflow: Nikon .NEF preview/EXIF/watermark, RAW original share sheet',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    final tempDir =
        Directory.systemTemp.createTempSync('shutterdrop_raw_test_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    const nikonExif = CameraExifInfo(
      make: 'NIKON CORPORATION',
      model: 'NIKON Z 5',
      lensModel: 'NIKKOR Z 35mm f/1.8 S',
      focalLength: '35mm',
      aperture: 'f/2',
      shutterSpeed: '1/500s',
      iso: 100,
    );
    final nefBytes = JpegFixtureGenerator.generateNefFixture(
      seed: 7,
      totalBytes: 64 * 1024,
      exif: nikonExif,
    );
    final nefFile = File('${tempDir.path}/DSC_9001.NEF');
    nefFile.writeAsBytesSync(nefBytes, flush: true);

    nativeCallOverride = (call) async {
      switch (call.method) {
        case 'getTempDirectory':
          return tempDir.path;
        case 'saveToGallery':
          return true;
        case 'shareFile':
          return true;
        default:
          return null;
      }
    };

    final cam = CameraSessionController(
      localFilePicker: () async => PickedLocalFile(
        filePath: nefFile.path,
        filename: 'DSC_9001.NEF',
        sizeBytes: nefBytes.length,
      ),
    );
    final filters = FilterLibraryController();
    final ble = BleGpsController();

    await tester.pumpWidget(
      ShutterDropApp(
        cameraController: cam,
        filterController: filters,
        bleController: ble,
      ),
    );
    await tester.pumpAndSettle();

    // 1. Gallery empty state exposes `从手机导入原片` sheet (no longer duplicated in Settings)
    await tester.tap(find.text('照片'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('btn_open_local_raw')), findsOneWidget);
    await tester.tap(find.byKey(const Key('btn_open_local_raw')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('row_local_import_gallery')), findsOneWidget);
    await tester.tap(find.byKey(const Key('row_local_import_gallery')));
    for (var i = 0;
        i < 40 && !cam.isConnected && cam.statusError == null;
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(cam.isConnected, isTrue);
    expect(cam.activeBrand, CameraBrand.nikon);
    expect(cam.cameraModel, 'NIKON Z 5');
    expect(find.text('DSC_9001.NEF'), findsOneWidget);

    // 2. Open preview -> FullscreenPhotoViewer -> 调色 / 画框 -> verify 'Nikon NEF 原生 RAW', EXIF, '存原片 · NEF', Nikon Official watermark
    await tester.tap(find.text('DSC_9001.NEF'));
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenPhotoViewer), findsOneWidget);
    await tester.tap(find.byKey(const Key('btn_fullscreen_open_darkroom')));
    await tester.pumpAndSettle();

    expect(find.text('Nikon NEF 原生 RAW'), findsOneWidget);
    expect(find.text('NEF 内嵌高清预览'), findsOneWidget);
    expect(find.text('存原片 · NEF'), findsOneWidget);
    expect(find.textContaining('35mm'), findsWidgets);

    final wmNikon = find.byKey(const Key('wm_nikonOfficial'));
    await tester.ensureVisible(wmNikon);
    await tester.pumpAndSettle();
    await tester.tap(wmNikon);
    await tester.pumpAndSettle();
    final previewFrameNikon = tester.widget<WatermarkPreviewFrame>(
      find.byType(WatermarkPreviewFrame),
    );
    expect(previewFrameNikon.style, WatermarkStyle.nikonOfficial);
    expect(find.textContaining('NIKON'), findsWidgets);

    // 3. Download original RAW -> stays in preview -> completes in Download/ShutterDrop -> test TransferSheet RAW share
    final dlBtn = find.byKey(const Key('btn_download_original'));
    await tester.ensureVisible(dlBtn);
    await tester.pumpAndSettle();
    await tester.tap(dlBtn);
    for (var i = 0; i < 60 && cam.completedTransferCount < 1; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(cam.completedTransferCount, 1);
    expect(cam.tasks.first.savedLocation, 'Download/ShutterDrop');
    expect(find.text('✓ 原片已导入'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭预览'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_fullscreen_close')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('btn_open_transfers')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Download/ShutterDrop'), findsOneWidget);

    recordedNativeCalls.clear();
    await tester.tap(find.byTooltip('分享').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('btn_share_raw_original')), findsOneWidget);
    expect(find.text('分享原格式 RAW (.NEF)'), findsOneWidget);
    expect(find.byKey(const Key('btn_share_raw_preview')), findsOneWidget);

    await tester.tap(find.byKey(const Key('btn_share_raw_original')));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pumpAndSettle();

    final shareCall = recordedNativeCalls.firstWhere(
      (c) => c.method == 'shareFile',
    );
    final shareArgs = Map<Object?, Object?>.from(shareCall.arguments as Map);
    expect(shareArgs['filePath'].toString(), endsWith('DSC_9001.NEF'));
    expect(shareArgs['mimeType'], 'image/x-nikon-nef');

    await tester.tap(find.byKey(const Key('btn_transfer_done_close')));
    await tester.pumpAndSettle();

    await tester.runAsync(() => cam.disconnect());
    await tester.pumpAndSettle();
  });
}
