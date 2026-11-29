import 'package:flutter/material.dart';
import 'package:nikon_ptp/nikon_ptp.dart';

import '../state/camera_session_controller.dart';
import '../theme/zbridge_theme.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    super.key,
    required this.controller,
    required this.onConnectedNavigateToGallery,
  });

  final CameraSessionController controller;
  final VoidCallback onConnectedNavigateToGallery;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _ipController = TextEditingController(text: NikonConstants.defaultCameraIp);
  final _portController =
      TextEditingController(text: NikonConstants.defaultPtpIpPort.toString());
  final _ssidController = TextEditingController(text: 'Nikon_Z_5_');
  final _passController = TextEditingController();
  bool _bindOsWifi = true;

  @override
  void dispose() {
    _ipController.dispose();
    _portController.dispose();
    _ssidController.dispose();
    _passController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.controller;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        _StatusHeroCard(
          controller: cam,
          onOpenGallery: widget.onConnectedNavigateToGallery,
        ),
        if (cam.statusError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: ZBridgeColors.danger.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: ZBridgeColors.danger.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline, color: ZBridgeColors.danger, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    cam.statusError!,
                    style: const TextStyle(fontSize: 12, color: ZBridgeColors.textPrimary),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        _buildSimulatorCard(cam),
        const SizedBox(height: 14),
        _buildUsbCard(cam),
        const SizedBox(height: 14),
        _buildWifiCard(cam),
      ],
    );
  }

  Widget _buildSimulatorCard(CameraSessionController cam) {
    final active = cam.mode == ConnectionMode.simulator;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _IconBadge(
                  icon: Icons.memory_rounded,
                  color: ZBridgeColors.accent,
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Nikon Z5 虚拟相机联调',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                      SizedBox(height: 2),
                      Text(
                        '无真机离线测试双 UHS-II 卡槽、缩略图、NEF/MOV 传输',
                        style: TextStyle(fontSize: 12, color: ZBridgeColors.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('btn_connect_simulator'),
                onPressed: cam.isConnecting
                    ? null
                    : () async {
                        if (active) {
                          await cam.disconnect();
                        } else {
                          final ok = await cam.connectSimulator();
                          if (ok && mounted) {
                            widget.onConnectedNavigateToGallery();
                          }
                        }
                      },
                style: FilledButton.styleFrom(
                  backgroundColor: active
                      ? ZBridgeColors.surfaceElevated
                      : ZBridgeColors.accent,
                  foregroundColor: active
                      ? ZBridgeColors.textPrimary
                      : const Color(0xFF141108),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                icon: Icon(active ? Icons.power_settings_new : Icons.play_arrow_rounded),
                label: Text(
                  active ? '断开虚拟相机' : '一键启动 Z5 模拟会话',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUsbCard(CameraSessionController cam) {
    final cameras = cam.usbCameras;
    final active = cam.mode == ConnectionMode.usb;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const _IconBadge(
                  icon: Icons.usb_rounded,
                  color: ZBridgeColors.cyan,
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'USB-C 有线极速直连',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'USB 3.2 Gen 1 · 256KB 流式通道直写相册',
                        style: TextStyle(fontSize: 12, color: ZBridgeColors.textSecondary),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '刷新 USB 设备',
                  onPressed: cam.refreshUsbCameras,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (cameras.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: ZBridgeColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  '未检测到 USB-C 相机。请使用数据线连接尼康 Z5 并开启相机电源。',
                  style: TextStyle(fontSize: 12, color: ZBridgeColors.textSecondary),
                ),
              )
            else
              ...cameras.map(
                (d) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    tileColor: ZBridgeColors.surfaceElevated,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    title: Text(d.productName, style: const TextStyle(fontSize: 13)),
                    subtitle: Text(
                      'VID 0x${d.vendorId.toRadixString(16)} · PID 0x${d.productId.toRadixString(16)}',
                      style: const TextStyle(fontSize: 11, color: ZBridgeColors.textSecondary),
                    ),
                    trailing: FilledButton(
                      onPressed: cam.isConnecting
                          ? null
                          : () async {
                              if (active) {
                                await cam.disconnect();
                              } else {
                                final ok = await cam.connectUsb(d.deviceId);
                                if (ok && mounted) {
                                  widget.onConnectedNavigateToGallery();
                                }
                              }
                            },
                      child: Text(active ? '断开' : '连接'),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildWifiCard(CameraSessionController cam) {
    final active = cam.mode == ConnectionMode.wifiPtpIp;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                _IconBadge(
                  icon: Icons.wifi_tethering_rounded,
                  color: Color(0xFF60A5FA),
                ),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Wi-Fi 5GHz PTP/IP 直连',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'TCP 15740 双通道 · 支持无外网时锁定相机热点',
                        style: TextStyle(fontSize: 12, color: ZBridgeColors.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: _ipController,
                    decoration: const InputDecoration(labelText: '相机 IP 地址'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _portController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'PTP/IP 端口'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                '自动绑定相机 Wi-Fi 热点（防系统切回 5G 断流）',
                style: TextStyle(fontSize: 13),
              ),
              value: _bindOsWifi,
              onChanged: (v) => setState(() => _bindOsWifi = v),
            ),
            if (_bindOsWifi) ...[
              TextField(
                controller: _ssidController,
                decoration: const InputDecoration(labelText: '相机热点 SSID（可选）'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _passController,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'WPA2 密码（如已设置）'),
              ),
              const SizedBox(height: 12),
            ],
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const ValueKey('btn_connect_wifi'),
                onPressed: cam.isConnecting
                    ? null
                    : () async {
                        if (active) {
                          await cam.disconnect();
                        } else {
                          final port = int.tryParse(_portController.text.trim()) ??
                              NikonConstants.defaultPtpIpPort;
                          final ok = await cam.connectWifi(
                            host: _ipController.text.trim(),
                            port: port,
                            ssid: _ssidController.text.trim(),
                            passphrase: _passController.text,
                            bindOsWifi: _bindOsWifi,
                          );
                          if (ok && mounted) {
                            widget.onConnectedNavigateToGallery();
                          }
                        }
                      },
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  side: const BorderSide(color: ZBridgeColors.border),
                ),
                icon: Icon(active ? Icons.link_off : Icons.wifi_rounded),
                label: Text(active ? '断开 Wi-Fi PTP/IP' : '连接 PTP/IP 相机'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusHeroCard extends StatelessWidget {
  const _StatusHeroCard({
    required this.controller,
    required this.onOpenGallery,
  });

  final CameraSessionController controller;
  final VoidCallback onOpenGallery;

  @override
  Widget build(BuildContext context) {
    final connected = controller.isConnected;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: connected
              ? [const Color(0xFF1E2633), const Color(0xFF151921)]
              : [ZBridgeColors.surface, ZBridgeColors.surface],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: connected
              ? ZBridgeColors.accent.withValues(alpha: 0.45)
              : ZBridgeColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      connected ? controller.cameraModel : '等待连接 Nikon Z5',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      connected
                          ? '通道: ${controller.transportBadge}'
                          : '支持 USB-C 有线、5GHz Wi-Fi PTP/IP 或虚拟相机模式',
                      style: const TextStyle(
                        fontSize: 12,
                        color: ZBridgeColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (connected)
                FilledButton(
                  onPressed: onOpenGallery,
                  style: FilledButton.styleFrom(
                    backgroundColor: ZBridgeColors.accent,
                    foregroundColor: const Color(0xFF141108),
                  ),
                  child: const Text('浏览相册'),
                ),
            ],
          ),
          if (connected && controller.storages.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: controller.storages.map((s) {
                final maxGb = s.maxCapacityBytes > 0
                    ? (s.maxCapacityBytes / (1024 * 1024 * 1024)).round()
                    : 0;
                final freeGb = s.freeSpaceBytes > 0
                    ? (s.freeSpaceBytes / (1024 * 1024 * 1024)).round()
                    : 0;
                return Expanded(
                  child: Container(
                    margin: const EdgeInsets.only(right: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: ZBridgeColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '卡槽 ${s.slotNumber}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: ZBridgeColors.accent,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          maxGb > 0 ? '可用 $freeGb / $maxGb GB' : s.volumeLabel,
                          style: const TextStyle(
                            fontSize: 11,
                            color: ZBridgeColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(growable: false),
            ),
          ],
        ],
      ),
    );
  }
}

class _IconBadge extends StatelessWidget {
  const _IconBadge({required this.icon, required this.color});
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(11),
      ),
      child: Icon(icon, color: color, size: 22),
    );
  }
}
