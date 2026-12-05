import 'dart:async';
import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/main.dart';
import 'package:shutterdrop_app/src/share/exif_watermark_renderer.dart';
import 'package:shutterdrop_app/src/share/guest_drop_server.dart';
import 'package:shutterdrop_app/src/share/photo_filter_engine.dart';
import 'package:shutterdrop_app/src/state/app_update_service.dart';
import 'package:shutterdrop_app/src/state/ble_gps_controller.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';
import 'package:shutterdrop_app/src/state/filter_library_controller.dart';
import 'package:shutterdrop_app/src/state/guest_drop_controller.dart';
import 'package:shutterdrop_app/src/ui/app_update_sheet.dart';
import 'package:shutterdrop_app/src/ui/ble_gps_screen.dart';
import 'package:shutterdrop_app/src/theme/shutterdrop_theme.dart';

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
  test('ExifWatermarkRenderer generates valid PNGs for all preset styles', () async {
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

    for (final style in [
      WatermarkStyle.classicWhite,
      WatermarkStyle.darkFilm,
      WatermarkStyle.minimalBadge,
    ]) {
      final png = await ExifWatermarkRenderer.renderCompositePng(
        sourceImageBytes: jpeg,
        style: style,
        brand: CameraBrand.hasselblad,
        filename: 'B000101.3FR',
        exif: exif,
      );
      expect(png.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47], reason: '$style PNG magic');
    }

    final plain = await ExifWatermarkRenderer.renderCompositePng(
      sourceImageBytes: jpeg,
      style: WatermarkStyle.none,
      brand: CameraBrand.hasselblad,
      filename: 'B000101.3FR',
      exif: exif,
    );
    expect(plain, jpeg);
  });

  test('CameraSessionController supports all 5 brands, star pick, and FTP push', () async {
    final cam = CameraSessionController();
    await cam.init();

    // 1. Hasselblad X2D 100C
    expect(await cam.connectBrandSimulator(CameraBrand.hasselblad), isTrue);
    expect(cam.activeBrand, CameraBrand.hasselblad);
    expect(cam.storages.map((s) => s.label), contains('内置 1TB SSD'));

    final raw3fr = cam.filteredMedia.firstWhere((m) => m.formatTag == '3FR');
    await cam.togglePick(raw3fr);
    expect(cam.isPicked(raw3fr), isTrue);

    final preview = await cam.fetchInstantPreview(raw3fr);
    expect(preview, isNotNull);
    expect(preview!.exif?.model, 'X2D 100C');

    cam.enqueueItems([raw3fr]);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(cam.completedTransferCount, 1);

    // 2. Sony FTP Push simulation
    final pushed = await cam.simulateFtpPush(senderBrand: CameraBrand.sony);
    expect(pushed, isNotNull);
    expect(pushed!.filename, startsWith('DSC0'));

    await cam.disconnect();
    cam.dispose();
  });

  testWidgets('ShutterDrop full workflow: Hasselblad .3FR watermark share, Sony FTP push, BLE GPS',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    final cam = CameraSessionController(
      ftpStarter: () async => FtpPushSession(),
    );
    final ble = BleGpsController();

    await tester.pumpWidget(
      ShutterDropApp(
        cameraController: cam,
        bleController: ble,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('ShutterDrop'), findsOneWidget);

    // 1. Open More Connect Options sheet and connect Hasselblad X2D 100C simulator
    final moreRow = find.byKey(const Key('row_more_connect_options'));
    await tester.scrollUntilVisible(
      moreRow,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(moreRow),
      alignment: 0.4,
    );
    await tester.pumpAndSettle();
    expect(find.text('高级设置与更多方式'), findsOneWidget);
    await tester.tap(moreRow);
    await tester.pumpAndSettle();

    expect(find.text('五品牌离线虚拟相机'), findsOneWidget);
    final hasselbladBtn = find.byKey(const Key('btn_sim_hasselblad'));
    await Scrollable.ensureVisible(
      tester.element(hasselbladBtn),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(hasselbladBtn);
    await tester.pumpAndSettle();

    expect(find.text('内置 1TB SSD'), findsOneWidget);
    expect(find.text('B000101.3FR'), findsOneWidget);

    // 2. Open .3FR preview -> switch watermark preset -> download original (opens Transfers sheet)
    await tester.tap(find.text('B000101.3FR'));
    await tester.pumpAndSettle();

    expect(find.text('3FR 内嵌高清预览'), findsOneWidget);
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
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pumpAndSettle();
    expect(find.text('传输队列'), findsOneWidget);
    expect(find.textContaining('B000101.3FR'), findsWidgets);

    // Close Transfers modal bottom sheet
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    // 3. Switch back to Connect -> open More Connect Options sheet -> trigger Sony FTP Push
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    final ftpMoreRow = find.byKey(const Key('row_more_connect_options'));
    await tester.scrollUntilVisible(
      ftpMoreRow,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(ftpMoreRow),
      alignment: 0.4,
    );
    await tester.pumpAndSettle();
    await tester.tap(ftpMoreRow);
    await tester.pumpAndSettle();

    final ftpPushBtn = find.byKey(const Key('btn_sim_sony_ftp_push'));
    await Scrollable.ensureVisible(
      tester.element(ftpPushBtn),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(ftpPushBtn);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(cam.statusError, isNull);
    expect(cam.connectionKind, CameraConnectionKind.ftpReceiver);
    expect(find.byKey(const Key('btn_ftp_push_another')), findsOneWidget);

    // Close Transfers modal bottom sheet
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    // 4. Open BLE & GPS Companion sheet from AppBar and verify paired state
    await tester.tap(find.byKey(const Key('btn_open_ble_gps')));
    await tester.pumpAndSettle();
    expect(find.text('蓝牙伴侣'), findsWidgets);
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

  test('PhotoFilterEngine & ExifWatermarkRenderer apply .cube LUT while keeping border clean',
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
    final r = rgba!.getUint8(0);
    final g = rgba.getUint8(1);
    final b = rgba.getUint8(2);
    expect(r, 0xFA);
    expect(g, 0xFA);
    expect(b, 0xFC);
  });

  testWidgets('Filter Studio (.cube LUT + compare) & No-WeChat Guest Drop QR flow',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    final cam = CameraSessionController(
      ftpStarter: () async => FtpPushSession(),
    );
    final filters = FilterLibraryController();
    final guestDrop = GuestDropController(
      lanServerStarter: ({
        required photos,
        required photographerCard,
        required ttlMinutes,
        advertisedIp,
      }) async =>
          _InMemoryGuestDropHandle(
        token: 'demo99',
        shareUrl: 'http://172.20.10.1:8788/drop/demo99',
        port: 8788,
        expiresAt: DateTime.now().add(Duration(minutes: ttlMinutes)),
      ),
    );
    final ble = BleGpsController();

    await tester.pumpWidget(
      ShutterDropApp(
        cameraController: cam,
        filterController: filters,
        guestDropController: guestDrop,
        bleController: ble,
      ),
    );
    await tester.pumpAndSettle();

    // 0. Test 5-brand Power-Off BLE Wake-to-Wi-Fi Transfer -> Gallery -> Remote Sleep
    final powerOffBtn = find.byKey(const Key('btn_sim_power_off_wake'));
    await tester.ensureVisible(powerOffBtn);
    await tester.pumpAndSettle();
    await tester.tap(powerOffBtn);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(cam.isConnected, isTrue);
    expect(cam.isPowerOffSession, isTrue);
    expect(
      ble.logs.any((l) => l.note.contains('BLE Wi-Fi high-speed wakeup')),
      isTrue,
    );
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(16, 220), const Offset(0, 720));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(16, 220), const Offset(0, 500));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_remote_sleep')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(cam.isPowerOffSession, isFalse);
    expect(cam.lastSleepNotice, isNotNull);
    expect(find.byKey(const Key('banner_sleep_notice')), findsOneWidget);

    // 1. Open More Connect Options sheet and connect Hasselblad simulator
    final moreRow = find.byKey(const Key('row_more_connect_options'));
    await tester.scrollUntilVisible(
      moreRow,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(moreRow),
      alignment: 0.4,
    );
    await tester.pumpAndSettle();
    await tester.tap(moreRow);
    await tester.pumpAndSettle();

    final hasselbladBtn = find.byKey(const Key('btn_sim_hasselblad'));
    await Scrollable.ensureVisible(
      tester.element(hasselbladBtn),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(hasselbladBtn);
    await tester.pumpAndSettle();

    // 2. Open .3FR preview -> switch to Fuji category -> select Nature by Links -> verify Cross-Brand banner -> import .xmp
    await tester.tap(find.text('B000101.3FR'));
    await tester.pumpAndSettle();

    final masterLandscapeCat = find.byKey(const Key('cat_大师·拍景'));
    await tester.ensureVisible(masterLandscapeCat);
    await tester.pumpAndSettle();
    await tester.tap(masterLandscapeCat);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('flt_master_wkw')), findsOneWidget);

    final masterPortraitCat = find.byKey(const Key('cat_大师·拍人'));
    await tester.ensureVisible(masterPortraitCat);
    await tester.pumpAndSettle();
    await tester.tap(masterPortraitCat);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('flt_master_hamada')), findsOneWidget);

    final fujiCat = find.byKey(const Key('cat_富士胶片'));
    await tester.ensureVisible(fujiCat);
    await tester.pumpAndSettle();
    await tester.tap(fujiCat);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('flt_fuji_classic_neg')), findsOneWidget);

    final allCat = find.byKey(const Key('cat_全部'));
    await tester.ensureVisible(allCat);
    await tester.pumpAndSettle();
    await tester.tap(allCat);
    await tester.pumpAndSettle();

    final linksChip = find.byKey(const Key('flt_nature_by_links'));
    await tester.ensureVisible(linksChip);
    await tester.pumpAndSettle();
    await tester.tap(linksChip);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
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

    // 3. Launch Guest Drop QR right from preview
    final guestDropBtn = find.byKey(const Key('btn_preview_guest_drop'));
    await tester.ensureVisible(guestDropBtn);
    await tester.pumpAndSettle();
    await tester.tap(guestDropBtn);
    for (var i = 0;
        i < 40 && !guestDrop.hasActiveSession && guestDrop.lastError == null;
        i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(guestDrop.lastError, isNull);
    expect(guestDrop.hasActiveSession, isTrue);
    expect(find.byKey(const Key('guest_drop_qr_view')), findsOneWidget);
    // Secondary setup card must be collapsed under ExpansionTile while active
    expect(find.byKey(const Key('tile_guest_drop_reconfigure')), findsOneWidget);
    expect(find.byKey(const Key('switch_photographer_card')), findsNothing);

    // Toggle Hotspot Wi-Fi QR and back
    final wifiQrBtn = find.byKey(const Key('btn_toggle_wifi_qr'));
    await tester.ensureVisible(wifiQrBtn);
    await tester.pumpAndSettle();
    await tester.tap(wifiQrBtn);
    await tester.pumpAndSettle();
    expect(find.textContaining('WIFI:T:'), findsOneWidget);
    await tester.tap(wifiQrBtn);
    await tester.pumpAndSettle();

    // Simulate pickup & expand collapsed reconfiguration tile to enable Photographer Card
    final simPickupBtn = find.byKey(const Key('btn_sim_guest_pickup'));
    await tester.ensureVisible(simPickupBtn);
    await tester.pumpAndSettle();
    await tester.tap(simPickupBtn);
    await tester.pumpAndSettle();
    expect(find.text('已访问 1 次'), findsOneWidget);
    expect(find.text('已保存 1 次'), findsOneWidget);

    final reconfigureTile = find.byKey(const Key('tile_guest_drop_reconfigure'));
    await tester.scrollUntilVisible(
      reconfigureTile,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(reconfigureTile);
    await tester.pumpAndSettle();

    final cardSwitch = find.byKey(const Key('switch_photographer_card'));
    await tester.scrollUntilVisible(
      cardSwitch,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(cardSwitch);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('input_card_handle')), findsOneWidget);

    // Scroll back to top of GuestDropScreen and destroy drop session
    await tester.dragFrom(const Offset(16, 220), const Offset(0, 520));
    await tester.pumpAndSettle();
    final destroyBtn = find.byKey(const Key('btn_destroy_guest_drop'));
    await tester.ensureVisible(destroyBtn);
    await tester.pumpAndSettle();
    await tester.tap(destroyBtn);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('guest_drop_qr_view')), findsNothing);

    await tester.runAsync(() => cam.disconnect());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'SnapBridge-style Hero Connect CTA, Power-Off Guide & CameraQrScanSheet render and parse cleanly',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    final cam = CameraSessionController(
      ftpStarter: () async => FtpPushSession(),
    );
    final ble = BleGpsController();

    await tester.pumpWidget(
      ShutterDropApp(
        cameraController: cam,
        bleController: ble,
      ),
    );
    await tester.pumpAndSettle();

    // 1. Hero Card + primary 1-tap "下载照片" CTA & 5 brand capsules
    expect(find.byKey(const Key('card_my_camera_hero')), findsOneWidget);
    expect(find.text('我的相机'), findsOneWidget);
    expect(find.byKey(const Key('btn_smart_download_photos')), findsOneWidget);
    expect(find.text('下载照片'), findsOneWidget);
    expect(find.byKey(const Key('btn_sim_power_off_wake')), findsOneWidget);

    expect(find.byKey(const Key('brand_chip_nikon')), findsOneWidget);
    expect(find.byKey(const Key('brand_chip_hasselblad')), findsOneWidget);
    expect(find.byKey(const Key('brand_chip_sony')), findsOneWidget);
    expect(find.byKey(const Key('brand_chip_canon')), findsOneWidget);
    expect(find.byKey(const Key('brand_chip_fujifilm')), findsOneWidget);

    // Switch to Sony brand capsule and verify Power-Off Guide sheet updates
    await tester.tap(find.byKey(const Key('brand_chip_sony')));
    await tester.pumpAndSettle();
    expect(find.textContaining('附近索尼相机热点'), findsOneWidget);

    final guideRow = find.byKey(const Key('row_power_off_guide'));
    await tester.ensureVisible(guideRow);
    await tester.pumpAndSettle();
    await tester.tap(guideRow);
    await tester.pumpAndSettle();
    expect(find.text('索尼关机唤醒设置引导'), findsOneWidget);
    expect(find.byKey(const Key('btn_ble_wake_connect')), findsOneWidget);
    final closeGuideBtn = find.text('关闭');
    await Scrollable.ensureVisible(
      tester.element(closeGuideBtn),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(closeGuideBtn);
    await tester.pumpAndSettle();

    // 2. Open CameraQrScanSheet and test live parsing for Nikon WIFI: & Sony W01: payloads
    final qrRow = find.byKey(const Key('row_camera_qr_connect'));
    await tester.ensureVisible(qrRow);
    await tester.pumpAndSettle();
    await tester.tap(qrRow);
    await tester.pumpAndSettle();

    expect(find.text('相机二维码 / 热点配网'), findsWidgets);
    expect(find.byKey(const Key('input_qr_payload')), findsOneWidget);
    expect(find.byKey(const Key('btn_qr_connect_and_save')), findsOneWidget);

    // Initially disabled while SSID is empty
    final connectBtnDisabled = tester.widget<FilledButton>(
      find.byKey(const Key('btn_qr_connect_and_save')),
    );
    expect(connectBtnDisabled.onPressed, isNull);

    // Enter Nikon WIFI QR payload -> live parsed preview & enabled CTA
    await tester.enterText(
      find.byKey(const Key('input_qr_payload')),
      'WIFI:S:Nikon_Z5_8842;T:WPA;P:secret123;;',
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('qr_parsed_preview')), findsOneWidget);
    expect(find.text('尼康相机热点 · Nikon_Z5_8842'), findsOneWidget);
    final connectBtnEnabled = tester.widget<FilledButton>(
      find.byKey(const Key('btn_qr_connect_and_save')),
    );
    expect(connectBtnEnabled.onPressed, isNotNull);

    // Enter Sony W01 QR payload -> live parsed Sony DIRECT- preview
    await tester.enterText(
      find.byKey(const Key('input_qr_payload')),
      'W01:S:XY12:ILCE-7RM5;P:sony9999;C:ILCE-7RM5;M:001122334455;',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('索尼相机热点 · DIRECT-'), findsOneWidget);

    // Close QR sheet cleanly
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    await tester.runAsync(() => cam.disconnect());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'MediaPreviewDialog pins 导出成片 and 扫码送路人 cleanly inside 360x640 viewport without scrolling',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    final cam = CameraSessionController(
      ftpStarter: () async => FtpPushSession(),
    );
    final ble = BleGpsController();

    await tester.pumpWidget(
      ShutterDropApp(
        cameraController: cam,
        bleController: ble,
      ),
    );
    await tester.pumpAndSettle();

    // Connect simulated Hasselblad camera and switch to gallery
    await cam.connectBrandSimulator(CameraBrand.hasselblad);
    await tester.pumpAndSettle();
    await tester.tap(find.text('去看照片'));
    await tester.pumpAndSettle();

    // Open preview dialog and verify pinned bottom action bar is immediately visible
    await tester.tap(find.text('B000101.3FR'));
    await tester.pumpAndSettle();

    final pinnedBar = find.byKey(const Key('preview_pinned_action_bar'));
    final exportBtn = find.byKey(const Key('btn_export_graded'));
    final guestDropBtn = find.byKey(const Key('btn_preview_guest_drop'));
    expect(pinnedBar, findsOneWidget);
    expect(exportBtn, findsOneWidget);
    expect(guestDropBtn, findsOneWidget);
    expect(find.text('导出成片'), findsOneWidget);

    // Must sit fully within the 640px logical viewport height (no scrolling required)
    final exportRect = tester.getRect(exportBtn);
    final guestRect = tester.getRect(guestDropBtn);
    expect(exportRect.top, greaterThanOrEqualTo(0));
    expect(exportRect.bottom, lessThanOrEqualTo(640));
    expect(guestRect.bottom, lessThanOrEqualTo(640));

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

    // Initially no real GPS fix: must show honest waiting text, never fake Tokyo coordinates
    expect(ble.hasRealLocationFix, isFalse);
    expect(find.text('等待获取真实 GPS 定位'), findsNWidgets(2));
    expect(find.textContaining('35°'), findsNothing);
    expect(find.textContaining('42.3'), findsNothing);

    // Tapping scan when BLE permission is denied surfaces calm error banner cleanly
    await tester.tap(find.byKey(const Key('btn_ble_scan')));
    await tester.pumpAndSettle();
    expect(ble.isScanning, isFalse);
    expect(ble.lastError, isNotNull);
    expect(find.byKey(const Key('banner_ble_error')), findsOneWidget);
    expect(find.textContaining('蓝牙'), findsWidgets);

    // Attempting to push GPS without real fix / denied permission must refuse fake coordinates
    await ble.pushGeoOnce();
    await tester.pumpAndSettle();
    expect(ble.lastPushTime, isNull);
    expect(ble.lastError, contains('定位权限'));
  });

  test('CameraSessionController disconnect() and cancelSmartConnect() safely unbind Wi-Fi',
      () async {
    final cam = CameraSessionController();
    addTearDown(cam.dispose);

    // 1. disconnect() with no active session must STILL call unbindCameraWifi unconditionally
    expect(cam.isConnected, isFalse);
    recordedNativeCalls.clear();
    await cam.disconnect();
    expect(
      recordedNativeCalls.any((c) => c.method == 'unbindCameraWifi'),
      isTrue,
      reason: 'disconnect() must unbind camera Wi-Fi even when _session is null',
    );

    // 2. cancelSmartConnect() must call cancelWifiBind + unbindCameraWifi and reset state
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
      'Connect screen exposes Check Update row and AppUpdateSheet opens browser download URL',
      (tester) async {
    String? openedUrl;
    final service = AppUpdateService(
      versionLoader: () async => '0.2.0',
      fetcher: (url, {required userAgent, timeout = const Duration(seconds: 10)}) async => {
        'tag_name': 'v0.2.1',
        'name': 'ShutterDrop v0.2.1',
        'html_url': 'https://github.com/starlitxiling/shutterdrop/releases/tag/v0.2.1',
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
        theme: buildShutterDropTheme(),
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
}

class _InMemoryGuestDropHandle implements GuestDropServerHandle {
  _InMemoryGuestDropHandle({
    required this.token,
    required this.shareUrl,
    required this.port,
    required this.expiresAt,
  });

  final StreamController<GuestDropServerEvent> _events =
      StreamController<GuestDropServerEvent>.broadcast();
  bool _closed = false;

  @override
  final String token;

  @override
  final String shareUrl;

  @override
  final int port;

  @override
  final DateTime expiresAt;

  @override
  Stream<GuestDropServerEvent> get events => _events.stream;

  @override
  bool get isClosed => _closed;

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _events.close();
  }
}
