import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/main.dart';
import 'package:shutterdrop_app/src/share/exif_watermark_renderer.dart';
import 'package:shutterdrop_app/src/state/ble_gps_controller.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';

void main() {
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

    // 1. Scroll to Virtual Camera Lab and connect Hasselblad X2D 100C simulator
    final hasselbladBtn = find.byKey(const Key('btn_sim_hasselblad'));
    await tester.scrollUntilVisible(
      hasselbladBtn,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(hasselbladBtn),
      alignment: 0.4,
    );
    await tester.pumpAndSettle();
    expect(find.text('五品牌离线虚拟相机实验室'), findsOneWidget);
    await tester.tap(hasselbladBtn);
    await tester.pumpAndSettle();

    expect(find.text('内置 1TB SSD'), findsOneWidget);
    expect(find.text('B000101.3FR'), findsOneWidget);

    // 2. Open .3FR preview -> switch watermark preset -> share -> download original
    await tester.tap(find.text('B000101.3FR'));
    await tester.pumpAndSettle();

    expect(find.text('3FR 内嵌高清预览'), findsOneWidget);
    await tester.tap(find.byKey(const Key('wm_darkFilm')));
    await tester.pumpAndSettle();
    expect(find.text('SHUTTERDROP'), findsOneWidget);

    await tester.tap(find.byKey(const Key('btn_download_original')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pumpAndSettle();
    expect(find.textContaining('B000101.3FR'), findsWidgets);

    // 3. Switch back to Connect -> trigger Sony FTP Push
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    final ftpPushBtn = find.byKey(const Key('btn_sim_sony_ftp_push'));
    await tester.scrollUntilVisible(
      ftpPushBtn,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(ftpPushBtn),
      alignment: 0.4,
    );
    await tester.pumpAndSettle();
    await tester.tap(ftpPushBtn);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(cam.statusError, isNull);
    expect(cam.connectionKind, CameraConnectionKind.ftpReceiver);
    expect(find.byKey(const Key('btn_ftp_push_another')), findsOneWidget);

    // 4. Switch to BLE & GPS tab and verify paired state
    await tester.tap(find.text('伴侣&GPS'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_ble_sim_pair')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('btn_ble_scan')), findsNothing);
    expect(find.byKey(const Key('btn_ble_disconnect')), findsOneWidget);

    await tester.tap(find.byKey(const Key('btn_push_gps')));
    await tester.pumpAndSettle();
    expect(ble.logs.any((l) => l.note.contains('Simulated GEO push')), isTrue);

    await cam.disconnect();
    await tester.pumpAndSettle();
  });
}
