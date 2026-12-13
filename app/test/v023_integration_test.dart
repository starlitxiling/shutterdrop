import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import 'package:shutterdrop_app/main.dart';
import 'package:shutterdrop_app/src/share/cloud_drop_uploader_io.dart';
import 'package:shutterdrop_app/src/share/guest_drop_types.dart';
import 'package:shutterdrop_app/src/state/ble_gps_controller.dart';
import 'package:shutterdrop_app/src/state/camera_session_controller.dart';
import 'package:shutterdrop_app/src/state/filter_library_controller.dart';
import 'package:shutterdrop_app/src/state/guest_drop_controller.dart';
import 'package:shutterdrop_app/src/state/local_file_camera_session.dart';
import 'package:shutterdrop_app/src/state/platform_bridge.dart';
import 'package:shutterdrop_app/src/state/saved_camera_store.dart';
import 'package:shutterdrop_app/src/theme/shutterdrop_theme.dart';
import 'package:shutterdrop_app/src/ui/camera_pairing_sheet.dart';
import 'package:shutterdrop_app/src/ui/connect_screen.dart';
import 'package:shutterdrop_app/src/ui/gallery_screen.dart';
import 'package:shutterdrop_app/src/ui/guest_drop_screen.dart';

class _StubCameraSession implements CameraSession {
  _StubCameraSession({
    this.brand = CameraBrand.nikon,
    this.connectionKind = CameraConnectionKind.wifiPtpIp,
    List<CameraMediaItem>? items,
    Map<String, Uint8List>? previews,
    this.onListMedia,
    this.onGetThumbnail,
  })  : _items = items ??
            [
              CameraMediaItem(
                id: 'obj_1',
                storageId: 'slot_1',
                storageLabel: 'SD1',
                filename: 'DSC_0001.JPG',
                mediaKind: MediaKind.jpeg,
                formatTag: 'JPG',
                sizeBytes: 1024,
                captureDate: DateTime(2026, 12, 5),
              ),
            ],
        _previews = previews ?? const {};

  final List<CameraMediaItem> _items;
  final Map<String, Uint8List> _previews;
  final Future<List<CameraMediaItem>> Function(int offset, int limit)?
      onListMedia;
  final Future<Uint8List?> Function(String mediaId)? onGetThumbnail;
  int thumbnailCallCount = 0;
  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();
  bool _connected = true;

  @override
  final CameraBrand brand;

  @override
  String get cameraModel => 'NIKON Z 5';

  @override
  String get transportLabel => 'Wi-Fi PTP/IP';

  @override
  final CameraConnectionKind connectionKind;

  @override
  CameraCapabilities get capabilities => const CameraCapabilities();

  @override
  bool get isConnected => _connected;

  @override
  Stream<CameraSessionEvent> get events => _events.stream;

  @override
  Future<List<CameraStorage>> listStorages() async => const [
        CameraStorage(id: 'slot_1', label: 'SD1', slotIndex: 1),
      ];

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    final cb = onListMedia;
    if (cb != null) {
      return cb(offset, limit);
    }
    return _items;
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async {
    thumbnailCallCount++;
    final cb = onGetThumbnail;
    if (cb != null) {
      return cb(mediaId);
    }
    return _previews[mediaId] ??
        JpegFixtureGenerator.generateSceneJpeg(seed: 1, width: 120, height: 80);
  }

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async =>
      _previews[mediaId] ??
      JpegFixtureGenerator.generateSceneJpeg(seed: 2, width: 240, height: 160);

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final data = _previews[mediaId] ?? Uint8List.fromList([1, 2, 3, 4]);
    await onChunk(data);
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}

class _StubGuestDropServerHandle implements GuestDropServerHandle {
  _StubGuestDropServerHandle()
      : expiresAt = DateTime.now().add(const Duration(minutes: 15));

  @override
  String get token => 'LAN_TEST_TOKEN';
  @override
  String get shareUrl => 'http://192.168.43.1:5050/drop/LAN_TEST_TOKEN';
  @override
  int get port => 5050;
  @override
  final DateTime expiresAt;

  final StreamController<GuestDropServerEvent> _events =
      StreamController<GuestDropServerEvent>.broadcast();
  bool _closed = false;

  @override
  Stream<GuestDropServerEvent> get events => _events.stream;

  @override
  bool get isClosed => _closed;

  @override
  Future<void> close() async {
    _closed = true;
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}

class _CountingStubCameraSession extends _StubCameraSession {
  _CountingStubCameraSession({super.connectionKind});

  int previewCalls = 0;

  @override
  Future<Uint8List?> getLargePreview(String mediaId) {
    previewCalls++;
    return super.getLargePreview(mediaId);
  }
}

class _HandshakeFailOnProxyHttpOverrides extends HttpOverrides {
  _HandshakeFailOnProxyHttpOverrides({required this.failRequestIndex});

  final int failRequestIndex;
  int proxyRequestCount = 0;
  int directRequestCount = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final inner = super.createHttpClient(context);
    return _HookedHttpClient(inner, this);
  }
}

class _HookedHttpClient implements HttpClient {
  _HookedHttpClient(this._inner, this._owner);

  final HttpClient _inner;
  final _HandshakeFailOnProxyHttpOverrides _owner;
  bool _hasProxy = false;

  @override
  Duration? get connectionTimeout => _inner.connectionTimeout;

  @override
  set connectionTimeout(Duration? value) => _inner.connectionTimeout = value;

  @override
  bool get autoUncompress => _inner.autoUncompress;

  @override
  set autoUncompress(bool value) => _inner.autoUncompress = value;

  @override
  Duration get idleTimeout => _inner.idleTimeout;

  @override
  set idleTimeout(Duration value) => _inner.idleTimeout = value;

  @override
  int? get maxConnectionsPerHost => _inner.maxConnectionsPerHost;

  @override
  set maxConnectionsPerHost(int? value) =>
      _inner.maxConnectionsPerHost = value;

  @override
  String? get userAgent => _inner.userAgent;

  @override
  set userAgent(String? value) => _inner.userAgent = value;

