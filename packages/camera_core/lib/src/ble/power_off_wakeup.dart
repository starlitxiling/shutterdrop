import '../camera_contract.dart';

/// Describes how each camera brand handles powered-off / backpack standby
/// Bluetooth Low Energy (BLE) wake-up into high-speed Wi-Fi file transfer.
class BrandPowerOffProfile {
  const BrandPowerOffProfile({
    required this.brand,
    required this.supportsPowerOffTransfer,
    required this.featureName,
    required this.cameraMenuPath,
    required this.bleServiceUuid,
    required this.wakeupCharacteristicUuid,
    required this.highSpeedProtocolLabel,
    required this.speedNote,
    required this.batteryNote,
    this.wifiSsidPrefixes = const <String>[],
    this.defaultGatewayHost = '192.168.1.1',
    this.wakeupPayloadBytes = const <int>[],
    this.sleepPayloadBytes = const <int>[],
    this.wifiCredentialCharacteristicUuid,
    this.isVerifiedHardwareProtocol = false,
    this.protocolEvidenceNote = '',
  });

  final CameraBrand brand;
  final bool supportsPowerOffTransfer;
  final String featureName;
  final String cameraMenuPath;
  final String bleServiceUuid;
  final String wakeupCharacteristicUuid;
  final String highSpeedProtocolLabel;
  final String speedNote;
  final String batteryNote;
  final List<String> wifiSsidPrefixes;
  final String defaultGatewayHost;
  final List<int> wakeupPayloadBytes;
  final List<int> sleepPayloadBytes;
  final String? wifiCredentialCharacteristicUuid;
  final bool isVerifiedHardwareProtocol;
  final String protocolEvidenceNote;
}

abstract final class PowerOffWakeupCatalog {
  static const nikon = BrandPowerOffProfile(
    brand: CameraBrand.nikon,
    supportsPowerOffTransfer: true,
    featureName: '关机时发送 (BLE 唤醒 PTP/IP)',
    cameraMenuPath: '相机设置菜单 → 连接到智能设备 → 关机时发送 → 开启',
    bleServiceUuid: '0000DE00-3DD4-4255-8D62-6DC7B9BD5561',
    wakeupCharacteristicUuid: '00002005-3DD4-4255-8D62-6DC7B9BD5561',
    highSpeedProtocolLabel: 'PTP/IP 15740 (Wi-Fi)',
    speedNote:
        'SnapBridge 关机默认常走纯蓝牙传 2MP 小图（约 0.05–0.2 MB/s）所以很慢；ShutterDrop 先用 BLE 发送唤醒指令拉起机内 Wi-Fi 射频模块，再走 PTP/IP 满速直传原图/RAW。',
    batteryNote: '关机待机约消耗机内休眠电量，传完可点「远程休眠」节省电量。',
    wifiSsidPrefixes: <String>['Nikon_', 'NIKON_', 'Z_'],
    defaultGatewayHost: '192.168.1.1',
    wakeupPayloadBytes: <int>[0x01],
    sleepPayloadBytes: <int>[0x80],
    wifiCredentialCharacteristicUuid: '00002004-3DD4-4255-8D62-6DC7B9BD5561',
    isVerifiedHardwareProtocol: true,
    protocolEvidenceNote:
        'Verified via SnapBridge smali (FullSnap), nsg, furble, ZPill & birdcam: '
        'Service 0000DE00-3DD4-4255-8D62-6DC7B9BD5561; after 00002000 4-stage '
        'Blowfish CBC-MAC auth, write [0x01] (bit0) to 00002005 '
        '(CONNECTION_ESTABLISHMENT) to start Wi-Fi AP and [0x80] (bit7) to '
        'stop/sleep Wi-Fi AP; 00002004 (CONNECTION_CONFIGURATION) holds '
        'encrypted Wi-Fi credentials.',
  );

