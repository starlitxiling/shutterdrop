import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

void main() {
  test('NativeUsbMediaEntry and NativeUsbStorage parse platform maps cleanly', () {
    final storage = NativeUsbStorage.fromMap({
      'storageId': 0x00010001,
      'label': '内置 1TB SSD',
      'maxCapacityBytes': 1000 * 1024 * 1024 * 1024,
      'freeSpaceBytes': 720 * 1024 * 1024 * 1024,
    });
    expect(storage.label, '内置 1TB SSD');
    expect(storage.storageId, 0x00010001);

    final entry = NativeUsbMediaEntry.fromMap({
      'handle': 0x48010001,
      'storageId': 0x00010001,
      'filename': 'B000101.3FR',
      'formatCode': 0x3800,
      'sizeBytes': 210456789,
      'width': 11656,
      'height': 8742,
    });
    expect(entry.handle, 0x48010001);
    expect(entry.filename, 'B000101.3FR');
    expect(entry.sizeBytes, 210456789);
  });

  test('PlatformCapabilities webFallback reports safe false flags', () {
    expect(PlatformCapabilities.webFallback.platform, 'web');
    expect(PlatformCapabilities.webFallback.supportsUsbHostPtp, isFalse);
    expect(PlatformCapabilities.webFallback.supportsBleGatt, isFalse);
    expect(PlatformCapabilities.webFallback.supportsNativeShare, isFalse);
    expect(PlatformCapabilities.webFallback.deviceName, isEmpty);

    final parsed = PlatformCapabilities.fromMap({
      'platform': 'android',
      'supportsUsbHostPtp': true,
      'supportsWifiNetworkBinding': true,
      'supportsBleGatt': true,
      'supportsNativeGallerySave': true,
      'supportsNativeShare': true,
      'deviceName': '  Xiaomi 14 Pro  ',
    });
    expect(parsed.deviceName, 'Xiaomi 14 Pro');
    expect(PlatformCapabilities.fromMap(const {}).deviceName, isEmpty);
  });

  test('PickedTextFile and PickedBinaryFile parse filename and payload safely', () {
    final picked = PickedTextFile.fromMap({
      'filename': 'Tokyo_Film.cube',
      'content': 'LUT_3D_SIZE 2\n0 0 0\n',
    });
    expect(picked.filename, 'Tokyo_Film.cube');
    expect(picked.content, contains('LUT_3D_SIZE 2'));

    final pickedBin = PickedBinaryFile.fromMap({
      'filename': 'Nature_by_Links.NP3',
      'bytes': [0x4E, 0x50, 0x33, 0x00],
    });
    expect(pickedBin.filename, 'Nature_by_Links.NP3');
    expect(pickedBin.bytes, [0x4E, 0x50, 0x33, 0x00]);
  });

  test('WifiBindResult.fromMap parses bound metadata, bssid, and normalizes blanks', () {
    final full = WifiBindResult.fromMap({
      'bound': true,
      'gatewayIp': '192.168.1.1',
      'localIp': '192.168.1.2',
      'ssid': 'Nikon_Z8_1234',
      'bssid': 'aa:bb:cc:dd:ee:ff',
    });
    expect(full.bound, isTrue);
    expect(full.gatewayIp, '192.168.1.1');
    expect(full.localIp, '192.168.1.2');
    expect(full.ssid, 'Nikon_Z8_1234');
    expect(full.bssid, 'aa:bb:cc:dd:ee:ff');

    final blankStrings = WifiBindResult.fromMap({
      'bound': true,
      'gatewayIp': '   ',
      'localIp': '',
      'ssid': null,
      'bssid': '02:00:00:00:00:00',
    });
    expect(blankStrings.bound, isTrue);
    expect(blankStrings.gatewayIp, isNull);
    expect(blankStrings.localIp, isNull);
    expect(blankStrings.ssid, isNull);
    expect(blankStrings.bssid, isNull);

    final zeroBssid = WifiBindResult.fromMap({
      'bound': true,
      'bssid': '00:00:00:00:00:00',
    });
    expect(zeroBssid.bssid, isNull);

    final failed = WifiBindResult.fromMap({'bound': false});
    expect(failed.bound, isFalse);
    expect(failed.gatewayIp, isNull);
    expect(failed.localIp, isNull);
    expect(failed.ssid, isNull);
    expect(failed.bssid, isNull);

    expect(WifiBindResult.failed.bound, isFalse);
    expect(WifiBindResult.failed.gatewayIp, isNull);
    expect(WifiBindResult.failed.localIp, isNull);
    expect(WifiBindResult.failed.ssid, isNull);
    expect(WifiBindResult.failed.bssid, isNull);
  });

  test('ShutterDropNative Wi-Fi prefix/current/panel methods fall back safely without plugin', () async {
    TestWidgetsFlutterBinding.ensureInitialized();

    final byPrefix = await ShutterDropNative.instance.bindToCameraWifiByPrefix(
      ssidPrefix: 'Nikon_',
      passphrase: 'password123',
    );
    expect(byPrefix.bound, isFalse);
    expect(byPrefix.gatewayIp, isNull);

    final current = await ShutterDropNative.instance.bindToCurrentCameraWifi();
    expect(current.bound, isFalse);
    expect(current.gatewayIp, isNull);

    final openedPanel = await ShutterDropNative.instance.openWifiSettingsPanel();
    expect(openedPanel, isFalse);

    await ShutterDropNative.instance.cancelWifiBind();

    final blePerm = await ShutterDropNative.instance.requestBlePermissions();
    expect(blePerm, isFalse);

    final locationPerm =
        await ShutterDropNative.instance.requestLocationPermission();
    expect(locationPerm, isFalse);
  });

  test('ShutterDropNative invokes exact MethodChannel contract for smart Wi-Fi and permission APIs', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('dev.shutterdrop.app/camera');
    final recordedCalls = <MethodCall>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      recordedCalls.add(call);
      switch (call.method) {
        case 'bindToCameraWifiByPrefix':
          return <String, Object?>{
            'bound': true,
            'gatewayIp': '192.168.122.1',
            'localIp': '192.168.122.10',
            'ssid': 'DIRECT-A7M4',
          };
        case 'bindToCurrentCameraWifi':
          return <String, Object?>{
            'bound': true,
            'gatewayIp': '192.168.1.1',
            'localIp': '192.168.1.2',
            'ssid': null,
          };
        case 'openWifiSettingsPanel':
          return true;
        case 'cancelWifiBind':
          return null;
        case 'requestBlePermissions':
          return true;
        case 'requestLocationPermission':
          return true;
        default:
          return null;
      }
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final prefixRes = await ShutterDropNative.instance.bindToCameraWifiByPrefix(
      ssidPrefix: 'DIRECT-',
      passphrase: 'secret',
    );
    expect(prefixRes.bound, isTrue);
    expect(prefixRes.gatewayIp, '192.168.122.1');
    expect(prefixRes.localIp, '192.168.122.10');
    expect(prefixRes.ssid, 'DIRECT-A7M4');

    final currentRes = await ShutterDropNative.instance.bindToCurrentCameraWifi();
    expect(currentRes.bound, isTrue);
    expect(currentRes.gatewayIp, '192.168.1.1');
    expect(currentRes.localIp, '192.168.1.2');
    expect(currentRes.ssid, isNull);

    final panelOk = await ShutterDropNative.instance.openWifiSettingsPanel();
    expect(panelOk, isTrue);

    await ShutterDropNative.instance.cancelWifiBind();

    final bleGranted = await ShutterDropNative.instance.requestBlePermissions();
    expect(bleGranted, isTrue);

    final locGranted =
        await ShutterDropNative.instance.requestLocationPermission();
    expect(locGranted, isTrue);

    expect(recordedCalls.map((c) => c.method), [
      'bindToCameraWifiByPrefix',
      'bindToCurrentCameraWifi',
      'openWifiSettingsPanel',
      'cancelWifiBind',
      'requestBlePermissions',
      'requestLocationPermission',
    ]);
    expect(recordedCalls[0].arguments, {
      'ssidPrefix': 'DIRECT-',
      'passphrase': 'secret',
    });
    expect(recordedCalls[1].arguments, isNull);
    expect(recordedCalls[2].arguments, isNull);
    expect(recordedCalls[3].arguments, isNull);
    expect(recordedCalls[4].arguments, isNull);
    expect(recordedCalls[5].arguments, isNull);
  });

  test('ShutterDropNative getAppVersion and openExternalUrl validate and invoke channel', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('dev.shutterdrop.app/camera');
    final recordedCalls = <MethodCall>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      recordedCalls.add(call);
      if (call.method == 'getAppVersion') return '0.2.1';
      if (call.method == 'openExternalUrl') return true;
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    expect(await ShutterDropNative.instance.getAppVersion(), '0.2.1');
    expect(
      await ShutterDropNative.instance.openExternalUrl(
        'https://github.com/starlitxiling/shutterdrop/releases/latest',
      ),
      isTrue,
    );
    expect(
      await ShutterDropNative.instance.openExternalUrl('javascript:alert(1)'),
      isFalse,
    );

    expect(recordedCalls.map((c) => c.method), [
      'getAppVersion',
      'openExternalUrl',
    ]);
  });

  test('LocalNetworkInfo and NativeBleDevice parse platform maps cleanly', () {
    final hotspot = LocalNetworkInfo.fromMap({
      'ip': '192.168.43.1',
      'interfaceName': 'swlan0',
      'kind': 'hotspot',
    });
    expect(hotspot.ip, '192.168.43.1');
    expect(hotspot.interfaceName, 'swlan0');
    expect(hotspot.kind, 'hotspot');
    expect(hotspot.isHotspot, isTrue);
    expect(hotspot.isWifi, isFalse);
    expect(hotspot.hasIp, isTrue);

    final wifi = LocalNetworkInfo.fromMap({
      'ip': '192.168.1.24',
      'interfaceName': 'wlan0',
      'kind': 'wifi',
    });
    expect(wifi.isWifi, isTrue);
    expect(wifi.isCellular, isFalse);

    final cellular = LocalNetworkInfo.fromMap({
      'ip': '10.12.34.56',
      'interfaceName': 'rmnet_data0',
      'kind': 'cellular',
    });
    expect(cellular.isCellular, isTrue);

    final unknown = LocalNetworkInfo.fromMap({
      'ip': '  ',
      'interfaceName': '',
      'kind': 'weird_type',
    });
    expect(unknown.ip, isNull);
    expect(unknown.interfaceName, isNull);
    expect(unknown.kind, 'other');
    expect(unknown.hasIp, isFalse);

    final bondedCamera = NativeBleDevice.fromMap({
      'deviceId': 'AA:BB:CC:DD:EE:FF',
      'name': 'Z 5',
      'rssi': -52,
      'bonded': true,
      'isCamera': true,
      'fromLiveScan': true,
      'manufacturerCompanyId': 0x0399,
      'manufacturerData': [0x01, 0x02, 0xFF, 0x104],
    });
    expect(bondedCamera.bonded, isTrue);
    expect(bondedCamera.isCamera, isTrue);
    expect(bondedCamera.fromLiveScan, isTrue);
    expect(bondedCamera.manufacturerCompanyId, 0x0399);
    expect(bondedCamera.manufacturerData, [0x01, 0x02, 0xFF, 0x04]);

    final plainBle = NativeBleDevice.fromMap({
      'deviceId': '11:22:33:44:55:66',
      'name': 'Headphones',
      'rssi': -70,
    });
    expect(plainBle.bonded, isFalse);
    expect(plainBle.isCamera, isFalse);
    expect(plainBle.fromLiveScan, isFalse);
    expect(plainBle.manufacturerCompanyId, isNull);
    expect(plainBle.manufacturerData, isEmpty);
  });

  test('ShutterDropNative getLocalNetworkInfo and openHotspotSettings fall back safely and invoke channel', () async {
    TestWidgetsFlutterBinding.ensureInitialized();

    final emptyInfo = await ShutterDropNative.instance.getLocalNetworkInfo();
    expect(emptyInfo.ip, isNull);
    expect(emptyInfo.interfaceName, isNull);
    expect(emptyInfo.kind, 'other');
    expect(await ShutterDropNative.instance.openHotspotSettings(), isFalse);

    const channel = MethodChannel('dev.shutterdrop.app/camera');
    final recordedCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      recordedCalls.add(call);
      if (call.method == 'getLocalNetworkInfo') {
        return <String, Object?>{
          'ip': '192.168.43.1',
          'interfaceName': 'ap0',
          'kind': 'hotspot',
        };
      }
      if (call.method == 'openHotspotSettings') {
        return true;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final info = await ShutterDropNative.instance.getLocalNetworkInfo();
    expect(info.ip, '192.168.43.1');
    expect(info.interfaceName, 'ap0');
    expect(info.kind, 'hotspot');
    expect(info.isHotspot, isTrue);

    expect(await ShutterDropNative.instance.openHotspotSettings(), isTrue);
    expect(recordedCalls.map((c) => c.method), [
      'getLocalNetworkInfo',
      'openHotspotSettings',
    ]);
  });

  test('PickedLocalFile.fromMap parses file path, filename, and large RAW size safely', () {
    final raw = PickedLocalFile.fromMap({
      'filePath': '/data/user/0/dev.shutterdrop.app/cache/picked_raw/1733400000_B000101.3FR',
      'filename': 'B000101.3FR',
      'sizeBytes': 214748364,
    });
    expect(
      raw.filePath,
      '/data/user/0/dev.shutterdrop.app/cache/picked_raw/1733400000_B000101.3FR',
    );
    expect(raw.filename, 'B000101.3FR');
    expect(raw.sizeBytes, 214748364);

    final inferredName = PickedLocalFile.fromMap({
      'filePath': '/tmp/picked_raw/DSC_0042.NEF',
      'filename': '   ',
      'sizeBytes': -5,
    });
    expect(inferredName.filePath, '/tmp/picked_raw/DSC_0042.NEF');
    expect(inferredName.filename, 'DSC_0042.NEF');
    expect(inferredName.sizeBytes, 0);
  });

  test('ShutterDropNative pickLocalMediaFile falls back safely without plugin and honors MethodChannel contract', () async {
    TestWidgetsFlutterBinding.ensureInitialized();

    final fallback = await ShutterDropNative.instance.pickLocalMediaFile();
    expect(fallback, isNull);

    const channel = MethodChannel('dev.shutterdrop.app/camera');
    final recordedCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      recordedCalls.add(call);
      if (call.method == 'pickLocalMediaFile') {
        return <String, Object?>{
          'filePath': '/data/user/0/dev.shutterdrop.app/cache/picked_raw/1733400000_DSC_8899.NEF',
          'filename': 'DSC_8899.NEF',
          'sizeBytes': 64250120,
        };
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final picked = await ShutterDropNative.instance.pickLocalMediaFile();
    expect(picked, isNotNull);
    expect(
      picked!.filePath,
      '/data/user/0/dev.shutterdrop.app/cache/picked_raw/1733400000_DSC_8899.NEF',
    );
    expect(picked.filename, 'DSC_8899.NEF');
    expect(picked.sizeBytes, 64250120);

    final pickedDocs = await ShutterDropNative.instance.pickLocalMediaFile(
      preferGallery: false,
    );
    expect(pickedDocs, isNotNull);

    expect(recordedCalls.map((c) => c.method), [
      'pickLocalMediaFile',
      'pickLocalMediaFile',
    ]);
    expect(recordedCalls[0].arguments, {'preferGallery': true});
    expect(recordedCalls[1].arguments, {'preferGallery': false});
  });

  test('ShutterDropNative BSSID Wi-Fi, VPN, cellular upload, and BLE subscription/bond contracts', () async {
    TestWidgetsFlutterBinding.ensureInitialized();

    // Safe fallbacks without plugin handler registered.
    final detailedFallback =
        await ShutterDropNative.instance.bindToCameraWifiDetailed(
      ssid: 'Nikon_Z5_001',
      passphrase: 'password',
      bssid: 'aa:bb:cc:dd:ee:ff',
    );
    expect(detailedFallback.bound, isFalse);
    expect(detailedFallback.bssid, isNull);
    expect(await ShutterDropNative.instance.isVpnActive(), isFalse);
    expect(await ShutterDropNative.instance.openVpnSettings(), isFalse);
    expect(await ShutterDropNative.instance.bindToCellularInternet(), isFalse);
    await ShutterDropNative.instance.unbindCellularInternet();
    expect(
      await ShutterDropNative.instance.bleEnableSubscription(
        characteristicUuid: '00002000-3dd4-4255-8d62-6dc7b9bd5561',
        indication: true,
      ),
      isFalse,
    );
    expect(
      await ShutterDropNative.instance.bleCreateBond('AA:BB:CC:DD:EE:FF'),
      isFalse,
    );
    expect(
      await ShutterDropNative.instance.bleHasClassicCameraBond(
        cameraName: 'Z 5_8002847',
        serverDeviceName: 'Z_5_8002847',
        fallbackName: 'Z_5_8002847',
      ),
      isFalse,
    );
    expect(
      await ShutterDropNative.instance.blePairClassicCamera(
        cameraName: 'Z 5_8002847',
        serverDeviceName: 'Z_5_8002847',
      ),
      isFalse,
    );

    const channel = MethodChannel('dev.shutterdrop.app/camera');
    final recordedCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      recordedCalls.add(call);
      switch (call.method) {
        case 'bindToCameraWifi':
          return true;
        case 'bindToCameraWifiDetailed':
          return <String, Object?>{
            'bound': true,
            'gatewayIp': '192.168.1.1',
            'localIp': '192.168.1.2',
            'ssid': 'Nikon_Z5_001',
            'bssid': 'aa:bb:cc:dd:ee:ff',
          };
        case 'isVpnActive':
          return true;
        case 'openVpnSettings':
          return true;
        case 'bindToCellularInternet':
          return true;
        case 'unbindCellularInternet':
          return null;
        case 'bleEnableSubscription':
          return true;
        case 'bleCreateBond':
          return true;
        case 'bleHasClassicCameraBond':
          return true;
        case 'blePairClassicCamera':
          return true;
        default:
          return null;
      }
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    expect(
      await ShutterDropNative.instance.bindToCameraWifi(
        ssid: 'Nikon_Z5_001',
        passphrase: 'secret',
        bssid: 'aa:bb:cc:dd:ee:ff',
      ),
      isTrue,
    );

    final detailed = await ShutterDropNative.instance.bindToCameraWifiDetailed(
      ssid: 'Nikon_Z5_001',
      passphrase: 'secret',
      bssid: 'aa:bb:cc:dd:ee:ff',
    );
    expect(detailed.bound, isTrue);
    expect(detailed.gatewayIp, '192.168.1.1');
    expect(detailed.localIp, '192.168.1.2');
    expect(detailed.ssid, 'Nikon_Z5_001');
    expect(detailed.bssid, 'aa:bb:cc:dd:ee:ff');

    expect(await ShutterDropNative.instance.isVpnActive(), isTrue);
    expect(await ShutterDropNative.instance.openVpnSettings(), isTrue);
    expect(await ShutterDropNative.instance.bindToCellularInternet(), isTrue);
    await ShutterDropNative.instance.unbindCellularInternet();
    expect(
      await ShutterDropNative.instance.bleEnableSubscription(
        characteristicUuid: '00002000-3dd4-4255-8d62-6dc7b9bd5561',
        indication: true,
      ),
      isTrue,
    );
    expect(
      await ShutterDropNative.instance.bleEnableSubscription(
        characteristicUuid: '00002005-3dd4-4255-8d62-6dc7b9bd5561',
      ),
      isTrue,
    );
    expect(
      await ShutterDropNative.instance.bleCreateBond('AA:BB:CC:DD:EE:FF'),
      isTrue,
    );
    expect(
      await ShutterDropNative.instance.bleHasClassicCameraBond(
        cameraName: 'Z 5_8002847',
        serverDeviceName: 'Z_5_8002847',
        fallbackName: 'Z_5_8002847',
      ),
      isTrue,
    );
    expect(
      await ShutterDropNative.instance.blePairClassicCamera(
        cameraName: 'Z 5_8002847',
        serverDeviceName: 'Z_5_8002847',
        timeout: const Duration(seconds: 30),
      ),
      isTrue,
    );
    expect(
      await ShutterDropNative.instance.blePairClassicCamera(
        cameraName: 'Z 5_8002847',
        serverDeviceName: 'Z_5_8002847',
        timeout: const Duration(seconds: 30),
        forceRebond: true,
      ),
      isTrue,
    );

    expect(recordedCalls.map((c) => c.method), [
      'bindToCameraWifi',
      'bindToCameraWifiDetailed',
      'isVpnActive',
      'openVpnSettings',
      'bindToCellularInternet',
      'unbindCellularInternet',
      'bleEnableSubscription',
      'bleEnableSubscription',
      'bleCreateBond',
      'bleHasClassicCameraBond',
      'blePairClassicCamera',
      'blePairClassicCamera',
    ]);
    expect(recordedCalls[0].arguments, {
      'ssid': 'Nikon_Z5_001',
      'passphrase': 'secret',
      'bssid': 'aa:bb:cc:dd:ee:ff',
    });
    expect(recordedCalls[1].arguments, {
      'ssid': 'Nikon_Z5_001',
      'passphrase': 'secret',
      'bssid': 'aa:bb:cc:dd:ee:ff',
    });
    expect(recordedCalls[2].arguments, isNull);
    expect(recordedCalls[3].arguments, isNull);
    expect(recordedCalls[4].arguments, isNull);
    expect(recordedCalls[5].arguments, isNull);
    expect(recordedCalls[6].arguments, {
      'characteristicUuid': '00002000-3dd4-4255-8d62-6dc7b9bd5561',
      'indication': true,
    });
    expect(recordedCalls[7].arguments, {
      'characteristicUuid': '00002005-3dd4-4255-8d62-6dc7b9bd5561',
      'indication': false,
    });
    expect(recordedCalls[8].arguments, {'deviceId': 'AA:BB:CC:DD:EE:FF'});
    expect(recordedCalls[9].arguments, {
      'cameraName': 'Z 5_8002847',
      'serverDeviceName': 'Z_5_8002847',
      'fallbackName': 'Z_5_8002847',
    });
    expect(recordedCalls[10].arguments, {
      'cameraName': 'Z 5_8002847',
      'serverDeviceName': 'Z_5_8002847',
      'timeoutMs': 30000,
    });
    expect(recordedCalls[11].arguments, {
      'cameraName': 'Z 5_8002847',
      'serverDeviceName': 'Z_5_8002847',
      'timeoutMs': 30000,
      'forceRebond': true,
    });
  });

  group('ShutterDropNative.nativeEvents single EventChannel broadcast stream', () {
    const cameraChannel = MethodChannel('dev.shutterdrop.app/camera');
    const eventsChannelName = 'dev.shutterdrop.app/events';
    const codec = StandardMethodCodec();

    late int listenCount;
    late int cancelCount;
    Completer<Map<String, Object?>?>? pendingCapabilities;

    Future<void> emitPlatformEvent(Map<String, Object?> payload) async {
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        eventsChannelName,
        codec.encodeSuccessEnvelope(payload),
        (_) {},
      );
    }

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await ShutterDropNative.instance.resetEventStreamForTesting();
      listenCount = 0;
      cancelCount = 0;
      pendingCapabilities = null;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        if (call.method == 'getCapabilities') {
          if (pendingCapabilities != null) {
            return pendingCapabilities!.future;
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
        return null;
      });

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(eventsChannelName, (ByteData? message) async {
        if (message == null) return null;
        final call = codec.decodeMethodCall(message);
        if (call.method == 'listen') {
          listenCount++;
          return codec.encodeSuccessEnvelope(null);
        }
        if (call.method == 'cancel') {
          cancelCount++;
          return codec.encodeSuccessEnvelope(null);
        }
        return null;
      });
    });

    tearDown(() async {
      await ShutterDropNative.instance.resetEventStreamForTesting();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(eventsChannelName, null);
    });

    test('staggered subscribers share a single platform listen and both receive events', () async {
      final events1 = <NativeEvent>[];
      final events2 = <NativeEvent>[];

      final sub1 = ShutterDropNative.instance.nativeEvents.listen(events1.add);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final sub2 = ShutterDropNative.instance.nativeEvents.listen(events2.add);
      await pumpEventQueue();

      expect(listenCount, 1);
      expect(cancelCount, 0);

      await emitPlatformEvent({
        'type': 'ble_device_found',
        'deviceId': 'AA:BB:CC:DD:EE:FF',
        'name': 'Z_5_8002847',
      });
      await emitPlatformEvent({
        'type': 'ble_characteristic_changed',
        'characteristicUuid': '00002000-3dd4-4255-8d62-6dc7b9bd5561',
        'value': [0x01, 0x02],
      });
      await pumpEventQueue();

      expect(events1.map((e) => e.type), [
        'ble_device_found',
        'ble_characteristic_changed',
      ]);
      expect(events2.map((e) => e.type), [
        'ble_device_found',
        'ble_characteristic_changed',
      ]);
      expect(events1[0].payload['deviceId'], 'AA:BB:CC:DD:EE:FF');
      expect(events2[1].payload['characteristicUuid'],
          '00002000-3dd4-4255-8d62-6dc7b9bd5561');
      expect(listenCount, 1);

      await sub1.cancel();
      await sub2.cancel();
    });

    test('cancelling 2->1 keeps platform stream alive; 1->0 cancels and 0->1 re-subscribes', () async {
      final events1 = <NativeEvent>[];
      final events2 = <NativeEvent>[];

      final sub1 = ShutterDropNative.instance.nativeEvents.listen(events1.add);
      await pumpEventQueue();
      final sub2 = ShutterDropNative.instance.nativeEvents.listen(events2.add);
      await pumpEventQueue();

      expect(listenCount, 1);
      expect(cancelCount, 0);

      await sub1.cancel();
      await pumpEventQueue();
      expect(cancelCount, 0);
      expect(listenCount, 1);

      await emitPlatformEvent({
        'type': 'ble_device_found',
        'deviceId': '11:22:33:44:55:66',
      });
      await pumpEventQueue();
      expect(events1, isEmpty);
      expect(events2.map((e) => e.type), ['ble_device_found']);

      await sub2.cancel();
      await pumpEventQueue();
      expect(cancelCount, 1);

      final events3 = <NativeEvent>[];
      final sub3 = ShutterDropNative.instance.nativeEvents.listen(events3.add);
      await pumpEventQueue();
      expect(listenCount, 2);
      expect(cancelCount, 1);

      await emitPlatformEvent({
        'type': 'ble_characteristic_changed',
        'characteristicUuid': '00002005-3dd4-4255-8d62-6dc7b9bd5561',
      });
      await pumpEventQueue();
      expect(events3.map((e) => e.type), ['ble_characteristic_changed']);

      await sub3.cancel();
    });

    test('cancelling before getCapabilities completes does not leak a platform listen', () async {
      pendingCapabilities = Completer<Map<String, Object?>?>();

      final sub = ShutterDropNative.instance.nativeEvents.listen((_) {});
      await sub.cancel();

      pendingCapabilities!.complete(<String, Object?>{
        'platform': 'android',
        'supportsBleGatt': true,
      });
      await pumpEventQueue();

      expect(listenCount, 0);
      expect(cancelCount, 0);
    });

    test('rapid listen->cancel->listen while getCapabilities is pending results in single listen', () async {
      pendingCapabilities = Completer<Map<String, Object?>?>();
      final events = <NativeEvent>[];

      final sub1 = ShutterDropNative.instance.nativeEvents.listen((_) {});
      await sub1.cancel();
      final sub2 = ShutterDropNative.instance.nativeEvents.listen(events.add);

      pendingCapabilities!.complete(<String, Object?>{
        'platform': 'android',
        'supportsBleGatt': true,
      });
      await pumpEventQueue();

      expect(listenCount, 1);
      expect(cancelCount, 0);

      await emitPlatformEvent({
        'type': 'ble_device_found',
        'deviceId': 'AA:BB:CC:DD:EE:01',
      });
      await pumpEventQueue();
      expect(events.map((e) => e.type), ['ble_device_found']);

      await sub2.cancel();
    });

    test('getCapabilities PlatformException is caught gracefully without leaking listen', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        if (call.method == 'getCapabilities') {
          throw PlatformException(code: 'unavailable', message: 'boom');
        }
        return null;
      });

      final sub = ShutterDropNative.instance.nativeEvents.listen((_) {});
      await pumpEventQueue();

      expect(listenCount, 0);
      expect(cancelCount, 0);

      await sub.cancel();
    });
  });

  group('Foreground service, notifications & auto-sleep bridge', () {
    const cameraChannel = MethodChannel('dev.shutterdrop.app/camera');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, null);
    });

    test('forwards foreground service updates, notification permission, and auto-sleep prefs', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'requestNotificationPermission':
            return true;
          case 'getAutoSleepOnClose':
            return false;
          case 'updateForegroundService':
            return true;
          default:
            return null;
        }
      });

      final perm =
          await ShutterDropNative.instance.requestNotificationPermission();
      expect(perm, isTrue);

      final autoSleep = await ShutterDropNative.instance.getAutoSleepOnClose();
      expect(autoSleep, isFalse);

      await ShutterDropNative.instance.setAutoSleepOnClose(
        enabled: true,
        sleepCharacteristicUuid: '00002005-3dd4-4255-8d62-6dc7b9bd5561',
        sleepPayload: Uint8List.fromList([0x80]),
      );

      final updated = await ShutterDropNative.instance.updateForegroundService(
        mode: 'transferring',
        title: '正在导入 1/3 张 · Nikon Z 5',
        text: 'DSC_0001.JPG · 10.0 MB/s · 剩余约 2 秒',
        subText: '33%',
        progress: 33,
        maxProgress: 100,
        cameraModel: 'Nikon Z 5',
        completedCount: 0,
        totalCount: 3,
        autoSleepOnClose: true,
        sleepCharacteristicUuid: '00002005-3dd4-4255-8d62-6dc7b9bd5561',
        sleepPayload: Uint8List.fromList([0x80]),
      );
      expect(updated, isTrue);

      await ShutterDropNative.instance.stopForegroundService(cancelAlerts: true);

      expect(
        calls.map((c) => c.method).toList(),
        [
          'requestNotificationPermission',
          'getAutoSleepOnClose',
          'setAutoSleepOnClose',
          'updateForegroundService',
          'stopForegroundService',
        ],
      );
      final setArgs = Map<Object?, Object?>.from(calls[2].arguments as Map);
      expect(setArgs['enabled'], isTrue);
      expect(
        setArgs['sleepCharacteristicUuid'],
        '00002005-3dd4-4255-8d62-6dc7b9bd5561',
      );
      expect(setArgs['sleepPayload'], Uint8List.fromList([0x80]));

      final fgsArgs = Map<Object?, Object?>.from(calls[3].arguments as Map);
      expect(fgsArgs['mode'], 'transferring');
      expect(fgsArgs['progress'], 33);
      expect(fgsArgs['subText'], '33%');

      final stopArgs = Map<Object?, Object?>.from(calls[4].arguments as Map);
      expect(stopArgs['cancelAlerts'], isTrue);
    });

    test('getAutoSleepOnClose defaults to true when plugin is absent', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, null);
      final autoSleep = await ShutterDropNative.instance.getAutoSleepOnClose();
      expect(autoSleep, isTrue);
    });

    test('encodeJpeg invokes native channel with compression params and falls back safely', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        calls.add(call);
        if (call.method == 'encodeJpeg') {
          return Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(cameraChannel, null);
      });

      final input = Uint8List.fromList([1, 2, 3, 4, 5]);
      final out = await ShutterDropNative.instance.encodeJpeg(
        bytes: input,
        maxEdge: 2048,
        quality: 88,
        skipReencodeMaxBytes: 512000,
      );
      expect(out, Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]));
      expect(calls.length, 1);
      expect(calls.first.method, 'encodeJpeg');
      final args = Map<Object?, Object?>.from(calls.first.arguments as Map);
      expect(args['maxEdge'], 2048);
      expect(args['quality'], 88);
      expect(args['skipReencodeMaxBytes'], 512000);

      // Empty input short-circuits without hitting channel.
      expect(
        await ShutterDropNative.instance.encodeJpeg(bytes: Uint8List(0)),
        isNull,
      );
      expect(calls.length, 1);
    });

    test('WifiBindResult parses radio frequency band and bindToCameraWifiDetailed forwards timeoutMs', () async {
      final band24 = WifiBindResult.fromMap({
        'bound': true,
        'ssid': 'Z_5_8002847',
        'frequencyMhz': 2437,
        'linkSpeedMbps': 72,
      });
      expect(band24.frequencyMhz, 2437);
      expect(band24.linkSpeedMbps, 72);
      expect(band24.is24Ghz, isTrue);
      expect(band24.is5Ghz, isFalse);

      final band5 = WifiBindResult.fromMap({
        'bound': true,
        'ssid': 'Z_5_8002847',
        'frequencyMhz': 5180,
        'linkSpeedMbps': 433,
      });
      expect(band5.is5Ghz, isTrue);
      expect(band5.is24Ghz, isFalse);

      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        calls.add(call);
        if (call.method == 'bindToCameraWifiDetailed') {
          return <String, Object?>{'bound': true, 'frequencyMhz': 5220};
        }
        if (call.method == 'saveToGallery') {
          return false;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(cameraChannel, null);
      });

      final bind = await ShutterDropNative.instance.bindToCameraWifiDetailed(
        ssid: 'Z_5_8002847',
        passphrase: 'pass',
        bssid: 'aa:bb:cc:dd:ee:ff',
        timeout: const Duration(seconds: 12),
      );
      expect(bind.bound, isTrue);
      expect(bind.is5Ghz, isTrue);
      final bindArgs = Map<Object?, Object?>.from(calls.first.arguments as Map);
      expect(bindArgs['timeoutMs'], 12000);

      // saveToGalleryOrNull preserves explicit native `false` failure.
      expect(
        await ShutterDropNative.instance.saveToGalleryOrNull(
          filePath: '/tmp/a.jpg',
          filename: 'a.jpg',
          mimeType: 'image/jpeg',
        ),
        isFalse,
      );

      // When no plugin handler is registered, saveToGalleryOrNull returns null.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, null);
      expect(
        await ShutterDropNative.instance.saveToGalleryOrNull(
          filePath: '/tmp/a.jpg',
          filename: 'a.jpg',
          mimeType: 'image/jpeg',
        ),
        isNull,
      );
    });

    test('isWifiEnabled and ensureWifiEnabled invoke MethodChannel and default safely without plugin', () async {
      // Without plugin registered, both default to true so desktop/web tests stay non-blocking.
      expect(await ShutterDropNative.instance.isWifiEnabled(), isTrue);
      expect(await ShutterDropNative.instance.ensureWifiEnabled(), isTrue);

      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        calls.add(call);
        if (call.method == 'isWifiEnabled') return false;
        if (call.method == 'ensureWifiEnabled') return true;
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(cameraChannel, null);
      });

      expect(await ShutterDropNative.instance.isWifiEnabled(), isFalse);
      expect(
        await ShutterDropNative.instance.ensureWifiEnabled(
          timeout: const Duration(seconds: 20),
        ),
        isTrue,
      );
      expect(calls.map((c) => c.method), ['isWifiEnabled', 'ensureWifiEnabled']);
      final args = Map<Object?, Object?>.from(calls[1].arguments as Map);
      expect(args['timeoutMs'], 20000);
    });

    test('bleConnect forwards optional serviceUuid and deepSleepWakePulse flag', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        calls.add(call);
        if (call.method == 'bleConnect') return true;
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(cameraChannel, null);
      });

      expect(
        await ShutterDropNative.instance.bleConnect(
          'AA:BB:CC:DD:EE:FF',
          serviceUuid: '0000de00-3dd4-4255-8d62-6dc7b9bd5561',
          deepSleepWakePulse: true,
        ),
        isTrue,
      );
      expect(
        await ShutterDropNative.instance.bleConnect('AA:BB:CC:DD:EE:FF'),
        isTrue,
      );
      expect(calls.length, 2);
      expect(calls[0].arguments, {
        'deviceId': 'AA:BB:CC:DD:EE:FF',
        'serviceUuid': '0000de00-3dd4-4255-8d62-6dc7b9bd5561',
        'deepSleepWakePulse': true,
      });
      expect(calls[1].arguments, {
        'deviceId': 'AA:BB:CC:DD:EE:FF',
      });
    });

    test('getStringListStrict and setStringListStrict propagate PlatformException while falling back on MissingPluginException', () async {
      // Without a plugin handler registered (MissingPluginException), safe defaults apply.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, null);
      expect(
        await ShutterDropNative.instance.getStringListStrict('ledger_key'),
        isEmpty,
      );
      await ShutterDropNative.instance.setStringListStrict('ledger_key', ['a']);

      // When native channel throws PlatformException, strict variants propagate it.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        if (call.method == 'getStringList' || call.method == 'setStringList') {
          throw PlatformException(code: 'IO_ERR', message: 'disk busy');
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(cameraChannel, null);
      });

      await expectLater(
        ShutterDropNative.instance.getStringListStrict('ledger_key'),
        throwsA(isA<PlatformException>()),
      );
      await expectLater(
        ShutterDropNative.instance.setStringListStrict('ledger_key', ['a']),
        throwsA(isA<PlatformException>()),
      );

      // Normal return values work cleanly.
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        calls.add(call);
        if (call.method == 'getStringList') return <Object?>['k1', 'k2'];
        return null;
      });
      expect(
        await ShutterDropNative.instance.getStringListStrict('ledger_key'),
        ['k1', 'k2'],
      );
      await ShutterDropNative.instance.setStringListStrict('ledger_key', ['k3']);
      expect(calls.map((c) => c.method), ['getStringList', 'setStringList']);
      expect(calls[1].arguments, {'key': 'ledger_key', 'values': ['k3']});
    });

    test('stampJpegExif forwards full exposure EXIF fields and stripGps flag', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cameraChannel, (call) async {
        calls.add(call);
        if (call.method == 'stampJpegExif') return true;
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(cameraChannel, null);
      });

      final ok = await ShutterDropNative.instance.stampJpegExif(
        filePath: '/tmp/graded.jpg',
        dateTimeOriginal: '2026:12:12 19:31:02',
        make: 'NIKON CORPORATION',
        model: 'NIKON Z 5',
        lensModel: 'NIKKOR Z 50mm f/1.8 S',
        focalLength: '50mm',
        aperture: 'f/1.8',
        shutterSpeed: '1/1000s',
        iso: 400,
        stripGps: true,
      );
      expect(ok, isTrue);
      expect(calls.length, 1);
      expect(calls.first.method, 'stampJpegExif');
      expect(calls.first.arguments, {
        'filePath': '/tmp/graded.jpg',
        'dateTimeOriginal': '2026:12:12 19:31:02',
        'make': 'NIKON CORPORATION',
        'model': 'NIKON Z 5',
        'lensModel': 'NIKKOR Z 50mm f/1.8 S',
        'focalLength': '50mm',
        'aperture': 'f/1.8',
        'shutterSpeed': '1/1000s',
        'iso': 400,
        'stripGps': true,
      });
    });
  });
}
