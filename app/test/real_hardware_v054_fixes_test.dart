import 'dart:async';
import 'dart:io';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/src/state/ble_gps_controller.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';
import 'package:shutterdrop_app/src/state/platform_bridge.dart';
import 'package:shutterdrop_app/src/state/saved_camera_store.dart';
import 'package:shutterdrop_app/src/theme/shutterdrop_theme.dart';
import 'package:shutterdrop_app/src/ui/transfer_progress_sheet.dart';

class _ControlledTestSession implements CameraSession, CameraExifHeaderProvider {
  _ControlledTestSession({
    required this.items,
    this.chunksPerDownload = 1,
    this.chunkBytes = 1024,
    this.downloadGate,
  });

  final List<CameraMediaItem> items;
  bool connected = true;
  final int chunksPerDownload;
  final int chunkBytes;
  Completer<void>? downloadGate;

  final List<String> downloadOrder = <String>[];
  final List<String> thumbCalls = <String>[];
  final List<String> largePreviewCalls = <String>[];
  final List<String> exifHeaderCalls = <String>[];
  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();

  @override
  CameraBrand get brand => CameraBrand.nikon;

  @override
  String get cameraModel => 'Nikon Z 5';

  @override
  CameraConnectionKind get connectionKind => CameraConnectionKind.wifiPtpIp;

  @override
  String get transportLabel => 'Wi-Fi PTP/IP (test)';

  @override
  CameraCapabilities get capabilities => const CameraCapabilities();

  @override
  bool get isConnected => connected;

  @override
  Stream<CameraSessionEvent> get events => _events.stream;

  @override
  Future<List<CameraStorage>> listStorages() async => const [
        CameraStorage(
          id: '0x00010001',
          label: 'SD Slot 1',
          maxCapacityBytes: 64 * 1024 * 1024 * 1024,
          freeSpaceBytes: 32 * 1024 * 1024 * 1024,
          slotIndex: 1,
        ),
      ];

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    if (offset >= items.length) return const [];
    final end = (offset + limit).clamp(0, items.length);
    return items.sublist(offset, end);
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async {
    thumbCalls.add(mediaId);
    return Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
  }

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async {
    largePreviewCalls.add(mediaId);
    return getThumbnail(mediaId);
  }

