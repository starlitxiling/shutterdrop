import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/src/share/cloud_drop_uploader_io.dart';
import 'package:shutterdrop_app/src/share/guest_drop_types.dart';
import 'package:shutterdrop_app/src/state/ble_gps_controller.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';
import 'package:shutterdrop_app/src/state/filter_library_controller.dart';
import 'package:shutterdrop_app/src/state/guest_drop_controller.dart';
import 'package:shutterdrop_app/src/state/theme_mode_controller.dart';
import 'package:shutterdrop_app/src/theme/shutterdrop_theme.dart';
import 'package:shutterdrop_app/src/ui/connect_screen.dart';
import 'package:shutterdrop_app/src/ui/guest_drop_screen.dart';
import 'package:shutterdrop_app/src/ui/media_preview_dialog.dart';
import 'package:shutterdrop_app/src/ui/photographer_card_sheets.dart';
import 'package:shutterdrop_app/src/ui/shell_sheets.dart';
import 'package:shutterdrop_app/src/ui/shutterdrop_shell.dart';

class _TestCameraSession extends CameraSession {
  _TestCameraSession({int photoCount = 3})
      : _items = List<CameraMediaItem>.generate(
          photoCount,
          (i) => CameraMediaItem(
            id: 'p$i',
            storageId: 'slot1',
            storageLabel: 'SD 卡 1',
            filename: 'DSC_042${i + 1}.JPG',
            mediaKind: MediaKind.jpeg,
            formatTag: 'JPG',
            sizeBytes: 420 * 1024,
            width: 1620,
            height: 1080,
            captureDate: DateTime.now().subtract(Duration(minutes: i + 2)),
          ),
        );

  final List<CameraMediaItem> _items;

  @override
  CameraBrand get brand => CameraBrand.nikon;

  @override
  String get cameraModel => 'Nikon Z 5';

  @override
  String get transportLabel => 'Simulator';

  @override
  CameraConnectionKind get connectionKind => CameraConnectionKind.simulator;

  @override
  CameraCapabilities get capabilities => const CameraCapabilities();

  @override
  bool get isConnected => true;

