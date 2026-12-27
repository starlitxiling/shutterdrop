import 'dart:async';
import 'dart:convert';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/main.dart';
import 'package:shutterdrop_app/src/share/guest_drop_server.dart';
import 'package:shutterdrop_app/src/state/ble_gps_controller.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';
import 'package:shutterdrop_app/src/state/filter_library_controller.dart';
import 'package:shutterdrop_app/src/state/foreground_service_coordinator.dart';
import 'package:shutterdrop_app/src/state/guest_drop_controller.dart';
import 'package:shutterdrop_app/src/state/theme_mode_controller.dart';
import 'package:shutterdrop_app/src/theme/shutterdrop_theme.dart';
import 'package:shutterdrop_app/src/ui/fullscreen_photo_viewer.dart';
import 'package:shutterdrop_app/src/ui/guest_drop_screen.dart';
import 'package:shutterdrop_app/src/ui/media_preview_dialog.dart';
import 'package:shutterdrop_app/src/ui/shell_sheets.dart';
import 'package:shutterdrop_app/src/ui/transfer_progress_sheet.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

class _FakeControllableSession implements CameraSession {
  _FakeControllableSession();

  @override
  CameraBrand get brand => CameraBrand.nikon;
  @override
  CameraConnectionKind get connectionKind => CameraConnectionKind.wifiPtpIp;
  @override
  String get cameraModel => 'NIKON Z 5';
  bool failDownload = false;
  bool _connected = true;
  Completer<void>? downloadGate;

  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();

  final List<CameraMediaItem> media = [
    CameraMediaItem(
      id: 'm1',
      storageId: 's1',
      storageLabel: 'SD Card',
      filename: 'DSC_0423.NEF',
      mediaKind: MediaKind.raw,
      formatTag: 'NEF',
      sizeBytes: 24 * 1024 * 1024,
      captureDate: DateTime(2026, 6, 1, 18, 30),
    ),
    CameraMediaItem(
      id: 'm2',
      storageId: 's1',
      storageLabel: 'SD Card',
      filename: 'DSC_0424.JPG',
      mediaKind: MediaKind.jpeg,
      formatTag: 'JPG',
      sizeBytes: 8 * 1024 * 1024,
      captureDate: DateTime(2026, 6, 1, 18, 31),
    ),
  ];

  @override
  bool get isConnected => _connected;

  @override
  CameraCapabilities get capabilities => const CameraCapabilities();

  @override
  String get transportLabel => 'PTP/IP Wi-Fi';

  @override
  Stream<CameraSessionEvent> get events => _events.stream;

  @override
  Future<void> disconnect() async {
    _connected = false;
    await _events.close();
  }

  @override
  Future<List<CameraStorage>> listStorages() async => const [
        CameraStorage(
          id: 's1',
          label: 'SD Card',
          maxCapacityBytes: 64 * 1024 * 1024 * 1024,
          freeSpaceBytes: 32 * 1024 * 1024 * 1024,
        ),
      ];

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 100,
  }) async {
    if (offset >= media.length) return const [];
    return media.sublist(offset, (offset + limit).clamp(0, media.length));
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async => _tinyPng;

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async => _tinyPng;

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required void Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final item = media.firstWhere((m) => m.id == mediaId);
    onProgress?.call(
      TransferProgress(
        bytesReceived: item.sizeBytes ~/ 2,
        totalBytes: item.sizeBytes,
        bytesPerSecond: 12.4 * 1024 * 1024,
      ),
    );
    if (downloadGate != null) {
      await downloadGate!.future;
    }
    if (cancelToken?.isCancelled == true) {
      throw StateError('Cancelled');
    }
    if (failDownload) {
      throw StateError('Socket closed');
    }
    onChunk(_tinyPng);
    onProgress?.call(
      TransferProgress(
        bytesReceived: item.sizeBytes,
        totalBytes: item.sizeBytes,
        bytesPerSecond: 12.4 * 1024 * 1024,
      ),
    );
  }
}

class _StubLanHandle implements GuestDropServerHandle {
  final StreamController<GuestDropServerEvent> _events =
      StreamController<GuestDropServerEvent>.broadcast();
  bool _closed = false;

  @override
  String get token => 'tok123';

  @override
  int get port => 8080;

  @override
  bool get isClosed => _closed;

  @override
  String get shareUrl => 'http://192.168.43.1:8080/drop/tok123';

  @override
  DateTime get expiresAt => DateTime.now().add(const Duration(minutes: 15));

  @override
  Stream<GuestDropServerEvent> get events => _events.stream;