  static const sony = BrandPowerOffProfile(
    brand: CameraBrand.sony,
    supportsPowerOffTransfer: true,
    featureName: '关机时连接 (Cnct. during Power OFF)',
    cameraMenuPath: '网络 (Network) → 智能手机连接 → 关机时连接 → 开',
    bleServiceUuid: '8000CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF',
    wakeupCharacteristicUuid: '8000CC02-CC00-FFFF-FFFF-FFFFFFFFFFFF',
    highSpeedProtocolLabel: '5GHz HTTP / FTP Push',
    speedNote:
        '相机无需从背包取出即可被蓝牙远程开机唤醒 5GHz Wi-Fi / FTP 推送通道，告别关机低速检索，实测可达 5GHz 满速传图。',
    batteryNote: '长期存放相机超过 3 天建议关闭此选项以免蓝牙持续待机耗电。',
    wifiSsidPrefixes: <String>['DIRECT-'],
    defaultGatewayHost: '192.168.122.1',
    wakeupPayloadBytes: <int>[0x01, 0x01],
    sleepPayloadBytes: <int>[0x01, 0x00],
    wifiCredentialCharacteristicUuid: '8000CC06-CC00-FFFF-FFFF-FFFFFFFFFFFF',
    isVerifiedHardwareProtocol: false,
    protocolEvidenceNote:
        'Service 8000CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF (Camera Control/Wi-Fi Handoff), '
        'CC02 (CameraControlCharacteristic), CC06/CC07 (WifiSsid/WifiPassword), and '
        'advertising Tag 0x21 flags (0x80 WirelessPowerOnEnabled, 0x20 WifiHandoverSupported, '
        '0x10 WifiHandoverEnabled) are corroborated by Get Hypoxic reverse-engineering '
        '(8000FF00/FF01 is RMT-P1BT shutter remote only). Exact CC02 Wi-Fi wakeup/sleep '
        'payload bytes are best-effort placeholders requiring physical HCI sniff of Creators\' App.',
  );

  static const canon = BrandPowerOffProfile(
    brand: CameraBrand.canon,
    supportsPowerOffTransfer: true,
    featureName: '关机时保持连接 (Stay conn. if off)',
    cameraMenuPath: '扳手设置菜单 → 蓝牙设置 → 关机时保持连接 → 启用',
    bleServiceUuid: '00020000-0000-1000-0000-D8492FFFA821',
    wakeupCharacteristicUuid: '00020002-0000-1000-0000-D8492FFFA821',
    highSpeedProtocolLabel: 'Canon CCAPI / PTP-IP',
    speedNote:
        '通过蓝牙维持低功耗配对心跳，取图时瞬间拉起相机侧 5GHz AP，通过 CCAPI REST 并发拉取缩略图与无损 CR3/JPG。',
    batteryNote: '支持蓝牙远程唤醒浏览后立即断网回休眠。',
    wifiSsidPrefixes: <String>['EOS', 'Canon', 'CANON'],
    defaultGatewayHost: '192.168.1.2',
    wakeupPayloadBytes: <int>[0x01],
    sleepPayloadBytes: <int>[0x00],
    wifiCredentialCharacteristicUuid: '00020004-0000-1000-0000-D8492FFFA821',
    isVerifiedHardwareProtocol: true,
    protocolEvidenceNote:
        'Verified via public Canon BLE reverse-engineering (iandouglasscott.com, '
        '3bl3gamer/canon-bluetooth-control): Wi-Fi AP Service '
        '00020000-0000-1000-0000-D8492FFFA821 (distinct from 00050000 BR-E1 remote); '
        'write [0x0A] then [0x01] to 00020002 after 00010000 handshake to populate '
        'SSID (00020004) / password (00020006) and start Wi-Fi AP (notify on 00020003). '
        'Sleep bytes [0x00] are best-effort teardown.',
  );

