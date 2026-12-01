import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../config/app_build_config.dart';
import '../state/ble_gps_controller.dart';
import '../state/camera_session_controller.dart';
import '../state/platform_bridge.dart';
import '../theme/shutterdrop_theme.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    super.key,
    required this.controller,
    this.bleController,
    required this.onConnectedGoGallery,
    required this.onConnectedGoTransfers,
  });

  final CameraSessionController controller;
  final BleGpsController? bleController;
  final VoidCallback onConnectedGoGallery;
  final VoidCallback onConnectedGoTransfers;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  WifiProtocol _wifiProtocol = WifiProtocol.nikonPtpIp;
  CameraBrand _wakeupBrand = CameraBrand.nikon;
  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  final _ssidController = TextEditingController();
  final _passController = TextEditingController();
  bool _bindOsWifi = false;

  @override
  void initState() {
    super.initState();
    _hostController = TextEditingController(text: _wifiProtocol.defaultHost);
    _portController = TextEditingController(
      text: _wifiProtocol.defaultPort.toString(),
    );
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _ssidController.dispose();
    _passController.dispose();
    super.dispose();
  }

  void _selectProtocol(WifiProtocol protocol) {
    setState(() {
      _wifiProtocol = protocol;
      _hostController.text = protocol.defaultHost;
      _portController.text = protocol.defaultPort.toString();
    });
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.controller;
    final brandColor = ShutterDropColors.forBrand(cam.activeBrand);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        if (cam.statusError != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: ShutterDropColors.danger.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: ShutterDropColors.danger),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.error_outline,
                  color: ShutterDropColors.danger,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    cam.statusError!,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),

        if (cam.isConnected)
          Card(
            color: brandColor.withValues(alpha: 0.10),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.check_circle, color: brandColor),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${cam.cameraModel} · 已就绪',
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: cam.disconnect,
                        child: const Text('断开'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '链路: ${cam.transportBadge} · 存储卷: ${cam.storages.length} 个',
                    style: const TextStyle(
                      color: ShutterDropColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  if (cam.isPowerOffSession) ...[
                    const SizedBox(height: 6),
                    Text(
                      cam.wakeupStatusMessage ?? '关机 BLE 唤醒 · 高速 Wi-Fi 已连接',
                      style: const TextStyle(
                        color: ShutterDropColors.cyan,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: widget.onConnectedGoGallery,
                          icon: const Icon(Icons.photo_library_outlined),
                          label: const Text('浏览相册 & 水印分享'),
                        ),
                      ),
                      if (cam.isPowerOffSession) ...[
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          key: const Key('btn_remote_sleep'),
                          onPressed: () => cam.sleepBackAndDisconnect(
                            ble: widget.bleController,
                          ),
                          icon: const Icon(Icons.bedtime_outlined, size: 17),
                          label: const Text('远程休眠'),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),

        if (cam.isConnected) const SizedBox(height: 14),

        // 1. USB-C Wired Mode (Universal across all 5 brands)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.usb_rounded,
                      color: ShutterDropColors.cyan,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'USB-C 有线极速直连（五品牌通用）',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '刷新 USB 设备',
                      onPressed: cam.refreshUsbCameras,
                      icon: const Icon(Icons.refresh, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  '自动识别哈苏（含内置 1TB SSD）、索尼、尼康、佳能、富士，支持大体积 RAW 边读边落盘。',
                  style: TextStyle(
                    fontSize: 12,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                if (cam.usbCameras.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: ShutterDropColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: ShutterDropColors.border),
                    ),
                    child: const Text(
                      '未检测到 OTG 相机。插上数据线后系统将自动弹出权限授权。',
                      style: TextStyle(
                        fontSize: 12,
                        color: ShutterDropColors.textSecondary,
                      ),
                    ),
                  )
                else
                  ...cam.usbCameras.map(
                    (d) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const CircleAvatar(
                        backgroundColor: ShutterDropColors.surfaceElevated,
                        child: Icon(
                          Icons.camera_alt,
                          color: ShutterDropColors.cyan,
                        ),
                      ),
                      title: Text(d.productName),
                      subtitle: Text(
                        '${d.manufacturerName} · VID 0x${d.vendorId.toRadixString(16).toUpperCase()}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      trailing: FilledButton(
                        onPressed: cam.isConnecting
                            ? null
                            : () async {
                                final ok = await cam.connectUsb(d);
                                if (ok && mounted) {
                                  widget.onConnectedGoGallery();
                                }
                              },
                        child: const Text('直连'),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),

        // 2. Wi-Fi Wireless Mode (Protocol selector)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.wifi, color: ShutterDropColors.gold),
                    SizedBox(width: 8),
                    Text(
                      'Wi-Fi 无线连接（多协议适配）',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: WifiProtocol.values.map((p) {
                    final selected = _wifiProtocol == p;
                    return ChoiceChip(
                      label: Text(p.label),
                      selected: selected,
                      onSelected: (_) => _selectProtocol(p),
                    );
                  }).toList(growable: false),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _hostController,
                        decoration: const InputDecoration(labelText: '相机 IP'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 102,
                      child: TextField(
                        controller: _portController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: '端口'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _bindOsWifi,
                  onChanged: (v) => setState(() => _bindOsWifi = v),
                  title: const Text(
                    '自动绑定到相机无外网热点',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
                if (_bindOsWifi) ...[
                  TextField(
                    controller: _ssidController,
                    decoration: const InputDecoration(
                      labelText: '相机 Wi-Fi SSID',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _passController,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'Wi-Fi 密码'),
                  ),
                  const SizedBox(height: 10),
                ],
                const SizedBox(height: 6),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: cam.isConnecting
                        ? null
                        : () async {
                            final port = int.tryParse(_portController.text) ??
                                _wifiProtocol.defaultPort;
                            final ok = await cam.connectWifi(
                              protocol: _wifiProtocol,
                              host: _hostController.text,
                              port: port,
                              ssid: _ssidController.text,
                              passphrase: _passController.text,
                              bindOsWifi: _bindOsWifi,
                            );
                            if (ok && mounted) {
                              widget.onConnectedGoGallery();
                            }
                          },
                    icon: const Icon(Icons.link),
                    label: Text('通过 ${_wifiProtocol.label} 连接'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),

        // 3. Built-in High-Speed FTP Push Receiver (Sony / Nikon / Canon pro workflow)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.bolt, color: ShutterDropColors.accent),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '极速 FTP 接收端（索尼等全系 5GHz 无线推图）',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '相机配置目标地址 ${cam.localIpAddress ?? '本机局域网 IP'}:2121（账号 shutter / 密码 drop），拍完即自动推送到手机并弹出分享。',
                  style: const TextStyle(
                    fontSize: 12,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonalIcon(
                        key: const Key('btn_start_ftp_receiver'),
                        onPressed: cam.isConnecting
                            ? null
                            : () async {
                                final ok = await cam.startFtpReceiver();
                                if (ok && mounted) {
                                  widget.onConnectedGoTransfers();
                                }
                              },
                        icon: const Icon(Icons.wifi_tethering),
                        label: const Text('开启 FTP 接收'),
                      ),
                    ),
                    if (AppBuildConfig.enableDemoSim) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          key: const Key('btn_sim_sony_ftp_push'),
                          onPressed: cam.isConnecting
                              ? null
                              : () async {
                                  await cam.simulateFtpPush(
                                    senderBrand: CameraBrand.sony,
                                  );
                                  if (mounted) {
                                    widget.onConnectedGoTransfers();
                                  }
                                },
                          icon: const Icon(Icons.upload_file),
                          label: const Text('模拟索尼推图'),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),

        // 4. Power-Off High-Speed Transfer (BLE Wake-to-Wi-Fi across 5 brands)
        _buildPowerOffWakeupCard(cam),

        // 5. 5-Brand Virtual Camera Lab (Prioritizing Hasselblad & Sony)
        if (AppBuildConfig.enableDemoSim) ...[
          const SizedBox(height: 14),
          Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(
                      Icons.science_outlined,
                      color: ShutterDropColors.gold,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '五品牌离线虚拟相机实验室',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  '无真机即可体验 5 大品牌多卡槽浏览、RAW 内嵌高清预览提取与 EXIF 水印分享：',
                  style: TextStyle(
                    fontSize: 12,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                ...[
                  (
                    brand: CameraBrand.hasselblad,
                    title: '启动哈苏 X2D 100C 模拟',
                    subtitle: '内置 1TB SSD + CFexpress · .3FR/.FFF',
                  ),
                  (
                    brand: CameraBrand.sony,
                    title: '启动索尼 α7R V 模拟',
                    subtitle: 'HTTP JSON-RPC + CFexpress · .ARW/.HIF',
                  ),
                  (
                    brand: CameraBrand.nikon,
                    title: '启动尼康 Z5 模拟',
                    subtitle: 'PTP/IP 双 SD 卡 + BLE GPS · .NEF/.MOV',
                  ),
                  (
                    brand: CameraBrand.canon,
                    title: '启动佳能 EOS R5 模拟',
                    subtitle: 'CCAPI REST + CFexpress · .CR3/.MP4',
                  ),
                  (
                    brand: CameraBrand.fujifilm,
                    title: '启动富士 X-T5 模拟',
                    subtitle: '55740 PTP/IP 双卡槽 · .RAF/.JPG',
                  ),
                ].map(
                  (entry) {
                    final accent = ShutterDropColors.forBrand(entry.brand);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          key: Key('btn_sim_${entry.brand.name}'),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            side: BorderSide(
                              color: accent.withValues(alpha: 0.45),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: cam.isConnecting
                              ? null
                              : () async {
                                  final ok = await cam.connectBrandSimulator(
                                    entry.brand,
                                  );
                                  if (ok && mounted) {
                                    widget.onConnectedGoGallery();
                                  }
                                },
                          child: Row(
                            children: [
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: accent,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      entry.title,
                                      style: const TextStyle(
                                        color: ShutterDropColors.textPrimary,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                      ),
                                    ),
                                    Text(
                                      entry.subtitle,
                                      style: const TextStyle(
                                        color: ShutterDropColors.textSecondary,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const Icon(
                                Icons.arrow_forward_ios_rounded,
                                size: 14,
                                color: ShutterDropColors.textSecondary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        ],
      ],
    );
  }

  Widget _buildPowerOffWakeupCard(CameraSessionController cam) {
    final profile = PowerOffWakeupCatalog.forBrand(_wakeupBrand);
    final ble = widget.bleController;
    final statusMsg = cam.wakeupStatusMessage;

    return Card(
      key: const Key('card_power_off_transfer'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.bluetooth_searching, color: ShutterDropColors.cyan),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '关机高速取图（BLE 唤醒 Wi-Fi）',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              '不用从包里掏出相机开机：先发低功耗 BLE 脉冲唤醒机内 Wi-Fi 射频，再切满速 PTP/IP / HTTP / FTP 通道拿原图，传完可一键休眠。',
              style: TextStyle(
                fontSize: 12,
                color: ShutterDropColors.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: PowerOffWakeupCatalog.all.map((p) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      key: Key('wake_brand_${p.brand.name}'),
                      label: Text(p.brand.displayName),
                      selected: _wakeupBrand == p.brand,
                      onSelected: (_) => setState(() => _wakeupBrand = p.brand),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ShutterDropColors.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: ShutterDropColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${profile.featureName} → ${profile.highSpeedProtocolLabel}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: ShutterDropColors.cyan,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '机内设置：${profile.cameraMenuPath}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    profile.speedNote,
                    style: const TextStyle(
                      fontSize: 11,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '续航提示：${profile.batteryNote}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: ShutterDropColors.gold,
                    ),
                  ),
                ],
              ),
            ),
            if (statusMsg != null) ...[
              const SizedBox(height: 8),
              Text(
                statusMsg,
                style: const TextStyle(
                  fontSize: 11,
                  color: ShutterDropColors.cyan,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('btn_ble_wake_connect'),
                    onPressed: (cam.isConnecting || ble == null)
                        ? null
                        : () async {
                            final ok = await cam.wakePowerOffCameraAndConnect(
                              brand: _wakeupBrand,
                              ble: ble,
                              host: _hostController.text,
                              port: int.tryParse(_portController.text),
                              ssid: _ssidController.text,
                              passphrase: _passController.text,
                              simulated: false,
                            );
                            if (ok && mounted) {
                              widget.onConnectedGoGallery();
                            }
                          },
                    icon: const Icon(Icons.bluetooth_connected, size: 17),
                    label: const Text('BLE 唤醒真机'),
                  ),
                ),
                if (AppBuildConfig.enableDemoSim) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('btn_sim_power_off_wake'),
                      onPressed: (cam.isConnecting || ble == null)
                          ? null
                          : () async {
                              final ok = await cam.wakePowerOffCameraAndConnect(
                                brand: _wakeupBrand,
                                ble: ble,
                                simulated: true,
                              );
                              if (ok && mounted) {
                                widget.onConnectedGoGallery();
                              }
                            },
                      icon: const Icon(Icons.bolt, size: 17),
                      label: const Text('模拟关机唤醒'),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