  @override
  set findProxy(String Function(Uri url)? f) {
    _hasProxy =
        f != null && f(Uri.parse('https://tmpfiles.org/')).contains('PROXY ');
    // Do NOT forward proxy directive to _inner so actual TCP hits loopback HttpServer.
  }

  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    if (_hasProxy) {
      _owner.proxyRequestCount++;
      if (_owner.proxyRequestCount == _owner.failRequestIndex) {
        throw const HandshakeException('simulated proxy TLS interruption');
      }
    } else {
      _owner.directRequestCount++;
    }
    return _inner.postUrl(url);
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DeterministicNon01Random implements math.Random {
  @override
  int nextInt(int max) {
    if (max <= 1) return 0;
    if (max == 0x10000) return 0xABCD;
    return 0x42 % max;
  }

  @override
  double nextDouble() => 0.5;

  @override
  bool nextBool() => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const nativeChannel = MethodChannel('dev.shutterdrop.app/camera');
  const eventsChannel = EventChannel('dev.shutterdrop.app/events');

  final recordedNativeCalls = <MethodCall>[];
  Future<Object?> Function(MethodCall call)? nativeCallOverride;
  MockStreamHandler? eventsStreamHandler;
  MockStreamHandlerEventSink? activeEventSink;

  void emitNativeEvent(Map<String, Object?> payload) {
    activeEventSink?.success(payload);
  }

  setUp(() {
    recordedNativeCalls.clear();
    nativeCallOverride = null;
    activeEventSink = null;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async {
      recordedNativeCalls.add(call);
      if (call.method == 'getCapabilities') {
        if (nativeCallOverride != null) {
          final overridden = await nativeCallOverride!(call);
          if (overridden != null) return overridden;
        }
        return <String, Object?>{
          'platform': 'android',
          'supportsUsbHostPtp': true,
          'supportsWifiNetworkBinding': true,
          'supportsBleGatt': true,
          'supportsNativeGallerySave': true,
          'supportsNativeShare': true,
        };
      }
      if (nativeCallOverride != null) {
        return nativeCallOverride!(call);
      }
      return null;
    });

    eventsStreamHandler = MockStreamHandler.inline(
      onListen: (arguments, events) {
        activeEventSink = events;
      },
      onCancel: (arguments) {
        activeEventSink = null;
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(eventsChannel, eventsStreamHandler);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(eventsChannel, null);
  });

  group('Step D: SavedCameraProfile persistence', () {
    test('serializes/deserializes wifiBssid, bleClientDeviceId, bleClientNonce and handles legacy JSON + clearWifiBssid', () async {
      final stored = <String>[];
      nativeCallOverride = (call) async {
        if (call.method == 'getStringList') return List<String>.from(stored);
        if (call.method == 'setStringList') {
          final args = Map<Object?, Object?>.from(call.arguments as Map);
          stored
            ..clear()
            ..addAll((args['values'] as List).map((e) => e.toString()));
          return null;
        }
        return null;
      };

      // Backward-compatible legacy JSON without new fields
      final legacy = SavedCameraProfile.fromJson(<String, Object?>{
        'brand': 'nikon',
        'displayName': 'NIKON Z 5',
        'wifiSsid': 'Z_5_8002847',
        'wifiPassphrase': 'WNIKONZ5',
        'lastGatewayHost': '192.168.1.1',
        'lastConnectedAt': '2026-12-01T10:00:00Z',
      });
      expect(legacy.wifiBssid, isNull);
      expect(legacy.bleClientDeviceId, isNull);
      expect(legacy.bleClientNonce, isNull);

      // Invalid/placeholder BSSIDs are rejected cleanly
      expect(SavedCameraProfile.normalizeWifiBssid('02:00:00:00:00:00'), isNull);
      expect(SavedCameraProfile.normalizeWifiBssid('ff:ff:ff:ff:ff:ff'), isNull);
      expect(SavedCameraProfile.normalizeWifiBssid('01:11:22:33:44:55'), isNull);
      expect(
        SavedCameraProfile.normalizeWifiBssid('AA:BB:CC:DD:EE:FF'),
        'aa:bb:cc:dd:ee:ff',
      );

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.load();

      await store.upsert(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          wifiBssid: 'AA:BB:CC:DD:EE:FF',
          bleDeviceId: 'D1:22:33:44:55:66',
          bleDeviceName: 'Z 5_8002847',
          bleClientDeviceId: 0x12345678,
          bleClientNonce: 0x9ABCDEF0,
          lastConnectedAt: DateTime(2026, 12, 5, 12),
        ),
      );

      final reloaded = SavedCameraStore();
      addTearDown(reloaded.dispose);
      await reloaded.load();
      final nikon = reloaded.forBrand(CameraBrand.nikon);
      expect(nikon, isNotNull);
      expect(nikon!.wifiBssid, 'aa:bb:cc:dd:ee:ff');
      expect(nikon.bleClientDeviceId, 0x12345678);
      expect(nikon.bleClientNonce, 0x9ABCDEF0);

      // clearWifiBssid clears only BSSID while retaining credentials & BLE IDs
      await reloaded.clearWifiBssid(CameraBrand.nikon);
      final afterClear = reloaded.forBrand(CameraBrand.nikon)!;
      expect(afterClear.wifiBssid, isNull);
      expect(afterClear.wifiSsid, 'Z_5_8002847');
      expect(afterClear.bleClientDeviceId, 0x12345678);
      expect(afterClear.bleClientNonce, 0x9ABCDEF0);
    });
  });

  group('Step C: Local media picker & magic bytes & cleanup', () {
    test('LocalFileCameraSession handles missing extension via JPEG/PNG magic bytes and deletes picked_raw temp file on disconnect', () async {
      final tempRoot = Directory.systemTemp.createTempSync('sd_picked_raw_test_');
      final pickedRawDir = Directory('${tempRoot.path}/picked_raw')..createSync();
      addTearDown(() {
        if (tempRoot.existsSync()) {
          tempRoot.deleteSync(recursive: true);
        }
      });

      final jpegBytes = JpegFixtureGenerator.generateSceneJpeg(
        seed: 9,
        width: 160,
        height: 120,
      );
      final noExtJpg = File('${pickedRawDir.path}/12345_media_item')
        ..writeAsBytesSync(jpegBytes, flush: true);

      // Minimal valid PNG header bytes
      final pngBytes = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00,
      ]);
      final noExtPng = File('${pickedRawDir.path}/67890_png_item')
        ..writeAsBytesSync(pngBytes, flush: true);

      final session = LocalFileCameraSession();
      final itemJpg = await session.addLocalFile(
        PickedLocalFile(
          filePath: noExtJpg.path,
          filename: 'media_item_no_ext',
          sizeBytes: jpegBytes.length,
        ),
      );
      expect(itemJpg.mediaKind, MediaKind.jpeg);
      expect(itemJpg.formatTag, 'JPG');
      expect(await session.getLargePreview(itemJpg.id), isNotNull);

      final itemPng = await session.addLocalFile(
        PickedLocalFile(
          filePath: noExtPng.path,
          filename: 'png_item_no_ext',
          sizeBytes: pngBytes.length,
        ),
      );
      expect(itemPng.mediaKind, MediaKind.jpeg);
      expect(itemPng.formatTag, 'PNG');
      expect(await session.getLargePreview(itemPng.id), equals(pngBytes));

      expect(noExtJpg.existsSync(), isTrue);
      expect(noExtPng.existsSync(), isTrue);
      await session.disconnect();
      expect(noExtJpg.existsSync(), isFalse);
      expect(noExtPng.existsSync(), isFalse);
    });

    testWidgets('ConnectScreen and GalleryScreen expose System Gallery (preferGallery=true) and RAW File Manager (preferGallery=false)', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final pickedGalleryCalls = <bool>[];
      final tempDir = Directory.systemTemp.createTempSync('sd_picker_ui_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final jpgBytes = JpegFixtureGenerator.generateSceneJpeg(seed: 3);
      final file = File('${tempDir.path}/IMG_001.JPG')
        ..writeAsBytesSync(jpgBytes, flush: true);

      nativeCallOverride = (call) async {
        if (call.method == 'pickLocalMediaFile') {
          final args = Map<Object?, Object?>.from(call.arguments as Map);
          pickedGalleryCalls.add(args['preferGallery'] == true);
          return <String, Object?>{
            'filePath': file.path,
            'filename': 'IMG_001.JPG',
            'sizeBytes': jpgBytes.length,
          };
        }
        return null;
      };

      final cam = CameraSessionController();
      addTearDown(cam.dispose);
      final filters = FilterLibraryController();
      addTearDown(filters.dispose);
      final gd = GuestDropController();
      addTearDown(gd.dispose);

      // GalleryScreen empty-state exposes single `从手机导入原片` sheet with
      // `系统相册` (preferGallery=true) and `文件管理（RAW）` (preferGallery=false).
      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: AnimatedBuilder(
              animation: cam,
              builder: (context, _) => GalleryScreen(
                controller: cam,
                filterController: filters,
                onGoConnect: () {},
                onGoTransfers: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(cam.isConnected, isFalse);
      expect(cam.isConnecting, isFalse);
      expect(find.text('从手机导入原片'), findsOneWidget);

      await tester.tap(find.byKey(const Key('btn_open_local_raw')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('row_local_import_gallery')), findsOneWidget);
      expect(find.byKey(const Key('btn_open_local_raw_files')), findsOneWidget);
      await tester.tap(find.byKey(const Key('row_local_import_gallery')));
      for (var i = 0; i < 40 && (cam.isConnecting || !cam.isConnected); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      }
      await tester.pumpAndSettle();
      await tester.runAsync(() => cam.disconnect());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('btn_open_local_raw')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('btn_open_local_raw_files')));
      for (var i = 0; i < 40 && (cam.isConnecting || !cam.isConnected); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      }
      await tester.pumpAndSettle();
      expect(pickedGalleryCalls, [true, false]);
    });
  });

  group('Step E: BLE scan priority, Nikon Blowfish auth, Canon/Sony wakeup, honest sleep', () {
    test('live scan hits with camera mfg data rank strictly above stale bondedDevices and prefer saved clientDeviceId/name', () {
      const staleBonded = NativeBleDevice(
        deviceId: '00:11:22:33:44:55',
        name: 'Z 5_8002847',
        rssi: -45,
        bonded: true,
        isCamera: true,
        fromLiveScan: false,
      );
      const liveOtherNikon = NativeBleDevice(
        deviceId: '7A:8B:9C:0D:1E:2F',
        name: 'Z 6II_1111',
        rssi: -50,
        bonded: false,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x11, 0x22, 0x33, 0x44, 0x01],
      );
      const livePreferredNikon = NativeBleDevice(
        deviceId: '6E:12:34:56:78:9A',
        name: 'Nikon Camera',
        rssi: -62,
        bonded: false,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x78, 0x56, 0x34, 0x12, 0x01],
      );
      const sonyHeadphones = NativeBleDevice(
        deviceId: 'AA:AA:AA:AA:AA:01',
        name: 'WH-1000XM5',
        rssi: -40,
        bonded: true,
        isCamera: false,
        fromLiveScan: true,
        manufacturerCompanyId: SonyBleUuids.companyId,
        manufacturerData: [0x01, 0x02, 0x03],
      );
      const liveSonyCamera = NativeBleDevice(
        deviceId: 'BB:BB:BB:BB:BB:02',
        name: 'ILCE-7RM5',
        rssi: -68,
        bonded: false,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: SonyBleUuids.companyId,
        manufacturerData: [0x03, 0x00, 0x01, 0x00, 0x02, 0x00, 0x21, 0x01, 0xA0],
      );

      final pStale = BleGpsController.devicePriorityFor(
        staleBonded,
        preferredName: 'Z 5_8002847',
        preferredNikonClientDeviceId: 0x12345678,
      );
      final pLiveOther = BleGpsController.devicePriorityFor(
        liveOtherNikon,
        preferredName: 'Z 5_8002847',
        preferredNikonClientDeviceId: 0x12345678,
      );
      final pLivePref = BleGpsController.devicePriorityFor(
        livePreferredNikon,
        preferredName: 'Z 5_8002847',
        preferredNikonClientDeviceId: 0x12345678,
      );
      final pSonyHeadphones = BleGpsController.devicePriorityFor(sonyHeadphones);
      final pSonyCamera = BleGpsController.devicePriorityFor(liveSonyCamera);

      expect(pLiveOther, greaterThan(pStale));
      expect(pLivePref, greaterThan(pLiveOther));
      expect(pSonyCamera, greaterThan(pSonyHeadphones));
    });

    test('Nikon 4-stage Blowfish auth + 00002004 credential decrypt (preserving spaces) + 00002005 [0x01] wake + [0x80] sleep', () async {
      final stored = <String>[];
      final writes = <({String uuid, Uint8List bytes})>[];
      final subscriptions = <({String uuid, bool indication})>[];
      var bleDisconnectCount = 0;
      Uint8List? capturedStage1;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleConnect':
            return true;
          case 'bleSetGpsSyncEnabled':
            return null;
          case 'bleDisconnect':
            bleDisconnectCount++;
            return null;
          case 'bleEnableSubscription':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            subscriptions.add((
              uuid: args['characteristicUuid'].toString().toLowerCase(),
              indication: args['indication'] == true,
            ));
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final raw = args['bytes'] as Uint8List;
            final copy = Uint8List.fromList(raw);
            writes.add((uuid: uuid, bytes: copy));

            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              capturedStage1 = copy;
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            }
            return true;
          case 'bleReadCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            if (uuid == NikonBleUuids.lssControlPointCharacteristic) {
              return Uint8List.fromList([0x00, 0x01]);
            }
            if (uuid == NikonBleUuids.powerControlCharacteristic) {
              return Uint8List.fromList([0x01]);
            }
            if (uuid == NikonBleUuids.connectionConfigCharacteristic &&
                capturedStage1 != null) {
              final key1 = Uint8List.fromList([...ascii.encode('8002847'), 0x00]);
              final key2 = Uint8List.sublistView(capturedStage1!, 9, 17);
              final key12 = Uint8List(16)
                ..setRange(0, 8, key1)
                ..setRange(8, 16, key2);
              final cipher = BlowfishCipher(NikonBlowfishMac.hashBytes(key12));
              final plainSsid = Uint8List(32)
                ..setRange(0, 'Z_5_8002847'.length, ascii.encode('Z_5_8002847'));
              final passWithSpace = 'WNIKON Z5 ';
              final plainPass = Uint8List(64)
                ..setRange(0, passWithSpace.length, ascii.encode(passWithSpace));
              final payload = Uint8List(98);
              payload[0] = 0x01;
              payload.setRange(1, 33, cipher.encryptCbc(plainSsid));
              payload.setRange(33, 97, cipher.encryptCbc(plainPass));
              payload[97] = 0x01;
              return payload;
            }
            return null;
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.load();
      final ble = BleGpsController(savedCameras: store);
      addTearDown(ble.dispose);
      ble.init();

      final connected = await ble.connectByDeviceId(
        'D1:22:33:44:55:66',
        deviceName: 'Z 5_8002847',
      );
      expect(connected, isTrue);

      final outcome = await ble.wakeupCameraWifi(
        brand: CameraBrand.nikon,
        savedCameras: store,
      );
      expect(outcome.succeeded, isTrue);
      expect(outcome.ssid, 'Z_5_8002847');
      expect(outcome.passphrase, 'WNIKON Z5 ');
      expect(outcome.clientDeviceId, isNotNull);
      expect(outcome.clientNonce, isNotNull);

      // Verify post-bond reconnect subscribes all 5 CCCDs in exact SnapBridge order
      // (00002008 -> 0000200a -> 00002000 -> 00002020 -> 00002021) before Stage 1.
      expect(
        subscriptions,
        [
          (
            uuid: NikonBleUuids.lssControlPointCharacteristic,
            indication: false,
          ),
          (
            uuid: NikonBleUuids.lssControlPoint2Characteristic,
            indication: false,
          ),
          (uuid: NikonBleUuids.pairCharacteristic, indication: true),
          (
            uuid: NikonBleUuids.lssStatusCharacteristic2020,
            indication: false,
          ),
          (
            uuid: NikonBleUuids.lssStatusCharacteristic2021,
            indication: false,
          ),
        ],
      );
      // Verify 32-byte 00002002 write, 00002008 ConnectionRequest clear, [0x01] on 00002005, and immediate BLE release
      final write2002 = writes.firstWhere(
        (w) => w.uuid == NikonBleUuids.deviceIdCharacteristic,
      );
      expect(write2002.bytes.length, 32);
      final idx2008Clear = writes.indexWhere(
        (w) =>
            w.uuid == NikonBleUuids.lssControlPointCharacteristic &&
            w.bytes.length == 2 &&
            w.bytes[0] == 0x00 &&
            w.bytes[1] == 0x00,
      );
      final idx2005Wake = writes.indexWhere(
        (w) =>
            w.uuid == NikonBleUuids.connectionEstablishmentCharacteristic &&
            w.bytes.length == 1 &&
            w.bytes[0] == 0x01,
      );
      expect(idx2008Clear, greaterThanOrEqualTo(0));
      expect(idx2005Wake, greaterThan(idx2008Clear));
      expect(bleDisconnectCount, 1);
      expect(ble.isConnected, isFalse);

      // Persisted identity in SavedCameraStore
      final saved = store.forBrand(CameraBrand.nikon)!;
      expect(saved.bleClientDeviceId, outcome.clientDeviceId);
      expect(saved.bleClientNonce, outcome.clientNonce);
      expect(saved.wifiPassphrase, 'WNIKON Z5 ');

      // Reconnect BLE before testing honest remote sleep ([0x80] to 00002005)
      expect(
        await ble.connectByDeviceId(
          'D1:22:33:44:55:66',
          deviceName: 'Z 5_8002847',
        ),
        isTrue,
      );
      final sleepOk = await ble.triggerRemoteSleep(brand: CameraBrand.nikon);
      expect(sleepOk, isTrue);
      expect(
        writes.any(
          (w) =>
              w.uuid == NikonBleUuids.connectionEstablishmentCharacteristic &&
              w.bytes.length == 1 &&
              w.bytes[0] == 0x80,
        ),
        isTrue,
      );
    });

    test('fresh Nikon Blowfish auth forces clientDeviceId low byte 0x01, self-heals dirty v0.2.3 IDs, reuses valid 0x01 IDs, and skips persistence on failed auth', () async {
      final stored = <String>[];
      Uint8List? capturedStage1;
      var failStage1Write = false;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleConnect':
            return true;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              capturedStage1 = copy;
              if (failStage1Write) {
                return false;
              }
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            }
            return true;
          case 'bleReadCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            if (uuid == NikonBleUuids.powerControlCharacteristic) {
              return Uint8List.fromList([0x01]);
            }
            return null;
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.load();

      final ble = BleGpsController(
        savedCameras: store,
        random: _DeterministicNon01Random(),
      );
      addTearDown(ble.dispose);
      ble.init();

      expect(
        await ble.connectByDeviceId('D1:22:33:44:55:66', deviceName: 'Z 5_8002847'),
        isTrue,
      );

      // 1. Failed Stage-1 auth must NOT persist an unauthenticated ID
      failStage1Write = true;
      final failedOutcome = await ble.wakeupCameraWifi(
        brand: CameraBrand.nikon,
        savedCameras: store,
      );
      expect(failedOutcome.succeeded, isFalse);
      expect(store.forBrand(CameraBrand.nikon), isNull);
      expect(stored, isEmpty);

      // 2. Fresh Stage 1-4 auth generates clientDeviceId with 0x01 low byte and persists on success
      failStage1Write = false;
      final outcome = await ble.wakeupCameraWifi(
        brand: CameraBrand.nikon,
        savedCameras: store,
      );
      expect(outcome.succeeded, isTrue);
      expect(outcome.clientDeviceId, isNotNull);
      expect(outcome.clientDeviceId! & 0xFF, 0x01);
      expect(outcome.clientDeviceId, 0xABCDAB01);
      expect(capturedStage1, isNotNull);
      expect(ByteData.sublistView(capturedStage1!).getUint32(9, Endian.little), 0xABCDAB01);
      expect(capturedStage1![9], 0x01);
      expect(store.forBrand(CameraBrand.nikon)?.bleClientDeviceId, 0xABCDAB01);

      // 3. Valid 0x01-suffixed saved ID is reused across subsequent auth
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'D1:22:33:44:55:66',
          bleDeviceName: 'Z 5_8002847',
          bleClientDeviceId: 0x12345601,
          bleClientNonce: 0x22334455,
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );
      await ble.disconnect();
      expect(
        await ble.connectByDeviceId('D1:22:33:44:55:66', deviceName: 'Z 5_8002847'),
        isTrue,
      );
      final reusedOutcome = await ble.wakeupCameraWifi(
        brand: CameraBrand.nikon,
        savedCameras: store,
      );
      expect(reusedOutcome.succeeded, isTrue);
      expect(reusedOutcome.clientDeviceId, 0x12345601);
      expect(reusedOutcome.clientNonce, 0x22334455);
      expect(ByteData.sublistView(capturedStage1!).getUint32(9, Endian.little), 0x12345601);

      // 4. Dirty pre-fix saved ID (low byte != 0x01) is self-healed to 0x01 low byte
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'D1:22:33:44:55:66',
          bleDeviceName: 'Z 5_8002847',
          bleClientDeviceId: 0x11223344,
          bleClientNonce: 0x55667788,
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );
      await ble.disconnect();
      expect(
        await ble.connectByDeviceId('D1:22:33:44:55:66', deviceName: 'Z 5_8002847'),
        isTrue,
      );
      final healedOutcome = await ble.wakeupCameraWifi(
        brand: CameraBrand.nikon,
        savedCameras: store,
      );
      expect(healedOutcome.succeeded, isTrue);
      expect(healedOutcome.clientDeviceId! & 0xFF, 0x01);
      expect(healedOutcome.clientDeviceId, 0xABCDAB01);
      expect(healedOutcome.clientNonce, isNot(0x55667788));
      expect(store.forBrand(CameraBrand.nikon)?.bleClientDeviceId, 0xABCDAB01);
    });

    test('unbonded Nikon connectDevice skips LE bleCreateBond and Round 1 2001/2004/2003 reads, subscribes 5 CCCDs in SnapBridge order, switches to Classic pairing, reconnects fresh RPA, and bonded Nikon reads 2001/2004/2003 in Round 1', () async {
      final bleOps = <String>[];
      final subscriptions = <({String uuid, bool indication})>[];
      final stage1ClientIds = <int>[];
      final stage1Nonces = <int>[];
      final timeWrites = <Uint8List>[];
      var classicBondShouldSucceed = true;
      var connectRound = 0;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'bleStopScan':
            return null;
          case 'bleHasClassicCameraBond':
            return false;
          case 'bleConnect':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            connectRound++;
            bleOps.add('bleConnect:${args['deviceId']}');
            return true;
          case 'bleDisconnect':
            bleOps.add('bleDisconnect');
            return null;
          case 'blePairClassicCamera':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            bleOps.add(
              'blePairClassicCamera:${args['cameraName']}:${args['serverDeviceName']}',
            );
            return classicBondShouldSucceed;
          case 'bleStartScan':
            bleOps.add('bleStartScan');
            scheduleMicrotask(() {
              emitNativeEvent({
                'type': 'ble_device_found',
                'deviceId': 'D5:19:99:DB:13:CD',
                'name': 'Z_5_8002847',
                'rssi': -50,
                'bonded': true,
                'isCamera': true,
                'fromLiveScan': true,
                'manufacturerCompanyId': NikonBleUuids.companyId,
                'manufacturerData': [0x01, 0xAB, 0xCD, 0xAB, 0x01],
              });
            });
            return null;
          case 'bleEnableSubscription':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            subscriptions.add((
              uuid: args['characteristicUuid'].toString().toLowerCase(),
              indication: args['indication'] == true,
            ));
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              bleOps.add('write:2000:stage1');
              final view = ByteData.sublistView(copy);
              stage1ClientIds.add(view.getUint32(9, Endian.little));
              stage1Nonces.add(view.getUint32(13, Endian.little));
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              bleOps.add('write:2000:stage3');
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            } else if (uuid == NikonBleUuids.deviceIdCharacteristic) {
              bleOps.add('write:2002');
            } else if (uuid == NikonBleUuids.timeCharacteristic) {
              timeWrites.add(copy);
              bleOps.add('write:2006');
            }
            return true;
          case 'bleReadCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            if (uuid == NikonBleUuids.powerControlCharacteristic) {
              bleOps.add('read:2001');
              return Uint8List.fromList([0x01]);
            }
            if (uuid == NikonBleUuids.connectionConfigCharacteristic) {
              bleOps.add('read:2004');
              return Uint8List(0);
            }
            if (uuid == NikonBleUuids.serverDeviceNameCharacteristic) {
              bleOps.add('read:2003');
              return Uint8List.fromList([...ascii.encode('Z_5_8002847'), 0x00]);
            }
            if (uuid == NikonBleUuids.lssFeatureCharacteristic) {
              bleOps.add('read:2009');
              return Uint8List.fromList([0x01, 0x00]);
            }
            if (uuid == NikonBleUuids.modelNumberStringCharacteristic) {
              bleOps.add('read:2a24');
              return Uint8List.fromList(ascii.encode('Z 5'));
            }
            if (uuid == NikonBleUuids.lssSerialNumberCharacteristic) {
              bleOps.add('read:200b');
              return Uint8List.fromList(ascii.encode('1352593'));
            }
            if (uuid == NikonBleUuids.firmwareRevisionStringCharacteristic) {
              bleOps.add('read:2a26');
              return Uint8List.fromList(ascii.encode('1.50'));
            }
            return null;
          case 'bleCreateBond':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            bleOps.add('bleCreateBond:${args['deviceId']}');
            return true;
          default:
            return null;
        }
      };

      final ble = BleGpsController(
        random: _DeterministicNon01Random(),
        classicBondSwitchDelay: Duration.zero,
      );
      addTearDown(ble.dispose);
      ble.init();

      const unbondedNikon = NativeBleDevice(
        deviceId: 'DF:80:96:A2:19:DF',
        name: 'Z 5_8002847',
        rssi: -52,
        bonded: false,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x01, 0x00],
      );

      const expectedFiveCccds = [
        (uuid: NikonBleUuids.lssControlPointCharacteristic, indication: false),
        (
          uuid: NikonBleUuids.lssControlPoint2Characteristic,
          indication: false,
        ),
        (uuid: NikonBleUuids.pairCharacteristic, indication: true),
        (uuid: NikonBleUuids.lssStatusCharacteristic2020, indication: false),
        (uuid: NikonBleUuids.lssStatusCharacteristic2021, indication: false),
      ];

      expect(await ble.connectDevice(unbondedNikon), isTrue);
      expect(ble.isConnected, isTrue);
      expect(ble.connectedDeviceId, 'D5:19:99:DB:13:CD');
      expect(
        bleOps.any((op) => op.startsWith('bleCreateBond')),
        isFalse,
        reason: 'Must never call Android LE createBond on Nikon RPA MAC',
      );
      expect(
        subscriptions,
        [...expectedFiveCccds, ...expectedFiveCccds],
      );
      expect(
        timeWrites,
        hasLength(1),
      );
      expect(timeWrites.single.length, 10);
      expect(
        bleOps,
        [
          'bleConnect:DF:80:96:A2:19:DF',
          'write:2000:stage1',
          'write:2000:stage3',
          'write:2002',
          'read:2003',
          'write:2006',
          'read:2009',
          'read:2a24',
          'read:200b',
          'read:2a26',
          'read:2009',
          'bleDisconnect',
          'blePairClassicCamera:Z 5_8002847:Z_5_8002847',
          'bleStartScan',
          'bleConnect:D5:19:99:DB:13:CD',
          'write:2000:stage1',
          'write:2000:stage3',
          'write:2002',
          'read:2001',
          'read:2004',
          'read:2003',
        ],
      );
      expect(connectRound, 2);
      expect(stage1ClientIds.length, 2);
      expect(stage1ClientIds[1], stage1ClientIds[0]);
      expect(stage1Nonces[1], stage1Nonces[0]);

      // Rejected / timed-out Classic pairing must NOT leave a fake connected state
      await ble.disconnect();
      bleOps.clear();
      subscriptions.clear();
      classicBondShouldSucceed = false;
      expect(await ble.connectDevice(unbondedNikon), isFalse);
      expect(ble.isConnected, isFalse);
      expect(ble.connectedDeviceId, isNull);
      expect(ble.connectedDeviceName, isNull);
      expect(ble.lastError, isNotNull);

      // Already-bonded Nikon skips Classic pairing completely and reads 2001/2004/2003 in Round 1
      bleOps.clear();
      subscriptions.clear();
      classicBondShouldSucceed = true;
      const bondedNikon = NativeBleDevice(
        deviceId: 'D5:19:99:DB:13:CD',
        name: 'Z_5_8002847',
        rssi: -52,
        bonded: true,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x01, 0x00],
      );

      expect(await ble.connectDevice(bondedNikon), isTrue);
      expect(subscriptions, expectedFiveCccds);
      expect(
        bleOps,
        [
          'bleConnect:D5:19:99:DB:13:CD',
          'write:2000:stage1',
          'write:2000:stage3',
          'write:2002',
          'read:2001',
          'read:2004',
          'read:2003',
        ],
      );
    });

    test('scanForSavedCamera resolves rotated Nikon RPA MAC early and smartDownloadConnect dials fresh RPA instead of stale MAC', () async {
      final dialedBleIds = <String>[];
      final bindCalls = <Map<Object?, Object?>>[];
      final stored = <String>[];

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStartScan':
            // Emit stale bonded hit (fromLiveScan: false), wrong Nikon, then matching 0x0399 clientDeviceId rotated RPA
            scheduleMicrotask(() {
              emitNativeEvent({
                'type': 'ble_device_found',
                'deviceId': '11:22:33:44:55:66',
                'name': 'Z_5_8002847',
                'rssi': -40,
                'bonded': true,
                'isCamera': true,
                'fromLiveScan': false,
              });
              emitNativeEvent({
                'type': 'ble_device_found',
                'deviceId': 'AA:00:00:00:00:99',
                'name': 'Z 6II_9999999',
                'rssi': -55,
                'bonded': false,
                'isCamera': true,
                'fromLiveScan': true,
                'manufacturerCompanyId': NikonBleUuids.companyId,
                'manufacturerData': [0x01, 0x99, 0x88, 0x77, 0x00],
              });
              emitNativeEvent({
                'type': 'ble_device_found',
                'deviceId': 'D5:19:99:DB:13:CD',
                'name': 'Nikon Camera',
                'rssi': -61,
                'bonded': false,
                'isCamera': true,
                'fromLiveScan': true,
                'manufacturerCompanyId': NikonBleUuids.companyId,
                'manufacturerData': [0x01, 0x56, 0x34, 0x12, 0x00],
              });
            });
            return null;
          case 'bleStopScan':
            return null;
          case 'bleConnect':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            dialedBleIds.add(args['deviceId'].toString());
            return true;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            }
            return true;
          case 'bindToCurrentCameraWifi':
            return <String, Object?>{'bound': false};
          case 'bindToCameraWifiDetailed':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            bindCalls.add(args);
            return <String, Object?>{
              'bound': true,
              'ssid': 'Z_5_8002847',
              'bssid': 'aa:bb:cc:dd:ee:ff',
              'gatewayIp': '192.168.1.1',
            };
          default:
            return null;
        }
      };

      final profileForScan = SavedCameraProfile(
        brand: CameraBrand.nikon,
        displayName: 'NIKON Z 5',
        wifiSsid: 'Z_5_8002847',
        wifiPassphrase: 'WNIKONZ5',
        lastGatewayHost: '192.168.1.1',
        bleDeviceId: 'DF:80:96:A2:19:DF',
        bleDeviceName: 'Z 5_8002847',
        bleClientDeviceId: 0x12345601,
        bleClientNonce: 0x22334455,
        lastConnectedAt: DateTime(2026, 12, 6),
      );

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.rememberCamera(profileForScan);

      final ble = BleGpsController(savedCameras: store);
      addTearDown(ble.dispose);
      ble.init();

      // 1. Direct scanForSavedCamera picks rotated RPA early
      final found = await ble.scanForSavedCamera(
        brand: CameraBrand.nikon,
        saved: profileForScan,
        timeout: const Duration(seconds: 2),
      );
      expect(found, isNotNull);
      expect(found!.deviceId, 'D5:19:99:DB:13:CD');

      // 2. smartDownloadConnect dials fresh RPA MAC instead of stale DF:80:96:A2:19:DF
      var wifiAttempts = 0;
      final cam = CameraSessionController(
        savedCameras: store,
        wifiConnector: ({required protocol, required host, required port}) async {
          wifiAttempts++;
          if (wifiAttempts == 1) {
            throw const SocketException('Not on wifi yet');
          }
          return _StubCameraSession(brand: CameraBrand.nikon);
        },
      );
      addTearDown(cam.dispose);

      final connected = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(connected, isTrue);
      expect(dialedBleIds, ['D5:19:99:DB:13:CD']);
      expect(
        dialedBleIds.contains('DF:80:96:A2:19:DF'),
        isFalse,
        reason: 'Must dial fresh rotated RPA MAC rather than stale saved MAC',
      );
      expect(
        store.forBrand(CameraBrand.nikon)?.bleDeviceName,
        'Z 5_8002847',
        reason: 'Generic "Nikon Camera" scan label must not overwrite saved real name',
      );

      // 3. wakePowerOffCameraAndConnect and sleepBackAndDisconnect also call scanForSavedCamera & preserve real name
      await cam.disconnect();
      await ble.disconnect();
      dialedBleIds.clear();
      var scanCalls = 0;
      final prevOverride = nativeCallOverride!;
      nativeCallOverride = (call) async {
        if (call.method == 'bleStartScan') {
          scanCalls++;
        }
        return prevOverride(call);
      };

      final wakeOk = await cam.wakePowerOffCameraAndConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(wakeOk, isTrue);
      expect(scanCalls, greaterThanOrEqualTo(1));
      expect(dialedBleIds, ['D5:19:99:DB:13:CD']);
      expect(store.forBrand(CameraBrand.nikon)?.bleDeviceName, 'Z 5_8002847');

      await ble.disconnect();
      dialedBleIds.clear();
      final prevScanCalls = scanCalls;
      await cam.sleepBackAndDisconnect(ble: ble);
      expect(scanCalls, greaterThan(prevScanCalls));
      expect(dialedBleIds, ['D5:19:99:DB:13:CD']);
      expect(cam.lastSleepNotice, contains('已发送远程休眠指令'));
      expect(store.forBrand(CameraBrand.nikon)?.bleDeviceName, 'Z 5_8002847');
    });

    test('connectDevice short-circuits via bleHasClassicCameraBond before auth even when live RPA reports bonded=false, reads 2001/2004/2003 in Round 1, and preserves real name over generic Nikon Camera', () async {
      final bleOps = <String>[];
      final subscriptions = <({String uuid, bool indication})>[];
      final stored = <String>[];
      Map<Object?, Object?>? bondCheckArgs;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStopScan':
            return null;
          case 'bleConnect':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            bleOps.add('bleConnect:${args['deviceId']}');
            return true;
          case 'bleDisconnect':
            bleOps.add('bleDisconnect');
            return null;
          case 'bleHasClassicCameraBond':
            bondCheckArgs = Map<Object?, Object?>.from(call.arguments as Map);
            bleOps.add('bleHasClassicCameraBond');
            return true;
          case 'blePairClassicCamera':
            bleOps.add('blePairClassicCamera');
            return true;
          case 'bleEnableSubscription':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            subscriptions.add((
              uuid: args['characteristicUuid'].toString().toLowerCase(),
              indication: args['indication'] == true,
            ));
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              bleOps.add('write:2000:stage1');
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              bleOps.add('write:2000:stage3');
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            }
            return true;
          case 'bleReadCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            if (uuid == NikonBleUuids.powerControlCharacteristic) {
              bleOps.add('read:2001');
              return Uint8List.fromList([0x01]);
            }
            if (uuid == NikonBleUuids.connectionConfigCharacteristic) {
              bleOps.add('read:2004');
              return Uint8List(0);
            }
            if (uuid == NikonBleUuids.serverDeviceNameCharacteristic) {
              bleOps.add('read:2003');
              return Uint8List.fromList([...ascii.encode('Z_5_8002847'), 0x00]);
            }
            return null;
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'DF:80:96:A2:19:DF',
          bleDeviceName: 'Z_5_8002847',
          bleClientDeviceId: 0x12345601,
          bleClientNonce: 0x22334455,
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );

      final ble = BleGpsController(
        savedCameras: store,
        classicBondSwitchDelay: Duration.zero,
      );
      addTearDown(ble.dispose);
      ble.init();

      const standbyRpaDevice = NativeBleDevice(
        deviceId: 'D5:19:99:DB:13:CD',
        name: 'Nikon Camera',
        rssi: -54,
        bonded: false,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x01, 0x56, 0x34, 0x12, 0x01],
      );

      expect(await ble.connectDevice(standbyRpaDevice), isTrue);
      expect(ble.isConnected, isTrue);
      expect(ble.connectedDeviceId, 'D5:19:99:DB:13:CD');
      expect(ble.connectedDeviceName, 'Z_5_8002847');
      expect(store.forBrand(CameraBrand.nikon)?.bleDeviceName, 'Z_5_8002847');
      expect(bleOps.contains('bleHasClassicCameraBond'), isTrue);
      expect(bleOps.contains('bleDisconnect'), isFalse);
      expect(bleOps.contains('blePairClassicCamera'), isFalse);
      expect(
        subscriptions,
        [
          (
            uuid: NikonBleUuids.lssControlPointCharacteristic,
            indication: false,
          ),
          (
            uuid: NikonBleUuids.lssControlPoint2Characteristic,
            indication: false,
          ),
          (uuid: NikonBleUuids.pairCharacteristic, indication: true),
          (
            uuid: NikonBleUuids.lssStatusCharacteristic2020,
            indication: false,
          ),
          (
            uuid: NikonBleUuids.lssStatusCharacteristic2021,
            indication: false,
          ),
        ],
      );
      expect(
        bleOps,
        [
          'bleConnect:D5:19:99:DB:13:CD',
          'bleHasClassicCameraBond',
          'write:2000:stage1',
          'write:2000:stage3',
          'read:2001',
          'read:2004',
          'read:2003',
        ],
      );
      expect(bondCheckArgs?['cameraName'], 'Nikon Camera');
      expect(bondCheckArgs?['serverDeviceName'], isNull);
      expect(bondCheckArgs?['fallbackName'], 'Z_5_8002847');
    });

    test('generic Nikon Camera advertisement with existing saved name and no Classic bond reads 00002003 and passes concrete serverDeviceName to blePairClassicCamera', () async {
      final bleOps = <String>[];
      final stored = <String>[];
      Map<Object?, Object?>? pairArgs;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStopScan':
            return null;
          case 'bleHasClassicCameraBond':
            bleOps.add('bleHasClassicCameraBond');
            return false;
          case 'bleConnect':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            bleOps.add('bleConnect:${args['deviceId']}');
            return true;
          case 'bleDisconnect':
            bleOps.add('bleDisconnect');
            return null;
          case 'blePairClassicCamera':
            pairArgs = Map<Object?, Object?>.from(call.arguments as Map);
            bleOps.add(
              'blePairClassicCamera:${pairArgs!['cameraName']}:${pairArgs!['serverDeviceName']}',
            );
            return true;
          case 'bleStartScan':
            bleOps.add('bleStartScan');
            scheduleMicrotask(() {
              emitNativeEvent({
                'type': 'ble_device_found',
                'deviceId': 'D5:19:99:DB:13:CD',
                'name': 'Z_6II_9001234',
                'rssi': -50,
                'bonded': true,
                'isCamera': true,
                'fromLiveScan': true,
                'manufacturerCompanyId': NikonBleUuids.companyId,
                'manufacturerData': [0x01, 0x56, 0x34, 0x12, 0x01],
              });
            });
            return null;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              bleOps.add('write:2000:stage1');
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              bleOps.add('write:2000:stage3');
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('9001234'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            } else if (uuid == NikonBleUuids.deviceIdCharacteristic) {
              bleOps.add('write:2002');
            } else if (uuid == NikonBleUuids.timeCharacteristic) {
              bleOps.add('write:2006');
            }
            return true;
          case 'bleReadCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            if (uuid == NikonBleUuids.powerControlCharacteristic) {
              bleOps.add('read:2001');
              return Uint8List.fromList([0x01]);
            }
            if (uuid == NikonBleUuids.connectionConfigCharacteristic) {
              bleOps.add('read:2004');
              return Uint8List(0);
            }
            if (uuid == NikonBleUuids.serverDeviceNameCharacteristic) {
              bleOps.add('read:2003');
              return Uint8List.fromList([...ascii.encode('Z_6II_9001234'), 0x00]);
            }
            if (uuid == NikonBleUuids.lssFeatureCharacteristic) {
              bleOps.add('read:2009');
              return Uint8List.fromList([0x01, 0x00]);
            }
            if (uuid == NikonBleUuids.modelNumberStringCharacteristic) {
              bleOps.add('read:2a24');
              return Uint8List.fromList(ascii.encode('Z 6II'));
            }
            if (uuid == NikonBleUuids.lssSerialNumberCharacteristic) {
              bleOps.add('read:200b');
              return Uint8List.fromList(ascii.encode('9001234'));
            }
            if (uuid == NikonBleUuids.firmwareRevisionStringCharacteristic) {
              bleOps.add('read:2a26');
              return Uint8List.fromList(ascii.encode('1.60'));
            }
            return null;
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'DF:80:96:A2:19:DF',
          bleDeviceName: 'Z_5_8002847',
          bleClientDeviceId: 0x12345601,
          bleClientNonce: 0x22334455,
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );

      final ble = BleGpsController(
        savedCameras: store,
        classicBondSwitchDelay: Duration.zero,
      );
      addTearDown(ble.dispose);
      ble.init();

      const genericAdvertisedNikon = NativeBleDevice(
        deviceId: 'AA:BB:CC:DD:EE:01',
        name: 'Nikon Camera',
        rssi: -50,
        bonded: false,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x01, 0x00],
      );

      expect(await ble.connectDevice(genericAdvertisedNikon), isTrue);
      expect(pairArgs?['cameraName'], 'Z_6II_9001234');
      expect(pairArgs?['serverDeviceName'], 'Z_6II_9001234');
      expect(
        bleOps,
        [
          'bleConnect:AA:BB:CC:DD:EE:01',
          'bleHasClassicCameraBond',
          'write:2000:stage1',
          'write:2000:stage3',
          'write:2002',
          'read:2003',
          'write:2006',
          'read:2009',
          'read:2a24',
          'read:200b',
          'read:2a26',
          'read:2009',
          'bleHasClassicCameraBond',
          'bleDisconnect',
          'blePairClassicCamera:Z_6II_9001234:Z_6II_9001234',
          'bleStartScan',
          'bleConnect:D5:19:99:DB:13:CD',
          'write:2000:stage1',
          'write:2000:stage3',
          'write:2002',
          'read:2001',
          'read:2004',
          'read:2003',
        ],
      );
    });

    test('when serverDeviceName flips bleHasClassicCameraBond to true after auth, connectDevice runs full post-auth reads to decrypt 2004 Wi-Fi credentials', () async {
      final bleOps = <String>[];
      final stored = <String>[];
      Uint8List? capturedStage1;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStopScan':
            return null;
          case 'bleConnect':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            bleOps.add('bleConnect:${args['deviceId']}');
            return true;
          case 'bleHasClassicCameraBond':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final sName = args['serverDeviceName']?.toString();
            bleOps.add('bleHasClassicCameraBond:${sName ?? 'null'}');
            return sName == 'Z_6II_9001234';
          case 'blePairClassicCamera':
            bleOps.add('blePairClassicCamera');
            return true;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              capturedStage1 = copy;
              bleOps.add('write:2000:stage1');
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              bleOps.add('write:2000:stage3');
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('9001234'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            } else if (uuid == NikonBleUuids.deviceIdCharacteristic) {
              bleOps.add('write:2002');
            } else if (uuid == NikonBleUuids.timeCharacteristic) {
              bleOps.add('write:2006');
            }
            return true;
          case 'bleReadCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            if (uuid == NikonBleUuids.powerControlCharacteristic) {
              bleOps.add('read:2001');
              return Uint8List.fromList([0x01]);
            }
            if (uuid == NikonBleUuids.connectionConfigCharacteristic &&
                capturedStage1 != null) {
              bleOps.add('read:2004');
              final key1 = Uint8List.fromList([...ascii.encode('9001234'), 0x00]);
              final key2 = Uint8List.sublistView(capturedStage1!, 9, 17);
              final key12 = Uint8List(16)
                ..setRange(0, 8, key1)
                ..setRange(8, 16, key2);
              final cipher = BlowfishCipher(NikonBlowfishMac.hashBytes(key12));
              final plainSsid = Uint8List(32)
                ..setRange(
                  0,
                  'Z_6II_9001234'.length,
                  ascii.encode('Z_6II_9001234'),
                );
              final plainPass = Uint8List(64)
                ..setRange(0, 'WNIKONZ62'.length, ascii.encode('WNIKONZ62'));
              final payload = Uint8List(98);
              payload[0] = 0x01;
              payload.setRange(1, 33, cipher.encryptCbc(plainSsid));
              payload.setRange(33, 97, cipher.encryptCbc(plainPass));
              payload[97] = 0x01;
              return payload;
            }
            if (uuid == NikonBleUuids.serverDeviceNameCharacteristic) {
              bleOps.add('read:2003');
              return Uint8List.fromList([...ascii.encode('Z_6II_9001234'), 0x00]);
            }
            if (uuid == NikonBleUuids.lssFeatureCharacteristic) {
              bleOps.add('read:2009');
              return Uint8List.fromList([0x01, 0x00]);
            }
            if (uuid == NikonBleUuids.modelNumberStringCharacteristic) {
              bleOps.add('read:2a24');
              return Uint8List.fromList(ascii.encode('Z 6II'));
            }
            if (uuid == NikonBleUuids.lssSerialNumberCharacteristic) {
              bleOps.add('read:200b');
              return Uint8List.fromList(ascii.encode('9001234'));
            }
            if (uuid == NikonBleUuids.firmwareRevisionStringCharacteristic) {
              bleOps.add('read:2a26');
              return Uint8List.fromList(ascii.encode('1.60'));
            }
            return null;
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.load();

      final ble = BleGpsController(
        savedCameras: store,
        classicBondSwitchDelay: Duration.zero,
      );
      addTearDown(ble.dispose);
      ble.init();

      const genericAdvertisedNikon = NativeBleDevice(
        deviceId: 'AA:BB:CC:DD:EE:02',
        name: 'Nikon Camera',
        rssi: -50,
        bonded: false,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x01, 0x00],
      );

      expect(await ble.connectDevice(genericAdvertisedNikon), isTrue);
      expect(bleOps.contains('blePairClassicCamera'), isFalse);
      expect(
        bleOps,
        [
          'bleConnect:AA:BB:CC:DD:EE:02',
          'bleHasClassicCameraBond:null',
          'write:2000:stage1',
          'write:2000:stage3',
          'write:2002',
          'read:2003',
          'write:2006',
          'read:2009',
          'read:2a24',
          'read:200b',
          'read:2a26',
          'read:2009',
          'bleHasClassicCameraBond:Z_6II_9001234',
          'write:2000:stage1',
          'write:2000:stage3',
          'write:2002',
          'read:2001',
          'read:2004',
          'read:2003',
        ],
      );
      expect(store.forBrand(CameraBrand.nikon)?.wifiSsid, 'Z_6II_9001234');
      expect(store.forBrand(CameraBrand.nikon)?.wifiPassphrase, 'WNIKONZ62');
    });

    test('connectDevice ignores concurrent duplicate calls while in-flight and resets state cleanly', () async {
      final connectGate = Completer<bool>();
      var bleConnectCount = 0;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'bleStopScan':
            return null;
          case 'bleConnect':
            bleConnectCount++;
            return connectGate.future;
          default:
            return null;
        }
      };

      final ble = BleGpsController(classicBondSwitchDelay: Duration.zero);
      addTearDown(ble.dispose);
      ble.init();

      const cam = NativeBleDevice(
        deviceId: 'E6:9D:82:A5:B4:C7',
        name: 'Z_5_8002847',
        rssi: -48,
        bonded: false,
        isCamera: true,
        fromLiveScan: true,
      );

      final firstFuture = ble.connectDevice(cam);
      await Future<void>.delayed(Duration.zero);
      expect(ble.isConnecting, isTrue);
      expect(ble.connectingDeviceId, 'E6:9D:82:A5:B4:C7');

      final secondResult = await ble.connectDevice(cam);
      expect(secondResult, isFalse);
      expect(bleConnectCount, 1);

      connectGate.complete(false);
      expect(await firstFuture, isFalse);
      expect(ble.isConnecting, isFalse);
      expect(ble.connectingDeviceId, isNull);
    });

    test('GATT status=19 and GATT_STATUS(19) surface clear SnapBridge/pairing-mode error message', () async {
      final ble = BleGpsController();
      addTearDown(ble.dispose);
      ble.init();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      const expectedMsg =
          '相机主动断开蓝牙连接（GATT status=19）：每台手机独立配对，但相机同一时间仅能连接 1 台手机。请先关闭 SnapBridge 或其他已连手机的蓝牙，并在相机「连接到智能设备 → 选择智能设备」切换到本机（首次配对请进入「配对(蓝牙) → 开始配对」）后重试';

      emitNativeEvent({
        'type': 'ble_error',
        'status': 19,
        'operation': 'connectGatt',
        'message': 'connectGatt failed: GATT_STATUS(19) — newState=0',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ble.lastError, expectedMsg);

      ble.clearError();
      expect(ble.lastError, isNull);

      emitNativeEvent({
        'type': 'ble_error',
        'operation': 'connectGatt',
        'message': 'connectGatt failed: GATT_STATUS(19) — newState=0',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ble.lastError, expectedMsg);
    });

    test('Canon BLE wakeup driver and Sony adv/CC06-CC07 (no CC02 write) and honest disconnected sleep', () async {
      final writes = <({String uuid, Uint8List bytes})>[];
      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'bleConnect':
            return true;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final bytes = Uint8List.fromList(args['bytes'] as Uint8List);
            writes.add((uuid: uuid, bytes: bytes));
            if (uuid == CanonBleUuids.wifiCommandCharacteristic &&
                bytes.length == 1 &&
                bytes[0] == 0x01) {
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': CanonBleUuids.wifiStatusCharacteristic,
                  'bytes': [0x01],
                });
              });
            }
            return true;
          case 'bleReadCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            if (uuid == CanonBleUuids.wifiSsidCharacteristic) {
              return Uint8List.fromList(utf8.encode('EOS_R5_AP\x00'));
            }
            if (uuid == CanonBleUuids.wifiPasswordCharacteristic) {
              return Uint8List.fromList(utf8.encode('CANON PASS\x00'));
            }
            if (uuid == SonyBleUuids.wifiSsidCharacteristic) {
              return Uint8List.fromList(utf8.encode('DIRECT-XY00:ILCE-7RM5\x00'));
            }
            if (uuid == SonyBleUuids.wifiPasswordCharacteristic) {
              return Uint8List.fromList(utf8.encode('SONYPASS1\x00'));
            }
            return null;
          default:
            return null;
        }
      };

      final ble = BleGpsController();
      addTearDown(ble.dispose);
      ble.init();

      // 1. Canon wakeup + [0x00] sleep
      expect(
        await ble.connectByDeviceId('C1:00:00:00:00:01', deviceName: 'Canon EOS R5'),
        isTrue,
      );
      final canonOutcome = await ble.wakeupCameraWifi(brand: CameraBrand.canon);
      expect(canonOutcome.succeeded, isTrue);
      expect(canonOutcome.ssid, 'EOS_R5_AP');
      expect(canonOutcome.passphrase, 'CANON PASS');
      expect(await ble.triggerRemoteSleep(brand: CameraBrand.canon), isTrue);
      expect(
        writes.any(
          (w) =>
              w.uuid == CanonBleUuids.wifiCommandCharacteristic &&
              w.bytes.length == 1 &&
              w.bytes[0] == 0x00,
        ),
        isTrue,
      );

      // 2. Sony adv + CC06/CC07 read with ZERO writes to CC02
      writes.clear();
      emitNativeEvent({
        'type': 'ble_device_found',
        'deviceId': 'S1:00:00:00:00:02',
        'name': 'ILCE-7RM5',
        'rssi': -52,
        'bonded': true,
        'isCamera': true,
        'fromLiveScan': true,
        'manufacturerCompanyId': SonyBleUuids.companyId,
        'manufacturerData': [0x03, 0x00, 0x01, 0x00, 0x02, 0x00, 0x21, 0x01, 0xA0],
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await ble.disconnect();
      expect(
        await ble.connectByDeviceId('S1:00:00:00:00:02', deviceName: 'ILCE-7RM5'),
        isTrue,
      );
      final sonyOutcome = await ble.wakeupCameraWifi(brand: CameraBrand.sony);
      expect(sonyOutcome.succeeded, isFalse);
      expect(sonyOutcome.ssid, 'DIRECT-XY00:ILCE-7RM5');
      expect(sonyOutcome.passphrase, 'SONYPASS1');
      expect(sonyOutcome.sonyAdvInfo?.wirelessPowerOnEnabled, isTrue);
      expect(sonyOutcome.sonyAdvInfo?.wifiHandoverSupported, isTrue);
      expect(
        writes.where((w) => w.uuid == SonyBleUuids.cameraControlCharacteristic),
        isEmpty,
      );

      // 3. Honest sleep when BLE is disconnected
      await ble.disconnect();
      final cam = CameraSessionController(
        simulatorStarter: (brand) async => _StubCameraSession(brand: brand),
      );
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);
      await cam.sleepBackAndDisconnect(ble: ble);
      expect(cam.isConnected, isFalse);
      expect(cam.lastSleepNotice, contains('蓝牙未连接'));
      expect(cam.lastSleepNotice, isNot(contains('已发送远程休眠指令')));
    });
  });

  group('Step F: BSSID auto-join fallback & VPN hijack short-circuit', () {
    test('stale wifiBssid triggers clearWifiBssid and immediate SSID-only retry', () async {
      final stored = <String>[];
      final bindCalls = <Map<String, Object?>>[];
      nativeCallOverride = (call) async {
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
            return <String, Object?>{'bound': false};
          case 'bindToCameraWifiDetailed':
            final args = Map<String, Object?>.from(call.arguments as Map);
            bindCalls.add(args.map((k, v) => MapEntry(k.toString(), v)));
            if (args['bssid'] != null) {
              return <String, Object?>{'bound': false};
            }
            return <String, Object?>{
              'bound': true,
              'ssid': 'Z_5_8002847',
              'bssid': '12:22:33:44:55:66',
              'gatewayIp': '192.168.1.1',
            };
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.load();
      await store.upsert(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          wifiBssid: 'aa:bb:cc:dd:ee:ff',
          lastConnectedAt: DateTime(2026, 12, 5),
        ),
      );

      final cam = CameraSessionController(
        savedCameras: store,
        wifiConnector: ({required protocol, required host, required port}) async =>
            _StubCameraSession(brand: CameraBrand.nikon),
      );
      addTearDown(cam.dispose);
      final ble = BleGpsController();
      addTearDown(ble.dispose);

      // Connect skipping Level 2 quick probe by making first host attempt succeed only after bind
      var connectAttempts = 0;
      final cam2 = CameraSessionController(
        savedCameras: store,
        wifiConnector: ({required protocol, required host, required port}) async {
          connectAttempts++;
          if (connectAttempts == 1) {
            throw const SocketException('Not on camera wifi yet');
          }
          return _StubCameraSession(brand: CameraBrand.nikon);
        },
      );
      addTearDown(cam2.dispose);

      final ok = await cam2.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(ok, isTrue);
      expect(bindCalls.length, 2);
      expect(bindCalls[0]['bssid'], 'aa:bb:cc:dd:ee:ff');
      expect(bindCalls[1].containsKey('bssid'), isFalse);
      expect(store.forBrand(CameraBrand.nikon)!.wifiBssid, '12:22:33:44:55:66');
    });

    testWidgets('VPN active + <500ms failure short-circuits retries and renders diagnostic card in ConnectScreen', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      var vpnOpenCalls = 0;
      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'bindToCurrentCameraWifi':
            return <String, Object?>{
              'bound': true,
              'ssid': 'Z_5_8002847',
              'gatewayIp': '192.168.1.1',
            };
          case 'isVpnActive':
            return true;
          case 'openVpnSettings':
            vpnOpenCalls++;
            return true;
          default:
            return null;
        }
      };

      var wifiConnectCalls = 0;
      final cam = CameraSessionController(
        wifiConnector: ({required protocol, required host, required port}) async {
          wifiConnectCalls++;
          throw const SocketException('Connection reset by peer');
        },
      );
      addTearDown(cam.dispose);
      await cam.savedCameras.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'Nikon Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          lastConnectedAt: DateTime(2026, 12, 8),
        ),
      );
      final ble = BleGpsController();
      addTearDown(ble.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: ConnectScreen(
              controller: cam,
              bleController: ble,
              onConnectedGoGallery: () {},
              onConnectedGoTransfers: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('btn_smart_download_photos')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();

      expect(cam.vpnHijackDetected, isTrue);
      // Short-circuited after the very first fast reset instead of retrying all hosts/levels
      expect(wifiConnectCalls, 1);
      expect(find.textContaining('VPN'), findsOneWidget);
      expect(find.byKey(const Key('btn_connect_help')), findsOneWidget);

      await tester.tap(find.byKey(const Key('btn_connect_help')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('btn_open_vpn_settings')), findsOneWidget);

      await tester.tap(find.byKey(const Key('btn_open_vpn_settings')));
      await tester.pumpAndSettle();
      expect(vpnOpenCalls, 1);
    });
  });

  group('Step G: 5G dual-network Guest Drop, honest errors, proxy/timeout/batch rules, and offline fallback UI', () {
    test('startDropFromMedia keeps camera Wi-Fi bound (never calls unbindCameraWifi) and uses bindToCellularInternet -> unbindCellularInternet', () async {
      final cam = CameraSessionController(
        wifiConnector: ({required protocol, required host, required port}) async =>
            _StubCameraSession(connectionKind: CameraConnectionKind.wifiPtpIp),
      );
      addTearDown(cam.dispose);
      await cam.connectWifi(
        protocol: WifiProtocol.nikonPtpIp,
        host: '192.168.1.1',
        port: 15740,
      );

      recordedNativeCalls.clear();
      nativeCallOverride = (call) async {
        if (call.method == 'bindToCellularInternet') return true;
        return null;
      };

      final callOrder = <String>[];
      final gd = GuestDropController(
        lanServerStarter: ({
          required photos,
          required photographerCard,
          required ttlMinutes,
          advertisedIp,
        }) async =>
            _StubGuestDropServerHandle(),
        cloudUploader: ({
          required relayBaseUrl,
          required photos,
          required photographerCard,
          required ttlMinutes,
        }) async {
          callOrder.add('upload');
          return CloudDropUploadResult(
            token: 't1',
            shareUrl: 'https://tmpfiles.org/1/a.jpg',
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
      expect(
        recordedNativeCalls.any((c) => c.method == 'unbindCameraWifi'),
        isFalse,
        reason: '5G drop must NEVER tear down camera Wi-Fi',
      );
      final netMethods = recordedNativeCalls
          .map((c) => c.method)
          .where((m) =>
              m == 'bindToCellularInternet' || m == 'unbindCellularInternet')
          .toList();
      expect(netMethods, ['bindToCellularInternet', 'unbindCellularInternet']);
    });

    test('guards >60MB RAW batches over 5G cloud relay', () async {
      var uploadCalled = false;
      final gd = GuestDropController(
        lanServerStarter: ({
          required photos,
          required photographerCard,
          required ttlMinutes,
          advertisedIp,
        }) async =>
            _StubGuestDropServerHandle(),
        cloudUploader: ({
          required relayBaseUrl,
          required photos,
          required photographerCard,
          required ttlMinutes,
        }) async {
          uploadCalled = true;
          return CloudDropUploadResult(
            token: 'x',
            shareUrl: 'https://tmpfiles.org/x',
            expiresAt: DateTime.now().add(const Duration(minutes: 10)),
          );
        },
      );
      addTearDown(gd.dispose);

      final bigPhoto = GuestDropPhoto(
        id: 'p1',
        filename: 'HUGE.NEF',
        mimeType: 'image/x-nikon-nef',
        bytes: Uint8List(61 * 1024 * 1024),
      );
      final ok = await gd.startDropFromPhotos([bigPhoto]);
      expect(ok, isFalse);
      expect(uploadCalled, isFalse);
      expect(gd.lastError, contains('60 MB'));
    });

    test('classifies SocketException / HandshakeException / TimeoutException, computes dynamic timeout, and enforces atomic multi-provider batch fallback', () async {
      expect(
        classifyCloudDropError(const SocketException('No route to host')).reason,
        CloudDropFailureReason.noCellularOrInternet,
      );
      expect(
        classifyCloudDropError(const HandshakeException('CERT_ERR')).reason,
        CloudDropFailureReason.tlsOrProxyBlocked,
      );
      expect(
        classifyCloudDropError(TimeoutException('timeout')).reason,
        CloudDropFailureReason.timeout,
      );

      expect(computeCloudDropUploadTimeout(1024).inSeconds, 45);
      expect(
        computeCloudDropUploadTimeout(20 * 1024 * 1024).inSeconds,
        103,
      );

      // Local HTTP servers to test atomic batch fallback (photo #1 fails -> switches; photo #2 fails -> does NOT switch)
      final previousHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        var primaryHits = 0;
        var backupHits = 0;
        var primaryFailOnSecondPhoto = false;
        final primaryServer =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(primaryServer.close);
        primaryServer.listen((req) async {
          primaryHits++;
          await req.drain<void>();
          if (!primaryFailOnSecondPhoto || primaryHits == 2) {
            req.response.statusCode = 500;
            await req.response.close();
            return;
          }
          req.response.statusCode = 200;
          req.response.write(jsonEncode({
            'data': {
              'url': 'http://127.0.0.1:${primaryServer.port}/dl/$primaryHits.jpg'
            }
          }));
          await req.response.close();
        });

        final backupServer =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(backupServer.close);
        backupServer.listen((req) async {
          backupHits++;
          await req.drain<void>();
          req.response.statusCode = 200;
          req.response.write(jsonEncode({
            'data': {
              'url': 'http://127.0.0.1:${backupServer.port}/dl/$backupHits.jpg'
            }
          }));
          await req.response.close();
        });

        final providers = [
          BuiltInCloudProvider(
            name: 'p1',
            uploadUrl: 'http://127.0.0.1:${primaryServer.port}/upload',
            kind: BuiltInCloudProviderKind.tmpfiles,
          ),
          BuiltInCloudProvider(
            name: 'p2',
            uploadUrl: 'http://127.0.0.1:${backupServer.port}/upload',
            kind: BuiltInCloudProviderKind.tmpfiles,
          ),
        ];

        final photos = [
          GuestDropPhoto(
            id: 'p1',
            filename: 'A.JPG',
            mimeType: 'image/jpeg',
            bytes: Uint8List.fromList([1, 2, 3]),
          ),
          GuestDropPhoto(
            id: 'p2',
            filename: 'B.JPG',
            mimeType: 'image/jpeg',
            bytes: Uint8List.fromList([4, 5, 6]),
          ),
        ];

        // Case 1: photo #1 fails on primary -> switches cleanly to backup for whole batch
        final res = await uploadGuestDropToRelay(
          relayBaseUrl: '',
          photos: photos,
          photographerCard: const PhotographerCard(),
          ttlMinutes: 15,
          builtInProviders: providers,
          proxyLoader: () async => null,
        );
        expect(res.photoLinks.length, 2);
        expect(backupHits, 2);

        // Case 2: photo #1 succeeds on primary, photo #2 fails on primary -> throws WITHOUT mixing backup host
        primaryHits = 0;
        backupHits = 0;
        primaryFailOnSecondPhoto = true;
        await expectLater(
          uploadGuestDropToRelay(
            relayBaseUrl: '',
            photos: photos,
            photographerCard: const PhotographerCard(),
            ttlMinutes: 15,
            builtInProviders: providers,
            proxyLoader: () async => null,
          ),
          throwsA(isA<CloudDropUploadException>()),
        );
        expect(backupHits, 0);
      } finally {
        HttpOverrides.global = previousHttpOverrides;
      }
    });

    testWidgets('GuestDropScreen shows Nearby Share + Unbind/Hotspot fallback buttons on noCellularOrInternet and VPN button on tlsOrProxyBlocked', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      var vpnOpenCalls = 0;
      nativeCallOverride = (call) async {
        if (call.method == 'isVpnActive') return true;
        if (call.method == 'bindToCellularInternet') return true;
        if (call.method == 'openVpnSettings') {
          vpnOpenCalls++;
          return true;
        }
        return null;
      };

      CloudDropFailureReason modeError =
          CloudDropFailureReason.noCellularOrInternet;

      final cam = CameraSessionController(
        simulatorStarter: (brand) async => _StubCameraSession(brand: brand),
      );
      addTearDown(cam.dispose);
      await cam.connectBrandSimulator(CameraBrand.nikon);

      final filters = FilterLibraryController();
      addTearDown(filters.dispose);

      final gd = GuestDropController(
        lanServerStarter: ({
          required photos,
          required photographerCard,
          required ttlMinutes,
          advertisedIp,
        }) async =>
            _StubGuestDropServerHandle(),
        cloudUploader: ({
          required relayBaseUrl,
          required photos,
          required photographerCard,
          required ttlMinutes,
        }) async {
          if (modeError == CloudDropFailureReason.noCellularOrInternet) {
            throw const CloudDropUploadException(
              '当前无可用蜂窝网络',
              reason: CloudDropFailureReason.noCellularOrInternet,
            );
          }
          throw const CloudDropUploadException(
            'TLS 握手被代理拦截',
            reason: CloudDropFailureReason.tlsOrProxyBlocked,
          );
        },
      );
      addTearDown(gd.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: GuestDropScreen(
              cameraController: cam,
              filterController: filters,
              guestDropController: gd,
              onGoConnect: () {},
              onGoGallery: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final createBtn = find.byKey(const Key('btn_create_guest_drop'));
      await tester.scrollUntilVisible(createBtn, 200);
      await tester.pumpAndSettle();
      await tester.tap(createBtn);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('btn_fallback_nearby_share')), findsOneWidget);
      expect(find.byKey(const Key('btn_fallback_hotspot')), findsOneWidget);

      // Tap '断开相机 Wi-Fi，改开热点扫码' -> calls unbindCameraWifi, switches to LAN mode,
      // and immediately starts a local QR session from preserved bytes
      recordedNativeCalls.clear();
      await tester.tap(find.byKey(const Key('btn_fallback_hotspot')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pumpAndSettle();
      expect(
        recordedNativeCalls.any((c) => c.method == 'unbindCameraWifi'),
        isTrue,
      );
      expect(gd.mode, GuestDropMode.lanHotspot);
      expect(gd.hasActiveSession, isTrue);
      expect(gd.activeSessionMode, GuestDropMode.lanHotspot);

      // Reset active LAN session, reconnect camera, and switch back to cloudRelay to trigger tlsOrProxyBlocked with active VPN
      await gd.destroySession();
      await cam.connectBrandSimulator(CameraBrand.nikon);
      gd.setMode(GuestDropMode.cloudRelay);
      modeError = CloudDropFailureReason.tlsOrProxyBlocked;
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(createBtn, 200);
      await tester.pumpAndSettle();
      await tester.tap(createBtn);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();

      final vpnBtn = find.byKey(const Key('btn_guest_open_vpn_settings'));
      expect(vpnBtn, findsOneWidget);
      await tester.tap(vpnBtn);
      await tester.pumpAndSettle();
      expect(vpnOpenCalls, 1);
    });
  });

  group('Step I: P0/P1/P2 review polish checks', () {
    test('rememberCamera clears stale wifiBssid when SSID switches and smartDownloadConnect ignores Body A BSSID for Body B', () async {
      final stored = <String>[];
      final bindCalls = <Map<Object?, Object?>>[];
      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bindToCameraWifiDetailed':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            bindCalls.add(args);
            return <String, Object?>{
              'bound': true,
              'ssid': args['ssid'],
              'bssid': '22:33:44:55:66:77',
              'gatewayIp': '192.168.1.1',
            };
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          wifiBssid: 'AA:BB:CC:DD:EE:01',
          lastConnectedAt: DateTime(2026, 12, 5),
        ),
      );
      expect(store.forBrand(CameraBrand.nikon)?.wifiBssid, 'aa:bb:cc:dd:ee:01');

      // Switching body SSID without an explicit BSSID drops Body A's stale BSSID.
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 8',
          wifiSsid: 'Z_8_9999999',
          wifiPassphrase: 'WNIKONZ8',
          lastGatewayHost: '192.168.1.1',
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );
      expect(store.forBrand(CameraBrand.nikon)?.wifiBssid, isNull);

      // Re-seed Body A with BSSID, then override SSID with Body B in smartDownloadConnect.
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          wifiBssid: 'AA:BB:CC:DD:EE:01',
          lastConnectedAt: DateTime(2026, 12, 5),
        ),
      );

      var attempts = 0;
      final cam = CameraSessionController(
        savedCameras: store,
        wifiConnector: ({required protocol, required host, required port}) async {
          attempts++;
          if (attempts == 1) {
            throw const SocketException('Not on wifi yet');
          }
          return _StubCameraSession(brand: CameraBrand.nikon);
        },
      );
      addTearDown(cam.dispose);
      final ble = BleGpsController();
      addTearDown(ble.dispose);

      final ok = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
        overrideSsid: 'Z_8_9999999',
      );
      expect(ok, isTrue);
      expect(bindCalls, isNotEmpty);
      expect(bindCalls.first.containsKey('bssid'), isFalse);
      expect(store.forBrand(CameraBrand.nikon)?.wifiSsid, 'Z_8_9999999');
      expect(store.forBrand(CameraBrand.nikon)?.wifiBssid, '22:33:44:55:66:77');
    });

    test('GuestDropController requireCellularRoute short-circuits no-SIM phones and hotspot fallback reuses preserved bytes without re-reading camera', () async {
      final countingSession = _CountingStubCameraSession(
        connectionKind: CameraConnectionKind.wifiPtpIp,
      );
      final cam = CameraSessionController(
        wifiConnector: ({required protocol, required host, required port}) async =>
            countingSession,
      );
      addTearDown(cam.dispose);
      await cam.connectWifi(
        protocol: WifiProtocol.nikonPtpIp,
        host: '192.168.1.1',
        port: 15740,
      );

      nativeCallOverride = (call) async {
        if (call.method == 'bindToCellularInternet') return false;
        if (call.method == 'getLocalIpAddress') return '192.168.43.1';
        return null;
      };

      var uploaderCalls = 0;
      final gd = GuestDropController(
        lanServerStarter: ({
          required photos,
          required photographerCard,
          required ttlMinutes,
          advertisedIp,
        }) async =>
            _StubGuestDropServerHandle(),
        cloudUploader: ({
          required relayBaseUrl,
          required photos,
          required photographerCard,
          required ttlMinutes,
        }) async {
          uploaderCalls++;
          return CloudDropUploadResult(
            token: 'unused',
            shareUrl: 'https://example.com',
            expiresAt: DateTime.now().add(const Duration(minutes: 10)),
          );
        },
      );
      addTearDown(gd.dispose);

      final ok5g = await gd.startDropFromMedia(
        items: cam.filteredMedia,
        cam: cam,
        filters: FilterLibraryController(),
      );
      expect(ok5g, isFalse);
      expect(uploaderCalls, 0);
      expect(gd.lastFailureReason, CloudDropFailureReason.noCellularOrInternet);
      expect(countingSession.previewCalls, 1);

      recordedNativeCalls.clear();
      final okHotspot = await gd.disconnectCameraWifiAndSwitchToHotspot();
      expect(okHotspot, isTrue);
      expect(
        recordedNativeCalls.any((c) => c.method == 'unbindCameraWifi'),
        isTrue,
      );
      expect(gd.mode, GuestDropMode.lanHotspot);
      expect(gd.hasActiveSession, isTrue);
      expect(gd.activeSessionMode, GuestDropMode.lanHotspot);
      expect(gd.activePhotos.length, 1);
      expect(
        countingSession.previewCalls,
        1,
        reason: 'Hotspot fallback must reuse cached bytes rather than re-reading disconnected camera',
      );
    });

    test('uploadViaBuiltInProviders clears photoLinks across HandshakeException proxy->DIRECT retry', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      var hitCount = 0;
      server.listen((req) async {
        hitCount++;
        await req.drain<void>();
        req.response.statusCode = 200;
        req.response.write(jsonEncode({
          'data': {'url': 'http://127.0.0.1:${server.port}/dl/$hitCount.jpg'},
        }));
        await req.response.close();
      });

      final overrides = _HandshakeFailOnProxyHttpOverrides(failRequestIndex: 2);
      final photos = [
        GuestDropPhoto(
          id: 'p1',
          filename: 'A.JPG',
          mimeType: 'image/jpeg',
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
        GuestDropPhoto(
          id: 'p2',
          filename: 'B.JPG',
          mimeType: 'image/jpeg',
          bytes: Uint8List.fromList([4, 5, 6]),
        ),
      ];

      final res = await HttpOverrides.runWithHttpOverrides(
        () => uploadViaBuiltInProviders(
          photos,
          providers: [
            BuiltInCloudProvider(
              name: 'local-test',
              uploadUrl: 'http://127.0.0.1:${server.port}/upload',
              kind: BuiltInCloudProviderKind.tmpfiles,
            ),
          ],
          proxyLoader: () async => '127.0.0.1:7890',
        ),
        overrides,
      );

      expect(overrides.proxyRequestCount, 2);
      expect(overrides.directRequestCount, 2);
      expect(res.photoLinks.length, 2);
    });

    test('BleGpsController cancels stage waiters immediately when bleWriteCharacteristic fails', () async {
      var failOnByte = 0x01;
      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'bleConnect':
            return true;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final raw = args['bytes'] as Uint8List;
            if (uuid == NikonBleUuids.pairCharacteristic &&
                raw.isNotEmpty &&
                raw[0] == failOnByte) {
              return false;
            }
            if (uuid == NikonBleUuids.pairCharacteristic && raw[0] == 0x01) {
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(raw, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            }
            return true;
          default:
            return null;
        }
      };

      final ble = BleGpsController();
      addTearDown(ble.dispose);
      ble.init();

      expect(
        await ble.connectByDeviceId('N1:00:00:00:00:01', deviceName: 'Z 5_1'),
        isTrue,
      );
      final failStage1 = await ble
          .wakeupCameraWifi(brand: CameraBrand.nikon)
          .timeout(const Duration(seconds: 2));
      expect(failStage1.succeeded, isFalse);

      failOnByte = 0x03;
      final failStage3 = await ble
          .wakeupCameraWifi(brand: CameraBrand.nikon)
          .timeout(const Duration(seconds: 2));
      expect(failStage3.succeeded, isFalse);
    });

    test('sleepBackAndDisconnect runs Nikon Blowfish auth on reconnect before [0x80] and disconnects timed-out GATT handles', () async {
      final stored = <String>[];
      final writes = <({String uuid, Uint8List bytes})>[];
      var hangBleConnect = false;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStartScan':
            scheduleMicrotask(() {
              emitNativeEvent({
                'type': 'ble_device_found',
                'deviceId': 'AA:BB:CC:DD:EE:11',
                'name': 'Z 5_8002847',
                'rssi': -50,
                'bonded': true,
                'isCamera': true,
                'fromLiveScan': true,
              });
            });
            return true;
          case 'bleConnect':
            if (hangBleConnect) {
              await Future<void>.delayed(const Duration(milliseconds: 4200));
            }
            return true;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            writes.add((uuid: uuid, bytes: copy));
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            }
            return true;
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'AA:BB:CC:DD:EE:11',
          bleDeviceName: 'Z 5_8002847',
          bleClientDeviceId: 0x11223344,
          bleClientNonce: 0x55667788,
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );

      final cam = CameraSessionController(
        savedCameras: store,
        simulatorStarter: (brand) async => _StubCameraSession(brand: brand),
      );
      addTearDown(cam.dispose);
      final ble = BleGpsController();
      addTearDown(ble.dispose);
      ble.init();

      await cam.connectBrandSimulator(CameraBrand.nikon);
      await cam.sleepBackAndDisconnect(ble: ble);

      expect(cam.lastSleepNotice, contains('已发送远程休眠指令'));
      final pairStages = writes
          .where((w) => w.uuid == NikonBleUuids.pairCharacteristic)
          .map((w) => w.bytes[0])
          .toList();
      expect(pairStages, [0x01, 0x03]);
      final sleepIdx = writes.indexWhere(
        (w) =>
            w.uuid == NikonBleUuids.connectionEstablishmentCharacteristic &&
            w.bytes.length == 1 &&
            w.bytes[0] == 0x80,
      );
      final stage3Idx = writes.lastIndexWhere(
        (w) => w.uuid == NikonBleUuids.pairCharacteristic && w.bytes[0] == 0x03,
      );
      expect(sleepIdx, greaterThan(stage3Idx));

      // Reconnect timeout (>4s) must clean up GATT handle via bleDisconnect
      await ble.disconnect();
      recordedNativeCalls.clear();
      hangBleConnect = true;
      await cam.connectBrandSimulator(CameraBrand.nikon);
      await cam.sleepBackAndDisconnect(
        ble: ble,
        connectTimeout: const Duration(seconds: 4),
      );
      expect(
        recordedNativeCalls.any((c) => c.method == 'bleDisconnect'),
        isTrue,
      );
    });

    test('VPN fast-reset guard ignores Network is unreachable / No route to host', () async {
      Object errorToThrow = const SocketException(
        'Network is unreachable',
        osError: OSError('Network is unreachable', 101),
      );
      nativeCallOverride = (call) async {
        if (call.method == 'isVpnActive') return true;
        if (call.method == 'bindToCameraWifiDetailed') {
          return <String, Object?>{
            'bound': true,
            'ssid': 'Z_5_8002847',
            'gatewayIp': '192.168.1.1',
          };
        }
        return null;
      };

      final cam = CameraSessionController(
        wifiConnector: ({required protocol, required host, required port}) async {
          throw errorToThrow;
        },
      );
      addTearDown(cam.dispose);

      expect(
        await cam.connectWifi(
          protocol: WifiProtocol.nikonPtpIp,
          host: '192.168.1.1',
          port: 15740,
          bindOsWifi: true,
          ssid: 'Z_5_8002847',
          passphrase: 'WNIKONZ5',
        ),
        isFalse,
      );
      expect(cam.vpnHijackDetected, isFalse);

      errorToThrow = const SocketException(
        'No route to host',
        osError: OSError('No route to host', 113),
      );
      expect(
        await cam.connectWifi(
          protocol: WifiProtocol.nikonPtpIp,
          host: '192.168.1.1',
          port: 15740,
          bindOsWifi: true,
          ssid: 'Z_5_8002847',
          passphrase: 'WNIKONZ5',
        ),
        isFalse,
      );
      expect(cam.vpnHijackDetected, isFalse);

      errorToThrow = const SocketException('Connection reset by peer');
      final res = await cam.connectWifi(
        protocol: WifiProtocol.nikonPtpIp,
        host: '192.168.1.1',
        port: 15740,
        bindOsWifi: true,
        ssid: 'Z_5_8002847',
        passphrase: 'WNIKONZ5',
      );
      expect(res, isFalse);
      expect(cam.vpnHijackDetected, isTrue);
    });

    test('BLE disconnect during in-flight Stage 1 write does not leak an unhandled async error', () async {
      final uncaughtErrors = <Object>[];
      await runZonedGuarded(() async {
        nativeCallOverride = (call) async {
          switch (call.method) {
            case 'bleConnect':
              return true;
            case 'bleEnableSubscription':
              return true;
            case 'bleWriteCharacteristic':
              final args = Map<Object?, Object?>.from(call.arguments as Map);
              final uuid = args['characteristicUuid'].toString().toLowerCase();
              if (uuid == NikonBleUuids.pairCharacteristic) {
                emitNativeEvent({
                  'type': 'ble_state',
                  'state': 'disconnected',
                });
                await Future<void>.delayed(Duration.zero);
                return false;
              }
              return true;
            default:
              return null;
          }
        };

        final ble = BleGpsController();
        addTearDown(ble.dispose);
        ble.init();

        expect(
          await ble.connectByDeviceId(
            'N1:00:00:00:00:02',
            deviceName: 'Z_5_8002847',
          ),
          isTrue,
        );
        final outcome = await ble.wakeupCameraWifi(brand: CameraBrand.nikon);
        expect(outcome.succeeded, isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }, (error, _) {
        uncaughtErrors.add(error);
      });
      expect(uncaughtErrors, isEmpty);
    });

    test('smartDownloadConnect retries Nikon BLE reconnect and wakeupCameraWifi ONCE on mid-auth status=19 drop without re-scanning', () async {
      final stored = <String>[];
      final dialedIds = <String>[];
      var scanCalls = 0;
      var wakeWrites = 0;
      var authAttempt = 0;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStartScan':
            scanCalls++;
            scheduleMicrotask(() {
              emitNativeEvent({
                'type': 'ble_device_found',
                'deviceId': 'E9:F7:1B:A2:F0:C6',
                'name': 'Nikon Camera',
                'rssi': -52,
                'bonded': false,
                'isCamera': true,
                'fromLiveScan': true,
                'manufacturerCompanyId': NikonBleUuids.companyId,
                'manufacturerData': [0x01, 0x01, 0x56, 0x34, 0x12],
              });
            });
            return null;
          case 'bleStopScan':
            return null;
          case 'bleConnect':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            dialedIds.add(args['deviceId'].toString());
            authAttempt++;
            return true;
          case 'bleDisconnect':
            return null;
          case 'bleSetGpsSyncEnabled':
            return null;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              if (authAttempt == 1) {
                emitNativeEvent({
                  'type': 'ble_error',
                  'status': 19,
                  'operation': 'connectGatt',
                  'message': 'GATT_STATUS(19)',
                });
                emitNativeEvent({
                  'type': 'ble_state',
                  'state': 'disconnected',
                });
                await Future<void>.delayed(Duration.zero);
                return false;
              }
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            } else if (uuid ==
                NikonBleUuids.connectionEstablishmentCharacteristic) {
              if (copy.length == 1 && copy[0] == 0x01) {
                wakeWrites++;
              }
            }
            return true;
          case 'bleReadCharacteristic':
            return Uint8List(0);
          case 'bindToCurrentCameraWifi':
            return <String, Object?>{'bound': false};
          case 'bindToCameraWifiDetailed':
            return <String, Object?>{
              'bound': true,
              'ssid': 'Z_5_8002847',
              'bssid': 'aa:bb:cc:dd:ee:ff',
              'gatewayIp': '192.168.1.1',
            };
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'DF:80:96:A2:19:DF',
          bleDeviceName: 'Z_5_8002847',
          bleClientDeviceId: 0x12345601,
          bleClientNonce: 0x22334455,
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );

      final ble = BleGpsController(savedCameras: store);
      addTearDown(ble.dispose);
      ble.init();

      var wifiAttempts = 0;
      final cam = CameraSessionController(
        savedCameras: store,
        wifiConnector: ({required protocol, required host, required port}) async {
          wifiAttempts++;
          if (wifiAttempts == 1) {
            throw const SocketException('Not on wifi yet');
          }
          return _StubCameraSession(brand: CameraBrand.nikon);
        },
      );
      addTearDown(cam.dispose);

      final connected = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(connected, isTrue);
      expect(scanCalls, 1);
      expect(dialedIds, ['E9:F7:1B:A2:F0:C6', 'E9:F7:1B:A2:F0:C6']);
      expect(wakeWrites, 1);
      expect(ble.lastError, isNull);
    });

    test('BleGpsController.connectDevice on already Classic-bonded Nikon retries once on mid-auth disconnect and succeeds', () async {
      final stored = <String>[];
      final bleOps = <String>[];
      var connectAttempts = 0;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStopScan':
            return null;
          case 'bleHasClassicCameraBond':
            return true;
          case 'bleConnect':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            connectAttempts++;
            bleOps.add('bleConnect:${args['deviceId']}');
            return true;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              bleOps.add('write:2000:stage1');
              if (connectAttempts == 1) {
                emitNativeEvent({
                  'type': 'ble_error',
                  'status': 19,
                  'operation': 'connectGatt',
                  'message': 'GATT_STATUS(19)',
                });
                emitNativeEvent({
                  'type': 'ble_state',
                  'state': 'disconnected',
                });
                await Future<void>.delayed(Duration.zero);
                return false;
              }
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              bleOps.add('write:2000:stage3');
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            }
            return true;
          case 'bleReadCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            if (uuid == NikonBleUuids.serverDeviceNameCharacteristic) {
              return Uint8List.fromList([...ascii.encode('Z_5_8002847'), 0x00]);
            }
            return Uint8List(0);
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.load();

      final ble = BleGpsController(
        savedCameras: store,
        classicBondSwitchDelay: Duration.zero,
        reconnectRetryDelay: Duration.zero,
      );
      addTearDown(ble.dispose);
      ble.init();

      const device = NativeBleDevice(
        deviceId: 'E9:F7:1B:A2:F0:C6',
        name: 'Z_5_8002847',
        rssi: -50,
        bonded: false,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x01, 0x01, 0x56, 0x34, 0x12],
      );

      expect(await ble.connectDevice(device), isTrue);
      expect(connectAttempts, 2);
      expect(ble.isConnected, isTrue);
      expect(ble.lastError, isNull);
      expect(bleOps, [
        'bleConnect:E9:F7:1B:A2:F0:C6',
        'write:2000:stage1',
        'bleConnect:E9:F7:1B:A2:F0:C6',
        'write:2000:stage1',
        'write:2000:stage3',
      ]);
    });

    test('BleGpsController.connectDevice retries once on cold bleConnect()==false with status=19 and succeeds', () async {
      final stored = <String>[];
      var connectAttempts = 0;
      String? retryServiceUuid;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleHasClassicCameraBond':
            return true;
          case 'bleConnect':
            connectAttempts++;
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            if (connectAttempts == 1) {
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_error',
                  'status': 19,
                  'operation': 'connectGatt',
                  'message': 'connectGatt failed: GATT_STATUS(19) — newState=0',
                });
              });
              return false;
            }
            retryServiceUuid = args['serviceUuid'] as String?;
            return true;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            }
            return true;
          case 'bleReadCharacteristic':
            return Uint8List(0);
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'E9:F7:1B:A2:F0:C6',
          bleDeviceName: 'Z_5_8002847',
          bleClientDeviceId: 0x00123456,
          bleClientNonce: 0x11223344,
          lastConnectedAt: DateTime(2026, 12, 7),
        ),
      );
      final ble = BleGpsController(
        savedCameras: store,
        classicBondSwitchDelay: Duration.zero,
        reconnectRetryDelay: Duration.zero,
      );
      addTearDown(ble.dispose);
      ble.init();

      const device = NativeBleDevice(
        deviceId: 'E9:F7:1B:A2:F0:C6',
        name: 'Z_5_8002847',
        rssi: -52,
        bonded: false,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x01, 0x01, 0x56, 0x34, 0x12],
      );

      expect(await ble.connectDevice(device), isTrue);
      expect(connectAttempts, 2);
      expect(retryServiceUuid, NikonBleUuids.smartDeviceService);
      expect(ble.isConnected, isTrue);
      expect(ble.lastError, isNull);
    });

    test('sleepBackAndDisconnect skips cachedId dial when live BLE scan finds no camera', () async {
      final stored = <String>[];
      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStartScan':
            return true;
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'AA:BB:CC:DD:EE:11',
          bleDeviceName: 'Z 5_8002847',
          bleClientDeviceId: 0x11223344,
          bleClientNonce: 0x55667788,
          lastConnectedAt: DateTime(2026, 12, 7),
        ),
      );
      final cam = CameraSessionController(
        savedCameras: store,
        simulatorStarter: (brand) async => _StubCameraSession(brand: brand),
      );
      addTearDown(cam.dispose);
      final ble = BleGpsController(savedCameras: store);
      addTearDown(ble.dispose);
      ble.init();

      await cam.connectBrandSimulator(CameraBrand.nikon);
      recordedNativeCalls.clear();

      await cam.sleepBackAndDisconnect(
        ble: ble,
        scanTimeout: const Duration(milliseconds: 50),
      );

      expect(
        recordedNativeCalls.any((c) => c.method == 'bleStartScan'),
        isTrue,
      );
      expect(
        recordedNativeCalls.any((c) => c.method == 'bleConnect'),
        isFalse,
      );
      expect(cam.isConnected, isFalse);
    });

    testWidgets('ConnectScreen adapts unpaired guided-pair vs paired hero actions and triggers callback', (tester) async {
      final store = SavedCameraStore();
      final cam = CameraSessionController(
        savedCameras: store,
        simulatorStarter: (brand) async => _StubCameraSession(brand: brand),
      );
      addTearDown(cam.dispose);
      final ble = BleGpsController(savedCameras: store);
      addTearDown(ble.dispose);

      var guidedOpened = false;
      var repairedOpened = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: ConnectScreen(
              controller: cam,
              bleController: ble,
              onConnectedGoGallery: () {},
              onConnectedGoTransfers: () {},
              onOpenGuidedPairing: ({initialBrand}) async {
                guidedOpened = true;
              },
              onOpenBleCompanion: () => repairedOpened = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pairBtn = find.byKey(const Key('btn_guided_pair_camera'));
      expect(pairBtn, findsOneWidget);
      await tester.tap(pairBtn);
      await tester.pumpAndSettle();
      expect(guidedOpened, isTrue);

      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847_SnapBridge',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'AA:BB:CC:DD:EE:11',
          bleDeviceName: 'Z_5_8002847',
          lastConnectedAt: DateTime(2026, 12, 8),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('btn_guided_pair_camera')), findsNothing);
      final repairBtn = find.byKey(const Key('row_hero_ble_pairing'));
      expect(repairBtn, findsOneWidget);
      await tester.ensureVisible(repairBtn);
      await tester.tap(repairBtn);
      await tester.pumpAndSettle();
      expect(repairedOpened, isTrue);
    });

    testWidgets('ShutterDropApp(enableDeveloperTools: false) hides debug tools, simulators, and home utility clutter', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final cam = CameraSessionController();
      addTearDown(cam.dispose);
      final ble = BleGpsController();
      addTearDown(ble.dispose);

      await tester.pumpWidget(
        ShutterDropApp(
          cameraController: cam,
          bleController: ble,
          enableDeveloperTools: false,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('btn_open_debug_tools')), findsNothing);
      expect(find.byKey(const Key('btn_open_ble_gps')), findsNothing);
      expect(find.byKey(const Key('btn_sim_power_off_wake')), findsNothing);
      expect(find.text('连接助手'), findsNothing);
      expect(find.byKey(const Key('btn_open_settings')), findsOneWidget);
      expect(find.byKey(const Key('btn_guided_pair_camera')), findsOneWidget);
    });

    test('VPN active + TimeoutException flags vpnHijackDetected for consumer diagnostic prompt', () async {
      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'bindToCurrentCameraWifi':
            return <String, Object?>{
              'bound': true,
              'ssid': 'Z_5_8002847',
              'gatewayIp': '192.168.1.1',
            };
          case 'isVpnActive':
            return true;
          default:
            return null;
        }
      };

      final cam = CameraSessionController(
        wifiConnector: ({required protocol, required host, required port}) async {
          throw TimeoutException('PTP/IP handshake timed out');
        },
      );
      addTearDown(cam.dispose);
      final ble = BleGpsController();
      addTearDown(ble.dispose);

      final ok = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(ok, isFalse);
      expect(cam.vpnHijackDetected, isTrue);
      expect(cam.statusError, contains('绕过局域网'));
    });

    test('CameraSessionController pages media (36/page) and caches empty thumbnail failures', () async {
      final allItems = List<CameraMediaItem>.generate(
        50,
        (i) => CameraMediaItem(
          id: 'obj_${i + 1}',
          storageId: 'slot_1',
          storageLabel: 'SD1',
          filename: 'DSC_${(i + 1).toString().padLeft(4, '0')}.JPG',
          mediaKind: MediaKind.jpeg,
          formatTag: 'JPG',
          sizeBytes: 1024,
          captureDate: DateTime(2026, 12, 7),
        ),
      );
      final requestedPages = <(int offset, int limit)>[];
      late _StubCameraSession stub;
      stub = _StubCameraSession(
        items: allItems,
        onListMedia: (offset, limit) async {
          requestedPages.add((offset, limit));
          if (offset >= allItems.length) return const [];
          final end = (offset + limit).clamp(0, allItems.length);
          return allItems.sublist(offset, end);
        },
        onGetThumbnail: (id) async => id == 'obj_missing' ? Uint8List(0) : null,
      );

      final cam = CameraSessionController(
        savedCameras: SavedCameraStore(),
        simulatorStarter: (_) async => stub,
        thumbnailPacing: Duration.zero,
      );
      addTearDown(cam.dispose);

      await cam.connectBrandSimulator(CameraBrand.nikon);
      expect(requestedPages, [(0, CameraSessionController.mediaPageSize)]);
      expect(cam.filteredMedia.length, 36);
      expect(cam.hasMoreMedia, isTrue);

      await cam.loadMoreMedia();
      expect(requestedPages, [
        (0, CameraSessionController.mediaPageSize),
        (36, CameraSessionController.mediaPageSize),
      ]);
      expect(cam.filteredMedia.length, 50);
      expect(cam.hasMoreMedia, isFalse);

      await cam.ensureThumbnail('obj_missing');
      await cam.ensureThumbnail('obj_missing');
      expect(stub.thumbnailCallCount, 1);
    });

    testWidgets('GalleryScreen(isActive: false) defers getThumbnail until tab becomes active', (tester) async {
      final stub = _StubCameraSession();
      final cam = CameraSessionController(
        savedCameras: SavedCameraStore(),
        simulatorStarter: (_) async => stub,
        thumbnailPacing: Duration.zero,
      );
      addTearDown(cam.dispose);
      final filters = FilterLibraryController();
      addTearDown(filters.dispose);
      final gd = GuestDropController();
      addTearDown(gd.dispose);

      await cam.connectBrandSimulator(CameraBrand.nikon);

      Widget buildGallery({required bool isActive}) {
        return MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: GalleryScreen(
              controller: cam,
              filterController: filters,
              onGoConnect: () {},
              onGoTransfers: () {},
              isActive: isActive,
            ),
          ),
        );
      }

      await tester.pumpWidget(buildGallery(isActive: false));
      await tester.pumpAndSettle();
      expect(stub.thumbnailCallCount, 0);

      await tester.pumpWidget(buildGallery(isActive: true));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
      expect(stub.thumbnailCallCount, 1);
    });

    test('SavedCameraStore.getOrCreateClientIdentity isolates per-phone identity and BleGpsController writes it to Nikon 00002002', () async {
      final phoneAStored = <String>[];
      final phoneBStored = <String>[];
      var activeStored = phoneAStored;
      var activeDeviceName = 'Xiaomi 14';
      Uint8List? written2002;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getCapabilities':
            return <String, Object?>{
              'platform': 'android',
              'supportsUsbHostPtp': true,
              'supportsWifiNetworkBinding': true,
              'supportsBleGatt': true,
              'supportsNativeGallerySave': true,
              'supportsNativeShare': true,
              'deviceName': activeDeviceName,
            };
          case 'getStringList':
            return List<String>.from(activeStored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            activeStored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleHasClassicCameraBond':
            return true;
          case 'bleConnect':
            return true;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.deviceIdCharacteristic) {
              written2002 = copy;
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x01) {
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            }
            return true;
          case 'bleReadCharacteristic':
            return Uint8List(0);
          default:
            return null;
        }
      };

      final storeA = SavedCameraStore();
      final idA = await storeA.getOrCreateClientIdentity();
      expect(idA.clientName, startsWith('Xiaomi 14-'));
      expect(idA.ptpIpGuid.length, 16);
      expect(idA.ptpIpGuid[6] & 0xF0, 0x40);
      expect(idA.ptpIpGuid[8] & 0xC0, 0x80);

      await storeA.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'E9:F7:1B:A2:F0:C6',
          bleDeviceName: 'Z_5_8002847',
          bleClientDeviceId: 0x00123401,
          bleClientNonce: 0x11223344,
          lastConnectedAt: DateTime(2026, 12, 7),
        ),
      );

      final storeAReloaded = SavedCameraStore();
      await storeAReloaded.load();
      expect(storeAReloaded.clientIdentity?.clientName, idA.clientName);
      expect(storeAReloaded.clientIdentity?.ptpIpGuid, idA.ptpIpGuid);
      expect(storeAReloaded.forBrand(CameraBrand.nikon)?.wifiSsid, 'Z_5_8002847');

      activeStored = phoneBStored;
      activeDeviceName = 'OPPO Find X8';
      final storeB = SavedCameraStore();
      final idB = await storeB.getOrCreateClientIdentity();
      expect(idB.clientName, startsWith('OPPO Find X8-'));
      expect(idB.clientName, isNot(idA.clientName));
      expect(idB.ptpIpGuid, isNot(idA.ptpIpGuid));

      activeStored = phoneAStored;
      final ble = BleGpsController(
        savedCameras: storeAReloaded,
        classicBondSwitchDelay: Duration.zero,
        reconnectRetryDelay: Duration.zero,
      );
      addTearDown(ble.dispose);
      ble.init();

      const device = NativeBleDevice(
        deviceId: 'E9:F7:1B:A2:F0:C6',
        name: 'Z_5_8002847',
        rssi: -50,
        bonded: true,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x01, 0x01, 0x34, 0x12, 0x00],
      );
      expect(await ble.connectDevice(device), isTrue);
      expect(
        written2002,
        NikonBleCodec.buildClientDeviceName32(idA.clientName),
      );
    });

    test(
        'connectDevice(freshPairing: true) refreshes Nikon clientDeviceId, forces Classic re-bond even when bonded=true, and surfaces GATT 147 timeout hint',
        () async {
      final stored = <String>[];
      int? observedClientId;
      int? observedClientNonce;
      var wroteTime2006 = false;
      bool? observedForceRebond;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getCapabilities':
            return <String, Object?>{
              'platform': 'android',
              'supportsUsbHostPtp': true,
              'supportsWifiNetworkBinding': true,
              'supportsBleGatt': true,
              'supportsNativeGallerySave': true,
              'supportsNativeShare': true,
              'deviceName': 'Redmi Note 10 Pro',
            };
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleHasClassicCameraBond':
            return true;
          case 'blePairClassicCamera':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            observedForceRebond = args['forceRebond'] == true;
            return true;
          case 'bleStartScan':
            scheduleMicrotask(() {
              emitNativeEvent({
                'type': 'ble_device_found',
                'deviceId': 'D2:31:5A:40:9A:01',
                'name': 'Z_5_8002847',
                'rssi': -41,
                'bonded': true,
                'isCamera': true,
                'fromLiveScan': true,
                'manufacturerCompanyId': NikonBleUuids.companyId,
                'manufacturerData': [0x01, 0x01, 0x34, 0x12, 0x00],
              });
            });
            return null;
          case 'bleConnect':
            return true;
          case 'bleEnableSubscription':
            return true;
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.timeCharacteristic) {
              wroteTime2006 = true;
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x01) {
              final stage1View = ByteData.sublistView(copy);
              observedClientId ??= stage1View.getUint32(9, Endian.little);
              observedClientNonce ??= stage1View.getUint32(13, Endian.little);
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            }
            return true;
          case 'bleReadCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            if (uuid == NikonBleUuids.serverDeviceNameCharacteristic) {
              return Uint8List.fromList(ascii.encode('Z_5_8002847'));
            }
            return Uint8List(0);
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'E9:F7:1B:A2:F0:C6',
          bleDeviceName: 'Z_5_8002847',
          bleClientDeviceId: 0x00123401,
          bleClientNonce: 0x11223344,
          lastConnectedAt: DateTime(2026, 12, 7),
        ),
      );

      final ble = BleGpsController(
        savedCameras: store,
        classicBondSwitchDelay: Duration.zero,
        reconnectRetryDelay: Duration.zero,
      );
      addTearDown(ble.dispose);
      ble.init();

      const device = NativeBleDevice(
        deviceId: 'D2:31:5A:40:9A:00',
        name: 'Z_5_8002847',
        rssi: -42,
        bonded: true,
        isCamera: true,
        fromLiveScan: true,
        manufacturerCompanyId: NikonBleUuids.companyId,
        manufacturerData: [0x01, 0x01, 0x34, 0x12, 0x00],
      );
      expect(await ble.connectDevice(device, freshPairing: true), isTrue);
      expect(wroteTime2006, isTrue);
      expect(observedForceRebond, isTrue);
      expect(observedClientId, isNotNull);
      expect(observedClientId! & 0xFF, 0x01);
      final regeneratedIdentity =
          observedClientId != 0x00123401 || observedClientNonce != 0x11223344;
      expect(regeneratedIdentity, isTrue);

      emitNativeEvent({
        'type': 'ble_error',
        'status': 147,
        'operation': 'connectGatt',
        'message': 'connectGatt failed: GATT_CONNECTION_TIMEOUT(147)',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ble.lastError, contains('GATT status=147'));
      expect(ble.lastError, contains('开始配对'));
    });

    testWidgets(
        'CameraPairingSheet hides static bondedDevices entries (fromLiveScan: false) and shows live scan hits',
        (tester) async {
      nativeCallOverride = (call) async {
        if (call.method == 'requestBlePermissions') return true;
        return null;
      };
      final ble = BleGpsController();
      addTearDown(ble.dispose);
      ble.init();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildShutterDropTheme(),
          home: Scaffold(
            body: CameraPairingSheet(
              bleController: ble,
              startOnBrandSelection: false,
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();

      await tester.runAsync(() async {
        emitNativeEvent({
          'type': 'ble_device_found',
          'deviceId': 'AA:BB:CC:DD:71:CD',
          'name': 'Z_5_8002847',
          'rssi': -50,
          'bonded': true,
          'isCamera': true,
          'fromLiveScan': false,
        });
        emitNativeEvent({
          'type': 'ble_device_found',
          'deviceId': 'D2:31:5A:40:9A:00',
          'name': 'Nikon Camera',
          'rssi': -44,
          'bonded': false,
          'isCamera': true,
          'fromLiveScan': true,
          'manufacturerCompanyId': NikonBleUuids.companyId,
          'manufacturerData': [0x01, 0x01, 0x34, 0x12, 0x00],
        });
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pump();

      expect(find.text('Nikon Camera'), findsOneWidget);
      expect(find.text('Z_5_8002847'), findsNothing);
    });

    test(
        'Nikon deep-sleep power-off wakeup executes 2-step wake pulse -> re-scans rotated awake RPA -> 2001/2005/2004 -> graceful disconnect -> Wi-Fi connect',
        () async {
      final stored = <String>[];
      final bleOps = <String>[];
      var scanCalls = 0;
      Uint8List? capturedStage1;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStartScan':
            scanCalls++;
            bleOps.add('scan:$scanCalls');
            final round = scanCalls;
            scheduleMicrotask(() {
              if (round == 1) {
                // Power switch OFF -> isDeepSleep=true (0x01), hasQuickWakeUp=false
                emitNativeEvent({
                  'type': 'ble_device_found',
                  'deviceId': 'AA:11:22:33:44:01',
                  'name': 'Nikon Camera',
                  'rssi': -58,
                  'bonded': false,
                  'isCamera': true,
                  'fromLiveScan': true,
                  'manufacturerCompanyId': NikonBleUuids.companyId,
                  'manufacturerData': [0x01, 0x56, 0x34, 0x12, 0x01],
                });
              } else {
                // Camera EXPEED booted -> rotated RPA MAC & awake statusByte=0x00
                emitNativeEvent({
                  'type': 'ble_device_found',
                  'deviceId': 'BB:55:66:77:88:02',
                  'name': 'Nikon Camera',
                  'rssi': -52,
                  'bonded': false,
                  'isCamera': true,
                  'fromLiveScan': true,
                  'manufacturerCompanyId': NikonBleUuids.companyId,
                  'manufacturerData': [0x01, 0x56, 0x34, 0x12, 0x00],
                });
              }
            });
            return null;
          case 'bleStopScan':
            return null;
          case 'bleConnect':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final pulse = args['deepSleepWakePulse'] == true;
            bleOps.add(
              'bleConnect:${args['deviceId']}:${pulse ? 'pulse' : 'normal'}:${args['serviceUuid'].toString().toLowerCase()}',
            );
            return true;
          case 'bleDisconnect':
            bleOps.add('bleDisconnect');
            return null;
          case 'bleSetGpsSyncEnabled':
            return null;
          case 'bleEnableSubscription':
            return true;
          case 'bleReadCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            if (uuid == NikonBleUuids.powerControlCharacteristic) {
              bleOps.add('read:2001');
              return Uint8List.fromList([0x03]); // VALID_WAKE
            }
            if (uuid == NikonBleUuids.connectionConfigCharacteristic &&
                capturedStage1 != null) {
              bleOps.add('read:2004');
              final key1 = Uint8List.fromList([...ascii.encode('8002847'), 0x00]);
              final key2 = Uint8List.sublistView(capturedStage1!, 9, 17);
              final key12 = Uint8List(16)
                ..setRange(0, 8, key1)
                ..setRange(8, 16, key2);
              final cipher = BlowfishCipher(NikonBlowfishMac.hashBytes(key12));
              final plainSsid = Uint8List(32)
                ..setRange(0, 'Z_5_8002847'.length, ascii.encode('Z_5_8002847'));
              final plainPass = Uint8List(64)
                ..setRange(0, 'WNIKONZ5'.length, ascii.encode('WNIKONZ5'));
              final payload = Uint8List(98);
              payload[0] = 0x01;
              payload.setRange(1, 33, cipher.encryptCbc(plainSsid));
              payload.setRange(33, 97, cipher.encryptCbc(plainPass));
              payload[97] = 0x01;
              return payload;
            }
            if (uuid == NikonBleUuids.lssControlPointCharacteristic) {
              return Uint8List.fromList([0x00, 0x00]);
            }
            return Uint8List(0);
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              capturedStage1 = copy;
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            } else if (uuid ==
                NikonBleUuids.connectionEstablishmentCharacteristic) {
              bleOps.add('write:2005:${copy[0]}');
            }
            return true;
          case 'bindToCurrentCameraWifi':
            return <String, Object?>{'bound': false};
          case 'bindToCameraWifiDetailed':
            return <String, Object?>{
              'bound': true,
              'ssid': 'Z_5_8002847',
              'bssid': 'aa:bb:cc:dd:ee:ff',
              'gatewayIp': '192.168.1.1',
            };
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'DF:80:96:A2:19:DF',
          bleDeviceName: 'Z_5_8002847',
          bleClientDeviceId: 0x12345601,
          bleClientNonce: 0x22334455,
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );

      final ble = BleGpsController(savedCameras: store);
      addTearDown(ble.dispose);
      ble.init();

      var wifiAttempts = 0;
      final cam = CameraSessionController(
        savedCameras: store,
        bleDeepSleepWakeDelay: Duration.zero,
        bleWakeupRetryDelay: Duration.zero,
        postWakeupSettleDelay: Duration.zero,
        wifiConnector: ({required protocol, required host, required port}) async {
          wifiAttempts++;
          if (wifiAttempts == 1) {
            throw const SocketException('Not on wifi yet');
          }
          return _StubCameraSession(brand: CameraBrand.nikon);
        },
      );
      addTearDown(cam.dispose);

      final ok = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(ok, isTrue);
      expect(cam.isPowerOffSession, isTrue);
      expect(scanCalls, 2);

      final pulseIdx = bleOps.indexOf(
        'bleConnect:AA:11:22:33:44:01:pulse:${NikonBleUuids.smartDeviceService}',
      );
      final scan2Idx = bleOps.indexOf('scan:2');
      final normalIdx = bleOps.indexOf(
        'bleConnect:BB:55:66:77:88:02:normal:${NikonBleUuids.smartDeviceService}',
      );
      final wake2005Idx = bleOps.indexOf('write:2005:1');
      final disconnectIdx = bleOps.indexOf('bleDisconnect');

      expect(pulseIdx, greaterThan(0));
      expect(scan2Idx, greaterThan(pulseIdx));
      expect(normalIdx, greaterThan(scan2Idx));
      expect(wake2005Idx, greaterThan(normalIdx));
      // Verify 00002001 read happens before 00002005=[0x01] and 00002004 read after
      expect(
        bleOps.sublist(normalIdx, wake2005Idx).contains('read:2001'),
        isTrue,
      );
      expect(
        bleOps.sublist(wake2005Idx, disconnectIdx).contains('read:2004'),
        isTrue,
      );
      expect(disconnectIdx, greaterThan(wake2005Idx));
    });

    test(
        'Nikon deep-sleep wakeup recovers across missing-LSS (-2) and connected-but-auth-failed retries via multi-attempt loop',
        () async {
      final stored = <String>[];
      var normalConnectAttempt = 0;
      var pulseCount = 0;
      var disconnectCalls = 0;

      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStartScan':
            scheduleMicrotask(() {
              emitNativeEvent({
                'type': 'ble_device_found',
                'deviceId': normalConnectAttempt == 0
                    ? 'AA:00:00:00:00:01'
                    : 'AA:00:00:00:00:02',
                'name': 'Nikon Camera',
                'rssi': -55,
                'bonded': false,
                'isCamera': true,
                'fromLiveScan': true,
                'manufacturerCompanyId': NikonBleUuids.companyId,
                'manufacturerData': [
                  0x01,
                  0x56,
                  0x34,
                  0x12,
                  pulseCount == 0 ? 0x01 : 0x00,
                ],
              });
            });
            return null;
          case 'bleStopScan':
            return null;
          case 'bleConnect':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            if (args['deepSleepWakePulse'] == true) {
              pulseCount++;
              return true;
            }
            normalConnectAttempt++;
            if (normalConnectAttempt == 1) {
              // Attempt 1: camera still booting -> missing LSS service (status=-2)
              emitNativeEvent({
                'type': 'ble_error',
                'status': -2,
                'operation': 'discoverServices',
                'message': 'Required service 0000de00 not found',
              });
              return false;
            }
            return true;
          case 'bleDisconnect':
            disconnectCalls++;
            return null;
          case 'bleSetGpsSyncEnabled':
            return null;
          case 'bleEnableSubscription':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            // Attempt 2: connected=true, but 00002000 CCCD fails while camera boots!
            if (normalConnectAttempt == 2 &&
                uuid == NikonBleUuids.pairCharacteristic) {
              emitNativeEvent({
                'type': 'ble_error',
                'status': 129,
                'operation': 'writeCccd',
                'message': 'writeCccd failed: GATT_INTERNAL_ERROR(129)',
              });
              return false;
            }
            return true;
          case 'bleReadCharacteristic':
            return Uint8List.fromList([0x03]);
          case 'bleWriteCharacteristic':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            final uuid = args['characteristicUuid'].toString().toLowerCase();
            final copy = Uint8List.fromList(args['bytes'] as Uint8List);
            if (uuid == NikonBleUuids.pairCharacteristic && copy[0] == 0x01) {
              final camTs8 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
              final ourView = ByteData.sublistView(copy, 1, 9);
              final camView = ByteData.sublistView(camTs8);
              const saltIdx = 2;
              final salt = NikonBlowfishMac.salts[saltIdx];
              final mac = NikonBlowfishMac.hashWords([
                salt.left,
                salt.right,
                camView.getUint32(0, Endian.big),
                camView.getUint32(4, Endian.big),
                ourView.getUint32(0, Endian.big),
                ourView.getUint32(4, Endian.big),
              ]);
              final stage2 = Uint8List(17);
              stage2[0] = 0x02;
              stage2.setRange(1, 9, camTs8);
              ByteData.sublistView(stage2).setUint32(9, mac.left, Endian.big);
              ByteData.sublistView(stage2).setUint32(13, mac.right, Endian.big);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage2,
                });
              });
            } else if (uuid == NikonBleUuids.pairCharacteristic &&
                copy[0] == 0x03) {
              final stage4 = Uint8List(17);
              stage4[0] = 0x04;
              stage4.setRange(1, 9, [1, 2, 3, 4, 5, 6, 7, 8]);
              stage4.setRange(9, 17, [...ascii.encode('8002847'), 0x00]);
              scheduleMicrotask(() {
                emitNativeEvent({
                  'type': 'ble_characteristic_changed',
                  'characteristicUuid': NikonBleUuids.pairCharacteristic,
                  'bytes': stage4,
                });
              });
            }
            return true;
          case 'bindToCurrentCameraWifi':
            return <String, Object?>{'bound': false};
          case 'bindToCameraWifiDetailed':
            return <String, Object?>{
              'bound': true,
              'ssid': 'Z_5_8002847',
              'bssid': 'aa:bb:cc:dd:ee:ff',
              'gatewayIp': '192.168.1.1',
            };
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'DF:80:96:A2:19:DF',
          bleDeviceName: 'Z_5_8002847',
          bleClientDeviceId: 0x12345601,
          bleClientNonce: 0x22334455,
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );

      final ble = BleGpsController(savedCameras: store);
      addTearDown(ble.dispose);
      ble.init();

      final cam = CameraSessionController(
        savedCameras: store,
        bleDeepSleepWakeDelay: Duration.zero,
        bleWakeupRetryDelay: Duration.zero,
        postWakeupSettleDelay: Duration.zero,
        wifiConnector: ({required protocol, required host, required port}) async {
          return _StubCameraSession(brand: CameraBrand.nikon);
        },
      );
      addTearDown(cam.dispose);

      final ok = await cam.wakePowerOffCameraAndConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(ok, isTrue);
      expect(pulseCount, 1);
      expect(normalConnectAttempt, 3);
      // Clean disconnect between failed attempts + final release after 2005=[0x01]
      expect(disconnectCalls, greaterThanOrEqualTo(3));
    });

    test(
        'smartDownloadConnect surfaces actionable 关机时发送 diagnostic when no live Nikon BLE advertisement is heard',
        () async {
      final stored = <String>[];
      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStartScan':
          case 'bleStopScan':
          case 'bleDisconnect':
          case 'bleSetGpsSyncEnabled':
            return null;
          case 'bleConnect':
            return false;
          case 'bindToCurrentCameraWifi':
          case 'bindToCameraWifiDetailed':
            return <String, Object?>{'bound': false};
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'DF:80:96:A2:19:DF',
          bleDeviceName: 'Z_5_8002847',
          bleClientDeviceId: 0x12345601,
          bleClientNonce: 0x22334455,
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );

      final ble = BleGpsController(savedCameras: store);
      addTearDown(ble.dispose);
      ble.init();

      final cam = CameraSessionController(
        savedCameras: store,
        bleWakeupScanTimeout: const Duration(milliseconds: 40),
        bleDeepSleepWakeDelay: Duration.zero,
        bleWakeupRetryDelay: Duration.zero,
        postWakeupBindMaxAttempts: 1,
        postWakeupBindRetryDelay: Duration.zero,
        wifiConnector: ({required protocol, required host, required port}) async {
          throw const SocketException('Connection timed out');
        },
      );
      addTearDown(cam.dispose);

      final ok = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(ok, isFalse);
      expect(cam.statusError, isNotNull);
      expect(cam.statusError, contains('关机时发送'));
    });

    test(
        'smartDownloadConnect surfaces 选择智能设备 diagnostic when Nikon advertises a different paired phone clientId',
        () async {
      final stored = <String>[];
      nativeCallOverride = (call) async {
        switch (call.method) {
          case 'getStringList':
            return List<String>.from(stored);
          case 'setStringList':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            stored
              ..clear()
              ..addAll((args['values'] as List).map((e) => e.toString()));
            return null;
          case 'bleStartScan':
            scheduleMicrotask(() {
              // Camera advertises clientId 0xAABBCC01 while saved profile expects 0x12345601
              emitNativeEvent({
                'type': 'ble_device_found',
                'deviceId': 'CC:11:22:33:44:55',
                'name': 'Z_5_8002847',
                'rssi': -50,
                'bonded': false,
                'isCamera': true,
                'fromLiveScan': true,
                'manufacturerCompanyId': NikonBleUuids.companyId,
                'manufacturerData': [0x01, 0xCC, 0xBB, 0xAA, 0x00],
              });
            });
            return null;
          case 'bleStopScan':
          case 'bleDisconnect':
          case 'bleSetGpsSyncEnabled':
            return null;
          case 'bleConnect':
            return true;
          case 'bleEnableSubscription':
            return false;
          case 'bindToCurrentCameraWifi':
          case 'bindToCameraWifiDetailed':
            return <String, Object?>{'bound': false};
          default:
            return null;
        }
      };

      final store = SavedCameraStore();
      addTearDown(store.dispose);
      await store.rememberCamera(
        SavedCameraProfile(
          brand: CameraBrand.nikon,
          displayName: 'NIKON Z 5',
          wifiSsid: 'Z_5_8002847',
          wifiPassphrase: 'WNIKONZ5',
          lastGatewayHost: '192.168.1.1',
          bleDeviceId: 'DF:80:96:A2:19:DF',
          bleDeviceName: 'Z_5_8002847',
          bleClientDeviceId: 0x12345601,
          bleClientNonce: 0x22334455,
          lastConnectedAt: DateTime(2026, 12, 6),
        ),
      );

      final ble = BleGpsController(savedCameras: store);
      addTearDown(ble.dispose);
      ble.init();

      final cam = CameraSessionController(
        savedCameras: store,
        bleWakeupScanTimeout: const Duration(milliseconds: 50),
        bleDeepSleepWakeDelay: Duration.zero,
        bleWakeupRetryDelay: Duration.zero,
        nikonWakeupMaxAttempts: 2,
        postWakeupBindMaxAttempts: 1,
        postWakeupBindRetryDelay: Duration.zero,
        wifiConnector: ({required protocol, required host, required port}) async {
          throw const SocketException('Connection timed out');
        },
      );
      addTearDown(cam.dispose);

      final ok = await cam.smartDownloadConnect(
        brand: CameraBrand.nikon,
        ble: ble,
      );
      expect(ok, isFalse);
      expect(cam.statusError, isNotNull);
      expect(cam.statusError, contains('选择智能设备'));
      expect(cam.statusError, contains('AABBCC01'));
    });
  });

  // Reference ShutterDropApp to keep import checked
  test('ShutterDropApp smoke constructor', () {
    expect(const ShutterDropApp(), isNotNull);
  });
}