  static const fujifilm = BrandPowerOffProfile(
    brand: CameraBrand.fujifilm,
    supportsPowerOffTransfer: true,
    featureName: '关机时连接 (Connect While Power Off)',
    cameraMenuPath: '网络/USB 设置 → 蓝牙/智能手机设置 → 关机时连接 → 开',
    bleServiceUuid: '40004000-0000-1000-8000-00805F9B34FB',
    wakeupCharacteristicUuid: '40004002-0000-1000-8000-00805F9B34FB',
    highSpeedProtocolLabel: 'Fujifilm 55740 Wi-Fi',
    speedNote:
        '保持关机后蓝牙握手不断线，需要取片时一键唤醒机内 5GHz Wi-Fi（55740 端口）高速读取，无需在包里掏相机拨动电源。',
    batteryNote: '蓝牙待机唤醒后建议及时传完断开以节省 NP-W235 电量。',
    wifiSsidPrefixes: <String>['FUJIFILM-'],
    defaultGatewayHost: '192.168.0.1',
    wakeupPayloadBytes: <int>[0x01],
    sleepPayloadBytes: <int>[0x00],
    wifiCredentialCharacteristicUuid: null,
    isVerifiedHardwareProtocol: false,
    protocolEvidenceNote:
        'Wi-Fi AP gateway 192.168.0.1:55740 and FUJIFILM- SSID prefix are community-verified '
        '(libfuji/Cascable notes), and gkoh/furble documents BLE pairing/shutter. '
        'Proprietary XApp GATT UUIDs and opcodes for Connect While Power Off Wi-Fi handoff '
        'are not publicly documented; UUIDs and payload bytes are best-effort placeholders '
        'requiring physical HCI sniff.',
  );

  static const hasselblad = BrandPowerOffProfile(
    brand: CameraBrand.hasselblad,
    supportsPowerOffTransfer: true,
    featureName: '远程激活 (Remote Activation · X2D II 等新款)',
    cameraMenuPath: '主菜单 → 连接设置 (Connection) → 远程激活 (部分老款如初代 X2D 100C 需开机/待机)',
    bleServiceUuid: '0000FE59-0000-1000-8000-00805F9B34FB',
    wakeupCharacteristicUuid: '00002A39-0000-1000-8000-00805F9B34FB',
    highSpeedProtocolLabel: 'Wi-Fi / USB-C 1TB SSD 直读',
    speedNote:
        '支持远程激活的哈苏新款机身可通过低功耗蓝牙唤醒并读取内置 1TB SSD；初代 X2D 100C 等侧重电源保护的机型建议使用休眠待机或 USB-C 直连高速读卡。',
    batteryNote: '传输结束后可发送「远程休眠」关闭无线射频与主板供电。',
    wifiSsidPrefixes: <String>['X2D', 'Hasselblad', 'CFV'],
    defaultGatewayHost: '192.168.2.1',
    wakeupPayloadBytes: <int>[0x01],
    sleepPayloadBytes: <int>[0x00],
    wifiCredentialCharacteristicUuid: null,
    isVerifiedHardwareProtocol: false,
    protocolEvidenceNote:
        'X2D Wi-Fi Hotspot gateway 192.168.2.1 and BLE-to-Wi-Fi bootstrap with Phocus Mobile 2 '
        'are community-observed, but Hasselblad Remote Activation GATT UUIDs and wakeup/sleep '
        'opcodes have no public reverse-engineering dump; UUIDs and payload bytes are '
        'best-effort placeholders requiring physical HCI sniff.',
  );

  static const List<BrandPowerOffProfile> all = <BrandPowerOffProfile>[
    nikon,
    sony,
    canon,
    fujifilm,
    hasselblad,
  ];

  static BrandPowerOffProfile forBrand(CameraBrand brand) {
    return switch (brand) {
      CameraBrand.nikon => nikon,
      CameraBrand.sony => sony,
      CameraBrand.canon => canon,
      CameraBrand.fujifilm => fujifilm,
      CameraBrand.hasselblad => hasselblad,
      CameraBrand.generic => nikon,
    };
  }
}