  @override
  Future<void> close() async {
    _closed = true;
    await _events.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const cameraChannel = MethodChannel('dev.shutterdrop.app/camera');
  const eventChannel = MethodChannel('dev.shutterdrop.app/events');
  final nativeCalls = <MethodCall>[];

  setUp(() {
    nativeCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(eventChannel, (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(cameraChannel, (call) async {
      nativeCalls.add(call);
      switch (call.method) {
        case 'getCapabilities':
          return <String, Object?>{
            'platform': 'android',
            'supportsBleGatt': true,
            'supportsWifiNetworkBinding': true,
          };
        case 'getAutoSleepOnClose':
          return true;
        case 'requestNotificationPermission':
          return true;
        case 'updateForegroundService':
          return true;
        case 'getStringList':
          return <String>[];
        case 'listUsbCameras':
          return <Object?>[];
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(cameraChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(eventChannel, null);
    await ShutterDropNative.instance.resetEventStreamForTesting();
  });

  testWidgets('Settings sheet shows auto-sleep switch ON by default and disables for unsupported brands', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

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
        theme: buildShutterDropLightTheme(),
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

    final swFinder = find.byKey(const Key('switch_auto_sleep_on_close'));
    await tester.scrollUntilVisible(swFinder, 200);
    await tester.pumpAndSettle();
    expect(find.text('划掉 App 时让相机休眠'), findsOneWidget);
    final sw = tester.widget<Switch>(swFinder);
    expect(sw.value, isTrue);
    expect(sw.onChanged, isNotNull);

    await tester.tap(swFinder);
    await tester.pumpAndSettle();
    expect(cam.autoSleepOnClose, isFalse);
    expect(
      nativeCalls.any((c) => c.method == 'setAutoSleepOnClose'),
      isTrue,
    );

    // Unsupported brand disables switch and displays fallback subtitle
    await tester.pumpWidget(
      MaterialApp(
        theme: buildShutterDropLightTheme(),
        home: Scaffold(
          body: ShellSettingsSheet(
            cameraController: cam,
            bleController: ble,
            themeModeController: theme,
            activeBrand: CameraBrand.sony,
            onSelectBrand: (_) {},
            onGoGallery: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(swFinder, 200);
    await tester.pumpAndSettle();
    expect(find.text('当前机型暂不支持远程休眠'), findsOneWidget);
    final sonySw = tester.widget<Switch>(swFinder);
    expect(sonySw.onChanged, isNull);
  });

  testWidgets('TransferProgressSheet supports background dismiss, cancel double-confirm, failure retry, and completion', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final session = _FakeControllableSession()..downloadGate = Completer<void>();
    final cam = CameraSessionController(
      simulatorStarter: (_) async => session,
    );
    addTearDown(cam.dispose);
    await cam.connectBrandSimulator(CameraBrand.nikon);
    cam.enqueueItems(session.media);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildShutterDropDarkTheme(),
        home: Scaffold(
          body: TransferProgressSheet(
            controller: cam,
            onOpenQueue: () {},
            onGoDarkroom: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('IMPORTING · NIKON Z 5'), findsOneWidget);
    expect(find.text('第 1 / 2 张'), findsOneWidget);
    expect(find.byKey(const Key('btn_transfer_sheet_background')), findsOneWidget);

    // Tap Cancel -> opens double-confirm dialog
    await tester.tap(find.byKey(const Key('btn_transfer_sheet_cancel')));
    await tester.pumpAndSettle();
    expect(find.text('停止导入剩余 2 张？'), findsOneWidget);
    expect(find.text('已导入的 0 张会保留在相册。'), findsOneWidget);

    // Keep importing
    await tester.tap(find.byKey(const Key('btn_continue_transfer')));
    await tester.pumpAndSettle();
    expect(cam.activeTransferCount, 2);

    // Complete downloads -> transitions in-place to completed state
    session.downloadGate!.complete();
    session.downloadGate = null;
    for (var i = 0; i < 40 && cam.activeTransferCount > 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('2 张已存入相册'), findsOneWidget);
    expect(find.byKey(const Key('btn_transfer_go_darkroom')), findsOneWidget);
    expect(find.byKey(const Key('btn_transfer_done_close')), findsOneWidget);

    // Partial failure state -> shows retry button
    session.failDownload = true;
    cam.enqueueItems([session.media.first]);
    for (var i = 0; i < 40 && cam.activeTransferCount > 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('banner_transfer_partial_failure')), findsOneWidget);
    expect(find.byKey(const Key('btn_transfer_retry_failed')), findsOneWidget);
  });

  testWidgets('Gallery multi-select 送图 & Single Preview 送给路人 launch Wildlight GuestDropScreen + Activity Pill', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final cam = CameraSessionController(
      simulatorStarter: (_) async => _FakeControllableSession(),
    );
    final ble = BleGpsController();
    final filters = FilterLibraryController();
    final gd = GuestDropController(
      lanServerStarter: ({
        required photos,
        required photographerCard,
        required ttlMinutes,
        advertisedIp,
      }) async =>
          _StubLanHandle(),
    )..setMode(GuestDropMode.lanHotspot);
    addTearDown(() {
      cam.dispose();
      ble.dispose();
      filters.dispose();
      gd.dispose();
    });

    await tester.pumpWidget(
      ShutterDropApp(
        cameraController: cam,
        filterController: filters,
        guestDropController: gd,
        bleController: ble,
        enableDeveloperTools: false,
      ),
    );
    await tester.pumpAndSettle();

    await cam.connectBrandSimulator(CameraBrand.nikon);
    cam.setMediaFilter(MediaFilter.all);
    await tester.pumpAndSettle();
    await tester.tap(find.text('浏览照片'));
    await tester.pumpAndSettle();

    // 1. Select 2 photos -> Multi-select bar shows 送图 + 导入 2 张
    await tester.tap(find.byKey(const Key('tile_select_m1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tile_select_m2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('btn_batch_guest_drop')), findsOneWidget);
    expect(find.text('导入 2 张'), findsOneWidget);

    // Tap 送图 -> pushes streamlined 4-block GuestDropScreen and starts LAN session
    await tester.tap(find.byKey(const Key('btn_batch_guest_drop')));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(GuestDropScreen), findsOneWidget);
    expect(find.byKey(const Key('card_qr_photo_paper')), findsOneWidget);
    // In v0.5.2, unconfigured manual hotspot starts on Step 1 guidance -> tapping
    // `对方已连上热点 → 显示取图码` reveals Step 2 Pickup QR cleanly.
    if (find.byKey(const Key('guest_drop_qr_view')).evaluate().isEmpty) {
      await tester.tap(find.byKey(const Key('btn_toggle_wifi_qr')));
      await tester.pumpAndSettle();
    }
    expect(find.byKey(const Key('guest_drop_qr_view')), findsOneWidget);
    expect(find.byKey(const Key('guest_drop_film_strip')), findsOneWidget);
    expect(find.byKey(const Key('txt_guest_drop_status_line')), findsOneWidget);

    // Close GuestDropScreen (in Hotspot mode `✕` ends session & shows reconnect SnackBar)
    await tester.tap(find.byKey(const Key('btn_guest_drop_close')));
    await tester.pumpAndSettle();
    expect(find.text('已结束送图，临时热点已关闭'), findsOneWidget);

    // Reconnect camera Wi-Fi after hotspot teardown, then verify Single Preview 2-button dock
    await cam.connectBrandSimulator(CameraBrand.nikon);
    await tester.pumpAndSettle();

    // 2. Single tap opens FullscreenPhotoViewer -> 调色 / 画框 opens Single Preview 2-button dock (`存原片` / `成片 ···`)
    await tester.tap(find.text('DSC_0424.JPG'));
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenPhotoViewer), findsOneWidget);
    await tester.tap(find.byKey(const Key('btn_fullscreen_open_darkroom')));
    await tester.pumpAndSettle();
    expect(find.byType(MediaPreviewDialog), findsOneWidget);
    await tester.tap(find.byKey(const Key('btn_graded_actions')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('btn_share_watermark')), findsOneWidget);
    expect(find.byKey(const Key('btn_preview_guest_drop')), findsOneWidget);

    // Close sheet, darkroom & fullscreen viewer
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭预览'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_fullscreen_close')));
    await tester.pumpAndSettle();
    await gd.destroySession();
    await tester.pumpAndSettle();
  });

  test('ForegroundServiceCoordinator pushes Wi-Fi standby reminder, transferring progress, and completion alerts', () async {
    final session = _FakeControllableSession()..downloadGate = Completer<void>();
    final cam = CameraSessionController(simulatorStarter: (_) async => session);
    final ble = BleGpsController();
    final gd = GuestDropController();
    addTearDown(() {
      cam.dispose();
      ble.dispose();
      gd.dispose();
    });

    var openedProgress = 0;
    var openedGallery = 0;
    final coordinator = ForegroundServiceCoordinator(
      cameraController: cam,
      bleController: ble,
      guestDropController: gd,
      onOpenTransferProgress: () => openedProgress++,
      onOpenGallery: () => openedGallery++,
      onOpenGuestDrop: () {},
      progressThrottle: Duration.zero,
    )..start();
    addTearDown(coordinator.dispose);

    await cam.connectBrandSimulator(CameraBrand.nikon);
    await pumpEventQueue();

    List<Map<Object?, Object?>> fgsCalls() => nativeCalls
        .where((c) => c.method == 'updateForegroundService')
        .map((c) => Map<Object?, Object?>.from(c.arguments as Map))
        .toList();

    expect(
      fgsCalls().any((m) =>
          m['mode'] == 'connected_idle' &&
          (m['text'] as String).contains('移动数据')),
      isTrue,
    );

    cam.enqueueItems([session.media.first]);
    await pumpEventQueue();
    expect(
      fgsCalls().any((m) =>
          m['mode'] == 'transferring' &&
          (m['title'] as String).startsWith('正在导入 1/1 张')),
      isTrue,
    );

    session.downloadGate!.complete();
    session.downloadGate = null;
    for (var i = 0; i < 40; i++) {
      await pumpEventQueue();
      if (fgsCalls().any((m) =>
          m['mode'] == 'completed' && m['title'] == '1 张照片已存入相册')) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(
      fgsCalls().any((m) =>
          m['mode'] == 'completed' && m['title'] == '1 张照片已存入相册'),
      isTrue,
    );
    expect(openedProgress, 0);
    expect(openedGallery, 0);
  });
}
