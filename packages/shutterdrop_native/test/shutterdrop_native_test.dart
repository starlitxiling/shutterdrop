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

  test('WifiBindResult.fromMap parses bound metadata and normalizes blanks', () {
    final full = WifiBindResult.fromMap({
      'bound': true,
      'gatewayIp': '192.168.1.1',
      'localIp': '192.168.1.2',
      'ssid': 'Nikon_Z8_1234',
    });
    expect(full.bound, isTrue);
    expect(full.gatewayIp, '192.168.1.1');
    expect(full.localIp, '192.168.1.2');
    expect(full.ssid, 'Nikon_Z8_1234');

    final blankStrings = WifiBindResult.fromMap({
      'bound': true,
      'gatewayIp': '   ',
      'localIp': '',
      'ssid': null,
    });
    expect(blankStrings.bound, isTrue);
    expect(blankStrings.gatewayIp, isNull);
    expect(blankStrings.localIp, isNull);
    expect(blankStrings.ssid, isNull);

    final failed = WifiBindResult.fromMap({'bound': false});
    expect(failed.bound, isFalse);
    expect(failed.gatewayIp, isNull);
    expect(failed.localIp, isNull);
    expect(failed.ssid, isNull);

    expect(WifiBindResult.failed.bound, isFalse);
    expect(WifiBindResult.failed.gatewayIp, isNull);
    expect(WifiBindResult.failed.localIp, isNull);
    expect(WifiBindResult.failed.ssid, isNull);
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
    });
    expect(bondedCamera.bonded, isTrue);
    expect(bondedCamera.isCamera, isTrue);

    final plainBle = NativeBleDevice.fromMap({
      'deviceId': '11:22:33:44:55:66',
      'name': 'Headphones',
      'rssi': -70,
    });
    expect(plainBle.bonded, isFalse);
    expect(plainBle.isCamera, isFalse);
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
    expect(recordedCalls.map((c) => c.method), ['pickLocalMediaFile']);
    expect(recordedCalls.single.arguments, isNull);
  });
}
