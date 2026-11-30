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
}

abstract final class PowerOffWakeupCatalog {
  static const nikon = BrandPowerOffProfile(
    brand: CameraBrand.nikon,
    supportsPowerOffTransfer: true,
    featureName: '关机时发送 (BLE 唤醒 PTP/IP)',
    cameraMenuPath: '相机设置菜单 → 连接到智能设备 → 关机时发送 → 开启',
    bleServiceUuid: '0000DE00-3DD4-4255-8D62-6DC7B9BD5561',
    wakeupCharacteristicUuid: '00002009-0000-1000-8000-00805F9B34FB',
    highSpeedProtocolLabel: 'PTP/IP 15740 (Wi-Fi)',
    speedNote:
        'SnapBridge 关机默认常走纯蓝牙传 2MP 小图（约 0.05–0.2 MB/s）所以很慢；ShutterDrop 先用 BLE 发送唤醒指令拉起机内 Wi-Fi 射频模块，再走 PTP/IP 满速直传原图/RAW。',
    batteryNote: '关机待机约消耗机内休眠电量，传完可点「远程休眠」节省电量。',
  );

  static const sony = BrandPowerOffProfile(
    brand: CameraBrand.sony,
    supportsPowerOffTransfer: true,
    featureName: '关机时连接 (Cnct. during Power OFF)',
    cameraMenuPath: '网络 (Network) → 智能手机连接 → 关机时连接 → 开',
    bleServiceUuid: '8000FF00-FF00-FFFF-FFFF-FFFFFFFFFFFF',
    wakeupCharacteristicUuid: '0000FF01-0000-1000-8000-00805F9B34FB',
    highSpeedProtocolLabel: '5GHz HTTP / FTP Push',
    speedNote:
        '相机无需从背包取出即可被蓝牙远程开机唤醒 5GHz Wi-Fi / FTP 推送通道，告别关机低速检索，实测可达 5GHz 满速传图。',
    batteryNote: '长期存放相机超过 3 天建议关闭此选项以免蓝牙持续待机耗电。',
  );

  static const canon = BrandPowerOffProfile(
    brand: CameraBrand.canon,
    supportsPowerOffTransfer: true,
    featureName: '关机时保持连接 (Stay conn. if off)',
    cameraMenuPath: '扳手设置菜单 → 蓝牙设置 → 关机时保持连接 → 启用',
    bleServiceUuid: '00050000-0000-1000-8000-00805F9B0131',
    wakeupCharacteristicUuid: '00050002-0000-1000-8000-00805F9B0131',
    highSpeedProtocolLabel: 'Canon CCAPI / PTP-IP',
    speedNote:
        '通过蓝牙维持低功耗配对心跳，取图时瞬间拉起相机侧 5GHz AP，通过 CCAPI REST 并发拉取缩略图与无损 CR3/JPG。',
    batteryNote: '支持蓝牙远程唤醒浏览后立即断网回休眠。',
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