  @override
  Stream<CameraSessionEvent> get events =>
      const Stream<CameraSessionEvent>.empty();

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final chunk = Uint8List.fromList(List<int>.filled(4096, 1));
    await onChunk(chunk);
    onProgress?.call(
      const TransferProgress(
        bytesReceived: 4096,
        totalBytes: 4096,
        bytesPerSecond: 1024 * 1024,
      ),
    );
  }

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async =>
      Uint8List.fromList(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
        ),
      );

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async => null;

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
          id: 'slot1',
          label: 'SD 卡 1',
          maxCapacityBytes: 64 * 1024 * 1024 * 1024,
          freeSpaceBytes: 40 * 1024 * 1024 * 1024,
        ),
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const cameraChannel = MethodChannel('dev.shutterdrop.app/camera');

  setUp(() {
    resetPreferredCloudProviderCache();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(cameraChannel, (call) async {
      switch (call.method) {
        case 'getStringList':
          return const <String>[];
        case 'setStringList':
          return null;
        case 'getAutoSleepOnClose':
          return true;
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(cameraChannel, null);
  });

  group('Wildlight v0.5.1 IA & Interaction Subtraction Contracts (Opus §6)', () {
    testWidgets('1. AppBar right actions stay <= 2 and transfer button hides until tasks exist', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final cam = CameraSessionController(
        simulatorStarter: (_) async => _TestCameraSession(),
      );
      final flt = FilterLibraryController();
      final ble = BleGpsController();
      final gd = GuestDropController();
      final theme = ThemeModeController();
      addTearDown(() {
        cam.dispose();
        flt.dispose();
        ble.dispose();
        gd.dispose();
        theme.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: ShutterDropShell(
            cameraController: cam,
            filterController: flt,
            bleController: ble,
            guestDropController: gd,
            themeModeController: theme,
            enableDeveloperTools: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Before any transfer task: only Settings (`⋯`) on right; NO theme pill, NO debug icon, NO transfer icon.
      expect(find.byKey(const Key('btn_open_settings')), findsOneWidget);
      expect(find.byKey(const Key('btn_open_transfers')), findsNothing);
      expect(find.byKey(const Key('btn_open_debug_tools')), findsNothing);
      expect(find.text('晨雾'), findsNothing);
      expect(find.text('暗房'), findsNothing);

      // Once connected and a transfer is queued: Transfer (`⇅`) + Settings (`⋯`) = strictly 2 right-hand actions.
      await cam.connectBrandSimulator(CameraBrand.nikon);
      cam.enqueueItems([cam.allMedia.first]);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('btn_open_transfers')), findsOneWidget);
      expect(find.byKey(const Key('btn_open_settings')), findsOneWidget);
      expect(find.byKey(const Key('btn_open_debug_tools')), findsNothing);
    });

    testWidgets('2. Connected ConnectScreen removes fake LIVE / AF-C HUD and shows single truthful status card', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final cam = CameraSessionController(
        simulatorStarter: (_) async => _TestCameraSession(photoCount: 4),
      );
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: ConnectScreen(
              controller: cam,
              onConnectedGoGallery: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('LIVE'), findsNothing);
      expect(find.textContaining('AF-C'), findsNothing);
      expect(find.text('STORAGE & ROLL TELEMETRY'), findsNothing);
      expect(find.text('相机已就绪'), findsOneWidget);
      expect(find.byKey(const Key('txt_connected_fact_line')), findsOneWidget);
      expect(find.text('浏览照片'), findsOneWidget);
      expect(find.byKey(const Key('btn_remote_sleep')), findsOneWidget);
      expect(find.byKey(const Key('btn_disconnect_camera')), findsOneWidget);
    });

    testWidgets('3. MediaPreviewDialog bottom bar has strictly 2 buttons and opens 成片去向 sheet', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final cam = CameraSessionController(
        simulatorStarter: (_) async => _TestCameraSession(),
      );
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
            body: MediaPreviewDialog(
              item: cam.allMedia.first,
              controller: cam,
              filterController: flt,
              onQueuedDownload: () {},
              onOpenGuestDrop: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dock = find.byKey(const Key('preview_pinned_action_bar'));
      expect(dock, findsOneWidget);
      expect(find.byKey(const Key('btn_download_original')), findsOneWidget);
      expect(find.byKey(const Key('btn_graded_actions')), findsOneWidget);
      expect(find.byKey(const Key('btn_export_graded')), findsNothing);
      expect(find.byKey(const Key('btn_share_watermark')), findsNothing);
      expect(find.byKey(const Key('btn_preview_guest_drop')), findsNothing);

      // Tapping `成片 ···` opens the 3-row destination sheet.
      await tester.tap(find.byKey(const Key('btn_graded_actions')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sheet_graded_destination')), findsOneWidget);
      expect(find.byKey(const Key('btn_export_graded')), findsOneWidget);
      expect(find.byKey(const Key('btn_share_watermark')), findsOneWidget);
      expect(find.byKey(const Key('btn_preview_guest_drop')), findsOneWidget);
    });

    testWidgets('4 & 5. GuestDropScreen 5G mode hides fake 已访问/销毁 and has zero TextFields when card preset is enabled', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final cam = CameraSessionController(
        simulatorStarter: (_) async => _TestCameraSession(photoCount: 2),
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
            token: 't5g',
            shareUrl: 'https://d.tmpfile.link/public/t5g/a.jpg',
            expiresAt: DateTime.now().add(const Duration(minutes: 60)),
            photoLinks: photos
                .map(
                  (p) => GuestDropShareLink(
                    filename: p.filename,
                    url: 'https://d.tmpfile.link/public/t5g/${p.filename}',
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
      await gd.updatePhotographerCard(
        const PhotographerCard(
          enabled: true,
          displayName: '西陵快门',
          platform: '小红书',
          handle: '@xiling',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: GuestDropScreen(
            cameraController: cam,
            filterController: flt,
            guestDropController: gd,
            initialItems: cam.allMedia,
            autoStart: true,
            onGoConnect: () {},
            onGoGallery: () {},
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pumpAndSettle();

      // Zero TextFields on the Guest Drop screen even with PhotographerCard ON.
      expect(find.byType(TextField), findsNothing);
      // Preset photographer name & normalized `@xiling` appear on the QR card strip.
      expect(find.text('西陵快门'), findsOneWidget);
      expect(find.text('小红书 @xiling'), findsOneWidget);
      // 5G mode never shows fake 已访问 or dishonest 销毁 copy.
      expect(find.textContaining('已访问'), findsNothing);
      expect(find.textContaining('销毁'), findsNothing);
      expect(find.text('完成'), findsOneWidget);
      expect(find.text('链接将在 60 分钟后自动失效'), findsOneWidget);
    });

    test('6a. Progressive uploadViaBuiltInProviders emits Photo #1 link while Photo #2 is still uploading', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final secondRelease = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        if (!secondRelease.isCompleted) secondRelease.complete();
        await server.close(force: true);
        HttpOverrides.global = prevOverrides;
      });

      var hitCount = 0;
      server.listen((req) async {
        final myHit = ++hitCount;
        await req.drain<void>();
        if (myHit >= 2) {
          await secondRelease.future;
        }
        req.response.statusCode = 200;
        req.response.write(jsonEncode({
          'downloadLink': 'http://127.0.0.1:${server.port}/dl/$myHit.jpg',
        }));
        await req.response.close();
      });

      final photos = [
        GuestDropPhoto(
          id: 'p0',
          filename: 'DSC_0421.JPG',
          mimeType: 'image/jpeg',
          bytes: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
        ),
        GuestDropPhoto(
          id: 'p1',
          filename: 'DSC_0422.JPG',
          mimeType: 'image/jpeg',
          bytes: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
        ),
      ];

      final firstReady = Completer<GuestDropShareLink>();
      final uploadFuture = uploadViaBuiltInProviders(
        photos,
        providers: [
          BuiltInCloudProvider(
            name: 'local_r2',
            uploadUrl: 'http://127.0.0.1:${server.port}/upload',
            kind: BuiltInCloudProviderKind.tmpfileLink,
          ),
        ],
        proxyLoader: () async => null,
        onPhotoReady: (idx, link, label, ttl) {
          if (idx == 0 && !firstReady.isCompleted) {
            firstReady.complete(link);
          }
        },
      );

      final link1 = await firstReady.future.timeout(const Duration(seconds: 5));
      expect(link1.url, contains('/dl/1.jpg'));
      expect(secondRelease.isCompleted, isFalse);

      secondRelease.complete();
      final fullResult = await uploadFuture.timeout(const Duration(seconds: 5));
      expect(fullResult.photoLinks.length, 2);
    });

    testWidgets('6b. GuestDropScreen renders Photo #1 QR immediately while Photo #2 is still uploading', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final secondRelease = Completer<void>();
      addTearDown(() {
        if (!secondRelease.isCompleted) secondRelease.complete();
      });

      final cam = CameraSessionController(
        simulatorStarter: (_) async => _TestCameraSession(photoCount: 2),
      );
      final flt = FilterLibraryController();
      final gd = GuestDropController(
        progressiveCloudUploader: ({
          required relayBaseUrl,
          required photos,
          required photographerCard,
          required ttlMinutes,
          cancelToken,
          onProgress,
          onPhotoProgress,
          onPhotoReady,
          onPhotoFailed,
        }) async {
          const link1 = GuestDropShareLink(
            filename: 'DSC_0421.JPG',
            url: 'https://d.tmpfile.link/public/prog/1.jpg',
          );
          onPhotoReady?.call(0, link1, '内置 5G 快传', 60);
          onPhotoProgress?.call(1, 0.4);
          await secondRelease.future;
          const link2 = GuestDropShareLink(
            filename: 'DSC_0422.JPG',
            url: 'https://d.tmpfile.link/public/prog/2.jpg',
          );
          onPhotoReady?.call(1, link2, '内置 5G 快传', 60);
          return CloudDropUploadResult(
            token: 'prog',
            shareUrl: link1.url,
            expiresAt: DateTime.now().add(const Duration(minutes: 60)),
            photoLinks: const [link1, link2],
          );
        },
      );
      addTearDown(() {
        cam.dispose();
        flt.dispose();
        gd.dispose();
      });
      await cam.connectBrandSimulator(CameraBrand.nikon);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: GuestDropScreen(
            cameraController: cam,
            filterController: flt,
            guestDropController: gd,
            initialItems: cam.allMedia,
            autoStart: true,
            onGoConnect: () {},
            onGoGallery: () {},
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // Photo #1 QR is already visible while Photo #2 is still uploading!
      expect(find.byKey(const Key('guest_drop_qr_view')), findsOneWidget);
      expect(find.byKey(const Key('guest_drop_film_strip')), findsOneWidget);
      expect(find.textContaining('已就绪 1/2'), findsOneWidget);

      secondRelease.complete();
      await tester.pumpAndSettle();
      final statusText = tester.widget<Text>(
        find.byKey(const Key('txt_guest_drop_status_line')),
      );
      expect(statusText.data, contains('2 张 · '));
      expect(statusText.data, contains('前有效'));
    });

    testWidgets('7. Settings Sheet has fixed 4 groups and Photographer Card row opens editor', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final cam = CameraSessionController();
      final ble = BleGpsController();
      final theme = ThemeModeController();
      final gd = GuestDropController();
      addTearDown(() {
        cam.dispose();
        ble.dispose();
        theme.dispose();
        gd.dispose();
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
              guestDropController: gd,
              onSelectBrand: (_) {},
              onGoGallery: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Local Studio group removed from Settings; Guest Drop group added.
      expect(find.text('LOCAL STUDIO · 本地原片'), findsNothing);
      await tester.scrollUntilVisible(
        find.byKey(const Key('row_settings_photographer_card')),
        200,
      );
      await tester.pumpAndSettle();
      expect(find.text('GUEST DROP · 送给路人'), findsOneWidget);
      expect(find.text('设置摄影师名片'), findsOneWidget);
      expect(find.byKey(const Key('row_settings_guest_drop_advanced')), findsOneWidget);
    });

    testWidgets('8. v0.5.2 GuestDropAdvancedSettingsSheet shows 3-tier 默认画质 & collapsible backup hotspot', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final gd = GuestDropController();
      addTearDown(gd.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: GuestDropAdvancedSettingsSheet(guestDropController: gd),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default 3-tier segmented bar replaces old boolean RAW switch
      expect(find.text('默认画质'), findsOneWidget);
      expect(find.text('极速 2K'), findsOneWidget);
      expect(find.text('高清 4K'), findsOneWidget);
      expect(find.text('原片'), findsOneWidget);
      expect(find.byKey(const Key('switch_default_send_raw')), findsNothing);

      await tester.tap(find.byKey(const Key('quality_hd4k')));
      await tester.pumpAndSettle();
      expect(gd.defaultQuality, GuestDropQuality.hd4k);

      // Manual hotspot inputs start collapsed under `备用：手动热点信息`
      expect(find.text('备用：手动热点信息'), findsOneWidget);
      expect(find.byKey(const Key('input_manual_hotspot_ssid')), findsNothing);
      final backupRow = find.byKey(const Key('row_backup_manual_hotspot'));
      await tester.ensureVisible(backupRow);
      await tester.pumpAndSettle();
      await tester.tap(backupRow);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('input_manual_hotspot_ssid')), findsOneWidget);
    });

    testWidgets('9. v0.5.2 GuestDrop 5G over-60MB original guard shows inline warning and quick-switch CTAs', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final bigRawItems = List<CameraMediaItem>.generate(
        3,
        (i) => CameraMediaItem(
          id: 'raw$i',
          storageId: 'slot1',
          storageLabel: 'SD 卡 1',
          filename: 'DSC_900$i.NEF',
          mediaKind: MediaKind.raw,
          formatTag: 'NEF',
          sizeBytes: 30 * 1024 * 1024, // 90 MB total > 60 MB limit
          captureDate: DateTime(2026, 12, 9, 12, i),
        ),
      );
      final cam = CameraSessionController(
        simulatorStarter: (_) async => _TestCameraSession(photoCount: 2),
      );
      final flt = FilterLibraryController();
      final gd = GuestDropController();
      addTearDown(() {
        cam.dispose();
        flt.dispose();
        gd.dispose();
      });
      await cam.connectBrandSimulator(CameraBrand.nikon);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: GuestDropScreen(
            cameraController: cam,
            filterController: flt,
            guestDropController: gd,
            initialItems: bigRawItems,
            autoStart: false,
            onGoConnect: () {},
            onGoGallery: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open `本次送图` sheet and choose `原片` -> shows 60 MB warning + quick switches
      await tester.tap(find.byKey(const Key('btn_appbar_filter_tune')));
      await tester.pumpAndSettle();
      expect(find.text('本次画质'), findsOneWidget);
      await tester.tap(find.byKey(const Key('quality_original')));
      await tester.pumpAndSettle();

      expect(find.textContaining('超过 5G 单次 60 MB 上限'), findsOneWidget);
      expect(find.byKey(const Key('btn_over_limit_use_hotspot')), findsOneWidget);
      expect(find.byKey(const Key('btn_over_limit_use_hd4k')), findsOneWidget);

      // Tapping `改为高清 4K` immediately clears warning
      await tester.tap(find.byKey(const Key('btn_over_limit_use_hd4k')));
      await tester.pumpAndSettle();
      expect(gd.effectiveQuality, GuestDropQuality.hd4k);
      expect(find.textContaining('超过 5G 单次 60 MB 上限'), findsNothing);
    });
  });
}