  @override
  Future<CameraExifInfo?> fetchExifHeader(String mediaId) async {
    exifHeaderCalls.add(mediaId);
    return null;
  }

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (!connected) {
      throw PtpException('Not connected to PTP/IP camera');
    }
    downloadOrder.add(mediaId);
    if (downloadGate != null) {
      await downloadGate!.future;
    }
    final payload = Uint8List(chunkBytes);
    final total = chunksPerDownload * chunkBytes;
    var received = 0;
    for (var i = 0; i < chunksPerDownload; i++) {
      if (cancelToken?.isCancelled == true) {
        throw PtpException('Transfer cancelled');
      }
      await onChunk(payload);
      received += payload.length;
      onProgress?.call(
        TransferProgress(
          bytesReceived: received,
          totalBytes: total,
          bytesPerSecond: 12 * 1024 * 1024,
        ),
      );
    }
  }

  @override
  Future<void> disconnect() async {
    connected = false;
    await _events.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel('dev.shutterdrop.app/camera');
  late Directory tempDir;
  Future<Object?> Function(MethodCall call)? nativeHandler;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('shutterdrop_v054_test_');
    nativeHandler = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
      final handler = nativeHandler;
      if (handler != null) {
        return handler(call);
      }
      switch (call.method) {
        case 'getTempDirectory':
          return tempDir.path;
        case 'saveToGallery':
          return true;
        case 'listUsbCameras':
          return const <Object?>[];
        case 'getLocalIpAddress':
          return '192.168.1.2';
        case 'getAutoSleepOnClose':
          return true;
        case 'setAutoSleepOnClose':
          return true;
        case 'getStringList':
          return const <String>[];
        case 'setStringList':
          return null;
        case 'unbindCameraWifi':
          return null;
        case 'isVpnActive':
          return false;
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('v0.5.4 real-hardware transfer, wakeup, and chronology fixes', () {
    test('batch import executes oldest-first and forwards capturedAtMillis to MediaStore', () async {
      final savedRecords = <Map<String, Object?>>[];
      nativeHandler = (call) async {
        switch (call.method) {
          case 'getTempDirectory':
            return tempDir.path;
          case 'saveToGallery':
            savedRecords.add(
              Map<String, Object?>.from(call.arguments as Map),
            );
            return true;
          case 'listUsbCameras':
            return const <Object?>[];
          case 'getStringList':
            return const <String>[];
          default:
            return null;
        }
      };

      // Gallery order is newest-first: DSC_3076 (newest) -> DSC_3070 -> DSC_3064 (oldest)
      final tOld = DateTime(2026, 12, 12, 21, 10, 0);
      final tMid = DateTime(2026, 12, 12, 21, 20, 0);
      final tNew = DateTime(2026, 12, 12, 21, 30, 0);
      final media = <CameraMediaItem>[
        CameraMediaItem(
          id: '0x00010003',
          storageId: '0x00010001',
          storageLabel: 'SD 1',
          filename: 'DSC_3076.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 4096,
          captureDate: tNew,
        ),
        CameraMediaItem(
          id: '0x00010002',
          storageId: '0x00010001',
          storageLabel: 'SD 1',
          filename: 'DSC_3070.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 4096,
          captureDate: tMid,
        ),
        CameraMediaItem(
          id: '0x00010001',
          storageId: '0x00010001',
          storageLabel: 'SD 1',
          filename: 'DSC_3064.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 4096,
          captureDate: tOld,
        ),
      ];

      final session = _ControlledTestSession(items: media);
      final cam = CameraSessionController(
        simulatorStarter: (_) async => session,
      );
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      // User selects from the top of the gallery (newest -> oldest)
      cam.toggleSelection('0x00010003');
      cam.toggleSelection('0x00010002');
      cam.toggleSelection('0x00010001');
      cam.enqueueSelected();

      for (var i = 0; i < 40 && cam.activeTransferCount > 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      // Downloads & MediaStore inserts MUST run oldest-first so phone gallery shows newest on top
      expect(
        session.downloadOrder,
        ['0x00010001', '0x00010002', '0x00010003'],
      );
      expect(
        savedRecords.map((r) => r['filename']).toList(),
        ['DSC_3064.JPG', 'DSC_3070.JPG', 'DSC_3076.JPG'],
      );
      expect(
        savedRecords.map((r) => r['capturedAtMillis']).toList(),
        [
          tOld.millisecondsSinceEpoch,
          tMid.millisecondsSinceEpoch,
          tNew.millisecondsSinceEpoch,
        ],
      );
    });

    test('sortItemsForChronologicalImport falls back to reverse gallery order when captureDate is null', () {
      const newest = CameraMediaItem(
        id: '0x00010009',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3076.MOV',
        mediaKind: MediaKind.video,
        formatTag: 'MOV',
        sizeBytes: 255 * 1024 * 1024,
      );
      const oldest = CameraMediaItem(
        id: '0x00010004',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3064.MOV',
        mediaKind: MediaKind.video,
        formatTag: 'MOV',
        sizeBytes: 517 * 1024 * 1024,
      );

      final ordered = CameraSessionController.sortItemsForChronologicalImport(
        [newest, oldest],
        galleryOrder: const [newest, oldest],
      );
      expect(ordered.map((e) => e.filename).toList(), [
        'DSC_3064.MOV',
        'DSC_3076.MOV',
      ]);
    });

    test('progress notifications are throttled and thumbnails defer while active transfer runs', () async {
      final gate = Completer<void>();
      final item = CameraMediaItem(
        id: '0x00010010',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3076.MOV',
        mediaKind: MediaKind.video,
        formatTag: 'MOV',
        sizeBytes: 250 * 1024,
        captureDate: DateTime(2026, 12, 12, 21, 35, 0),
      );
      final other = CameraMediaItem(
        id: '0x00010011',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3077.JPG',
        mediaKind: MediaKind.jpeg,
        formatTag: 'JPG',
        sizeBytes: 1024,
      );
      final session = _ControlledTestSession(
        items: [item, other],
        chunksPerDownload: 250,
        chunkBytes: 1024,
        downloadGate: gate,
      );
      final cam = CameraSessionController(
        simulatorStarter: (_) async => session,
        thumbnailPacing: Duration.zero,
      );
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      var notifyCount = 0;
      cam.addListener(() => notifyCount++);

      cam.enqueueItems([item]);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Requesting a thumbnail during an active transfer must defer instead of stealing the PTP socket
      await cam.ensureThumbnail(other.id);
      expect(session.thumbCalls, isEmpty);

      notifyCount = 0;
      gate.complete();
      for (var i = 0; i < 40 && cam.activeTransferCount > 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // Wait briefly for deferred thumbnail resumption after queue drains
      for (var i = 0; i < 20 && session.thumbCalls.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      // 250 rapid chunks must NOT fire 250 ChangeNotifier rebuilds
      expect(notifyCount, lessThan(40));
      expect(session.thumbCalls, contains(other.id));
      // Video temp file should be cleaned up after MediaStore publish succeeds
      expect(cam.tasks.first.localFilePath, isNull);
    });

    test('disconnected session fails tasks with friendly Chinese guidance instead of raw PtpException', () async {
      const video = CameraMediaItem(
        id: '0x00010020',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3076.MOV',
        mediaKind: MediaKind.video,
        formatTag: 'MOV',
        sizeBytes: 255 * 1024 * 1024,
      );
      final session = _ControlledTestSession(items: [video]);
      final cam = CameraSessionController(
        simulatorStarter: (_) async => session,
      );
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      // Simulate unexpected camera Wi-Fi/TCP drop while _session object is still attached
      session.connected = false;
      cam.enqueueItems([video]);
      for (var i = 0; i < 30 && cam.activeTransferCount > 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(cam.tasks.first.status, TransferStatus.failed);
      expect(cam.tasks.first.errorMessage, contains('相机连接已断开'));
      expect(cam.tasks.first.errorMessage, isNot(contains('PtpException')));
      expect(cam.transferBatch.failureSummary, '相机连接已断开');
    });

    test('smartDownloadConnect retries post-BLE-wakeup Wi-Fi bind with full SSID fallback timeouts until AP boots', () async {
      var bindAttempts = 0;
      final bindBssids = <String?>[];
      final bindTimeouts = <int?>[];
      final stored = <String>[];

      nativeHandler = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'listUsbCameras':
            return const <Object?>[];
          case 'bindToCurrentCameraWifi':
            return const <String, Object?>{'bound': false};
          case 'bindToCameraWifiDetailed':
            bindAttempts++;
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            bindBssids.add(args['bssid'] as String?);
            bindTimeouts.add(args['timeoutMs'] as int?);
            // Attempt 1 (BSSID -> SSID fallback) fails while AP boots; Attempt 2 (SSID-only) succeeds!
            if (bindAttempts < 3) {
              return const <String, Object?>{'bound': false};
            }
            return const <String, Object?>{
              'bound': true,
              'gatewayIp': '192.168.1.1',
              'ssid': 'Z_5_8002847',
              'bssid': 'aa:bb:cc:dd:ee:ff',
              'frequencyMhz': 5180,
              'linkSpeedMbps': 433,
            };
          case 'unbindCameraWifi':
            return null;
          case 'isVpnActive':
            return false;
          case 'setAutoSleepOnClose':
            return true;
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      await store.load();
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'Nikon Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          wifiBssid: '12:34:56:78:9a:bc',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'sim-nikon',
          bleDeviceName: 'Z 5_8002847',
          lastConnectedAt: DateTime(2026, 12, 12),
        ),
      );

      final ble = BleGpsController();
      addTearDown(ble.dispose);
      await ble.connectSimulatedBle();

      var wifiConnectCalls = 0;
      final cam = CameraSessionController(
        savedCameras: store,
        postWakeupSettleDelay: const Duration(milliseconds: 20),
        postWakeupBindRetryDelay: const Duration(milliseconds: 20),
        postWakeupBindMaxAttempts: 2,
        postWakeupWifiBackoffs: const [
          Duration.zero,
          Duration(milliseconds: 10),
          Duration(milliseconds: 10),
        ],
        wifiConnector: ({
          required WifiProtocol protocol,
          required String host,
          required int port,
        }) async {
          wifiConnectCalls++;
          // First quick probe (Level 2) + first PTP attempt after bind fail while Z5 boots port 15740
          if (wifiConnectCalls <= 2) {
            throw const SocketException('Connection refused');
          }
          return _ControlledTestSession(items: const []);
        },
      );
      addTearDown(cam.dispose);

      final connected = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(connected, isTrue);
      // Attempt 1 tries saved BSSID then immediately falls back to SSID-only with default full timeout;
      // Attempt 2 retries SSID-only with default full timeout (never shortened to 12s).
      expect(bindAttempts, 3);
      expect(bindBssids, ['12:34:56:78:9a:bc', null, null]);
      expect(bindTimeouts, [null, null, null]);
      expect(wifiConnectCalls, 3);
      expect(cam.isPowerOffSession, isTrue);
      expect(cam.isConnectedWifi5Ghz, isTrue);
    });

    test('pipelined publish starts downloading next photo while previous file commits to MediaStore in FIFO order', () async {
      final firstSaveGate = Completer<void>();
      final firstSaveStarted = Completer<void>();
      final savedOrder = <String>[];

      nativeHandler = (call) async {
        switch (call.method) {
          case 'getTempDirectory':
            return tempDir.path;
          case 'saveToGallery':
            final args = Map<String, Object?>.from(call.arguments as Map);
            final name = args['filename'] as String;
            if (name == 'DSC_0001.JPG') {
              if (!firstSaveStarted.isCompleted) firstSaveStarted.complete();
              await firstSaveGate.future;
            }
            savedOrder.add(name);
            return true;
          case 'listUsbCameras':
            return const <Object?>[];
          case 'getStringList':
            return const <String>[];
          default:
            return null;
        }
      };

      final items = <CameraMediaItem>[
        CameraMediaItem(
          id: '0x00010002',
          storageId: '0x00010001',
          storageLabel: 'SD 1',
          filename: 'DSC_0002.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 2048,
          captureDate: DateTime(2026, 12, 12, 22, 0, 2),
        ),
        CameraMediaItem(
          id: '0x00010001',
          storageId: '0x00010001',
          storageLabel: 'SD 1',
          filename: 'DSC_0001.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 2048,
          captureDate: DateTime(2026, 12, 12, 22, 0, 1),
        ),
      ];

      final session = _ControlledTestSession(items: items);
      final cam = CameraSessionController(
        simulatorStarter: (_) async => session,
      );
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      cam.enqueueItems(items);
      await firstSaveStarted.future.timeout(const Duration(seconds: 2));

      // Wait briefly for pipelined download of DSC_0002.JPG to begin BEFORE DSC_0001.JPG finishes MediaStore save
      for (var i = 0; i < 30 && session.downloadOrder.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        session.downloadOrder,
        ['0x00010001', '0x00010002'],
        reason: 'Second photo must download over Wi-Fi without waiting for first photo MediaStore commit',
      );
      expect(savedOrder, isEmpty);

      firstSaveGate.complete();
      for (var i = 0; i < 40 && cam.activeTransferCount > 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(savedOrder, ['DSC_0001.JPG', 'DSC_0002.JPG']);
    });

    test('saveToGallery returning false marks task failed without ledger pollution and removes temp file (P0-4)', () async {
      String? savedTempPath;
      nativeHandler = (call) async {
        switch (call.method) {
          case 'getTempDirectory':
            return tempDir.path;
          case 'saveToGallery':
            final args = Map<String, Object?>.from(call.arguments as Map);
            savedTempPath = args['filePath'] as String?;
            return false; // Real OS failure (e.g. ENOSPC / permission denied)
          case 'getStringList':
            return const <String>[];
          default:
            return null;
        }
      };

      final item = CameraMediaItem(
        id: '0x00010010',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3064.MOV',
        mediaKind: MediaKind.video,
        formatTag: 'MOV',
        sizeBytes: 4096,
        captureDate: DateTime(2026, 12, 13, 10, 0, 0),
      );
      final session = _ControlledTestSession(items: [item]);
      final cam = CameraSessionController(simulatorStarter: (_) async => session);
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      cam.enqueueItems([item]);
      for (var i = 0; i < 40 && cam.activeTransferCount > 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(cam.tasks.length, 1);
      expect(cam.tasks.first.status, TransferStatus.failed);
      expect(cam.tasks.first.errorMessage, contains('写入系统相册失败'));
      expect(cam.isTransferred(item), isFalse);
      expect(savedTempPath, isNotNull);
      expect(await File(savedTempPath!).exists(), isFalse);
    });

    test('enqueueing a new item during final _publishChain flush does not stall at queued 0% (P0-5)', () async {
      final firstSaveStarted = Completer<void>();
      final firstSaveGate = Completer<void>();
      final savedNames = <String>[];

      nativeHandler = (call) async {
        switch (call.method) {
          case 'getTempDirectory':
            return tempDir.path;
          case 'saveToGallery':
            final args = Map<String, Object?>.from(call.arguments as Map);
            final name = args['filename'] as String;
            if (name == 'DSC_A.JPG') {
              if (!firstSaveStarted.isCompleted) firstSaveStarted.complete();
              await firstSaveGate.future;
            }
            savedNames.add(name);
            return true;
          case 'getStringList':
            return const <String>[];
          default:
            return null;
        }
      };

      final itemA = CameraMediaItem(
        id: '0x00010001',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_A.JPG',
        mediaKind: MediaKind.jpeg,
        formatTag: 'JPG',
        sizeBytes: 2048,
        captureDate: DateTime(2026, 12, 13, 10, 0, 1),
      );
      final itemB = CameraMediaItem(
        id: '0x00010002',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_B.JPG',
        mediaKind: MediaKind.jpeg,
        formatTag: 'JPG',
        sizeBytes: 2048,
        captureDate: DateTime(2026, 12, 13, 10, 0, 2),
      );
      final session = _ControlledTestSession(items: [itemB, itemA]);
      final cam = CameraSessionController(simulatorStarter: (_) async => session);
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      cam.enqueueItems([itemA]);
      await firstSaveStarted.future.timeout(const Duration(seconds: 2));
      // At this point `_drainQueue` is waiting on tail `await _publishChain` while `_processingQueue == true`.
      cam.enqueueItems([itemB]);
      firstSaveGate.complete();

      for (var i = 0; i < 60 && cam.activeTransferCount > 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(savedNames, ['DSC_A.JPG', 'DSC_B.JPG']);
      expect(cam.completedTransferCount, 2);
    });

    test('cancelSmartConnect during BSSID bind neither wipes saved wifiBssid nor starts zombie retry (P1-1)', () async {
      final firstBindStarted = Completer<void>();
      final firstBindRelease = Completer<void>();
      var bindCallCount = 0;
      final stored = <String>[];

      nativeHandler = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bindToCurrentCameraWifi':
            return const <String, Object?>{'bound': false};
          case 'bindToCameraWifiDetailed':
            bindCallCount++;
            if (bindCallCount == 1) {
              if (!firstBindStarted.isCompleted) firstBindStarted.complete();
              await firstBindRelease.future;
            }
            return const <String, Object?>{'bound': false};
          case 'cancelWifiBind':
            if (!firstBindRelease.isCompleted) firstBindRelease.complete();
            return null;
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      await store.load();
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'Nikon Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          wifiBssid: '12:34:56:78:9a:bc',
          lastGatewayHost: '192.168.1.1',
          lastConnectedAt: DateTime(2026, 12, 12),
        ),
      );

      final ble = BleGpsController();
      addTearDown(ble.dispose);
      final cam = CameraSessionController(
        savedCameras: store,
        wifiConnector: ({required protocol, required host, required port}) async =>
            throw const SocketException('Not connected'),
      );
      addTearDown(cam.dispose);

      final connectFuture = cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      await firstBindStarted.future.timeout(const Duration(seconds: 2));
      cam.cancelSmartConnect();
      final ok = await connectFuture;

      expect(ok, isFalse);
      expect(bindCallCount, 1, reason: 'Must not spawn zombie second bind after cancel');
      expect(
        store.forBrand(CameraBrand.nikon)?.wifiBssid,
        '12:34:56:78:9a:bc',
        reason: 'Cancelling must never wipe saved BSSID',
      );
    });

    test('same-second burst photos get +1ms monotonic DATE_TAKEN and mid-batch older append reorders ahead (P1-5)', () async {
      final savedRecords = <Map<String, Object?>>[];
      final download1Gate = Completer<void>();
      final download1Started = Completer<void>();

      nativeHandler = (call) async {
        switch (call.method) {
          case 'getTempDirectory':
            return tempDir.path;
          case 'saveToGallery':
            final args = Map<String, Object?>.from(call.arguments as Map);
            savedRecords.add(args);
            return true;
          case 'getStringList':
            return const <String>[];
          default:
            return null;
        }
      };

      final sameSecond = DateTime(2026, 12, 13, 18, 30, 0);
      final earlierShot = DateTime(2026, 12, 13, 18, 29, 0);
      final burst1 = CameraMediaItem(
        id: '0x00010001',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3071.JPG',
        mediaKind: MediaKind.jpeg,
        formatTag: 'JPG',
        sizeBytes: 2048,
        captureDate: sameSecond,
      );
      final burst2 = CameraMediaItem(
        id: '0x00010002',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3072.JPG',
        mediaKind: MediaKind.jpeg,
        formatTag: 'JPG',
        sizeBytes: 2048,
        captureDate: sameSecond,
      );
      final olderMidAppend = CameraMediaItem(
        id: '0x00010000',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3060.JPG',
        mediaKind: MediaKind.jpeg,
        formatTag: 'JPG',
        sizeBytes: 2048,
        captureDate: earlierShot,
      );

      final session = _ControlledTestSession(
        items: [burst2, burst1, olderMidAppend],
      );
      // Pause only the first download so we can append an older shot while burst2 is still queued.
      final gate = Completer<void>();
      session.downloadGate = gate;
      final cam = CameraSessionController(simulatorStarter: (_) async => session);
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      cam.enqueueItems([burst2, burst1]);
      for (var i = 0; i < 30 && session.downloadOrder.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(session.downloadOrder, ['0x00010001']);
      if (!download1Started.isCompleted) download1Started.complete();

      // Append an older shot while burst2 is still queued -> olderMidAppend MUST jump ahead of burst2!
      cam.enqueueItems([olderMidAppend]);
      session.downloadGate = null;
      gate.complete();
      if (!download1Gate.isCompleted) download1Gate.complete();

      for (var i = 0; i < 60 && cam.activeTransferCount > 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(
        session.downloadOrder,
        ['0x00010001', '0x00010000', '0x00010002'],
      );
      expect(savedRecords.length, 3);
      final ts0 = savedRecords[0]['capturedAtMillis'] as int;
      final ts1 = savedRecords[1]['capturedAtMillis'] as int;
      final ts2 = savedRecords[2]['capturedAtMillis'] as int;
      expect(ts0, sameSecond.millisecondsSinceEpoch);
      // Mid-batch older photo preserves its genuine capture timestamp (never clamped forward),
      // while same-second burst2 gets +1 ms tie-breaker over burst1 within the 18:30:00 bucket.
      expect(ts1, earlierShot.millisecondsSinceEpoch);
      expect(ts2, sameSecond.millisecondsSinceEpoch + 1);
    });

    test('video fetchInstantPreview skips 0x90C4 getLargePreview and 128KB fetchExifHeader (P1-3)', () async {
      final video = CameraMediaItem(
        id: '0x00010099',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3076.MOV',
        mediaKind: MediaKind.video,
        formatTag: 'MOV',
        sizeBytes: 255 * 1024 * 1024,
      );
      final session = _ControlledTestSession(items: [video]);
      final cam = CameraSessionController(simulatorStarter: (_) async => session);
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      final preview = await cam.fetchInstantPreview(video);
      expect(preview, isNotNull);
      expect(session.thumbCalls, ['0x00010099']);
      expect(session.largePreviewCalls, isEmpty);
      expect(session.exifHeaderCalls, isEmpty);
    });

    test('StreamedDiskTarget async 2 MiB write chain preserves exact bytes across multi-MB writes (P1-4)', () async {
      nativeHandler = (call) async {
        if (call.method == 'getTempDirectory') return tempDir.path;
        return null;
      };
      final target = await openDiskStreamTarget('async_stream_test.bin');
      expect(target, isNotNull);
      // Stream 5 MiB in 512 KiB chunks with deterministic byte pattern
      const chunkLen = 512 * 1024;
      const numChunks = 10;
      for (var c = 0; c < numChunks; c++) {
        final buf = Uint8List(chunkLen);
        buf.fillRange(0, chunkLen, (c * 31 + 7) & 0xFF);
        await target!.addChunk(buf);
      }
      await target!.finish();

      final written = await File(target.path).readAsBytes();
      expect(written.length, chunkLen * numChunks);
      for (var c = 0; c < numChunks; c++) {
        expect(written[c * chunkLen], (c * 31 + 7) & 0xFF);
        expect(written[(c + 1) * chunkLen - 1], (c * 31 + 7) & 0xFF);
      }
    });

    testWidgets('TransferSheet shows 2.4 GHz speed hint for >=100MB batches and puts downloading item on top (P1-4 + P2-1)', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final gate = Completer<void>();

      nativeHandler = (call) async {
        switch (call.method) {
          case 'bindToCurrentCameraWifi':
            return const <String, Object?>{
              'bound': true,
              'gatewayIp': '192.168.1.1',
              'ssid': 'Z_5_8002847',
              'frequencyMhz': 2437,
              'linkSpeedMbps': 72,
            };
          case 'getTempDirectory':
            return tempDir.path;
          case 'getStringList':
            return const <String>[];
          default:
            return null;
        }
      };

      final vidOld = CameraMediaItem(
        id: '0x00010001',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3064.MOV',
        mediaKind: MediaKind.video,
        formatTag: 'MOV',
        sizeBytes: 255 * 1024 * 1024,
        captureDate: DateTime(2026, 12, 13, 10, 0, 0),
      );
      final vidNew = CameraMediaItem(
        id: '0x00010002',
        storageId: '0x00010001',
        storageLabel: 'SD 1',
        filename: 'DSC_3076.MOV',
        mediaKind: MediaKind.video,
        formatTag: 'MOV',
        sizeBytes: 517 * 1024 * 1024,
        captureDate: DateTime(2026, 12, 13, 10, 5, 0),
      );
      final session = _ControlledTestSession(
        items: [vidNew, vidOld],
        downloadGate: gate,
      );
      final ble = BleGpsController();
      addTearDown(ble.dispose);
      final cam = CameraSessionController(
        wifiConnector: ({required protocol, required host, required port}) async =>
            session,
      );
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
        cam.dispose();
      });

      final connected = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(connected, isTrue);
      expect(cam.isConnectedWifi24Ghz, isTrue);

      cam.enqueueItems([vidNew, vidOld]);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: TransferSheet(controller: cam, onGoDarkroom: () {}),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const Key('hint_transfer_wifi_24ghz')), findsOneWidget);
      expect(find.textContaining('USB-C 数据线直连'), findsOneWidget);

      // Expand task list and verify the actively downloading item (DSC_3064.MOV) appears ABOVE queued DSC_3076.MOV.
      await tester.tap(find.byKey(const Key('btn_transfer_expand_handle')));
      await tester.pump(const Duration(milliseconds: 50));

      final downloadingY = tester.getTopLeft(find.text('DSC_3064.MOV').last).dy;
      final queuedY = tester.getTopLeft(find.text('DSC_3076.MOV').last).dy;
      expect(downloadingY, lessThan(queuedY));

      cam.cancelActiveTransfers();
      if (!gate.isCompleted) gate.complete();
      await tester.pump(const Duration(milliseconds: 50));
    });

    test('smartDownloadConnect auto-prompts to enable Wi-Fi when OFF and seamlessly continues once enabled', () async {
      var wifiEnabled = false;
      var ensureCalls = 0;
      var bindCalls = 0;

      nativeHandler = (call) async {
        switch (call.method) {
          case 'listUsbCameras':
            return const <Object?>[];
          case 'isWifiEnabled':
            return wifiEnabled;
          case 'ensureWifiEnabled':
            ensureCalls++;
            wifiEnabled = true;
            return true;
          case 'bindToCurrentCameraWifi':
            return const <String, Object?>{'bound': false};
          case 'bindToCameraWifiDetailed':
            bindCalls++;
            return const <String, Object?>{
              'bound': true,
              'gatewayIp': '192.168.1.1',
              'ssid': 'Z_5_8002847',
            };
          case 'getStringList':
            return const <String>[];
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      await store.load();
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'Nikon Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          lastConnectedAt: DateTime(2026, 12, 13),
        ),
      );
      final ble = BleGpsController();
      addTearDown(ble.dispose);
      var connectTries = 0;
      final cam = CameraSessionController(
        savedCameras: store,
        wifiConnector: ({required protocol, required host, required port}) async {
          connectTries++;
          if (connectTries == 1) {
            throw const SocketException('Not on camera AP yet');
          }
          return _ControlledTestSession(items: const []);
        },
      );
      addTearDown(cam.dispose);

      final ok = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(ok, isTrue);
      expect(ensureCalls, 1);
      expect(bindCalls, 1);

      // When user keeps Wi-Fi OFF, stop cleanly with clear error and do not invoke bindToCameraWifiDetailed.
      wifiEnabled = false;
      bindCalls = 0;
      nativeHandler = (call) async {
        switch (call.method) {
          case 'listUsbCameras':
            return const <Object?>[];
          case 'isWifiEnabled':
            return false;
          case 'ensureWifiEnabled':
            return false;
          case 'bindToCameraWifiDetailed':
            bindCalls++;
            return const <String, Object?>{'bound': false};
          case 'getStringList':
            return const <String>[];
          default:
            return null;
        }
      };
      final okOff = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(okOff, isFalse);
      expect(bindCalls, 0);
      expect(cam.statusError, contains('Wi-Fi 未开启'));
    });
  });
}
