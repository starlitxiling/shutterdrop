import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config/app_build_config.dart';
import '../state/ble_gps_controller.dart';
import '../theme/shutterdrop_theme.dart';

class BleGpsScreen extends StatelessWidget {
  const BleGpsScreen({super.key, required this.controller});

  final BleGpsController controller;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      controller.isConnected
                          ? Icons.bluetooth_connected
                          : Icons.bluetooth,
                      color: controller.isConnected
                          ? ShutterDropColors.cyan
                          : ShutterDropColors.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        controller.isConnected
                            ? '已连接: ${controller.connectedDeviceName}'
                            : '多品牌蓝牙伴侣 & GPS 写入',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  '支持尼康 Z 系列 BLE 0xDE00（时钟 0x2006 / 地理坐标 0x2007），及通用蓝牙低功耗设备探测。',
                  style: TextStyle(
                    fontSize: 12,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                if (controller.isConnected)
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      key: const Key('btn_ble_disconnect'),
                      onPressed: controller.disconnect,
                      child: const Text('断开连接'),
                    ),
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        key: const Key('btn_ble_scan'),
                        onPressed: controller.isScanning
                            ? controller.stopScan
                            : () => controller.startScan(),
                        icon: Icon(
                          controller.isScanning
                              ? Icons.stop
                              : Icons.bluetooth_searching,
                        ),
                        label: Text(
                          controller.isScanning ? '停止扫描' : '扫描相机蓝牙',
                        ),
                      ),
                      if (AppBuildConfig.enableDemoSim)
                        FilledButton.tonalIcon(
                          key: const Key('btn_ble_sim_pair'),
                          onPressed: controller.connectSimulatedBle,
                          icon: const Icon(Icons.memory),
                          label: const Text('模拟 BLE 配对'),
                        ),
                    ],
                  ),
                if (!controller.isConnected &&
                    controller.discovered.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  ...controller.discovered.map(
                    (dev) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(dev.name),
                      subtitle: Text('${dev.deviceId} · RSSI ${dev.rssi} dBm'),
                      trailing: FilledButton(
                        onPressed: () => controller.connectDevice(dev),
                        child: const Text('配对'),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),

        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'GPS 定位与时钟同步 (Nikon 0x2006 / 0x2007)',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Text(
                  '当前坐标: ${controller.formattedDms} · 海拔 ${controller.altitudeMeters.toStringAsFixed(1)} m',
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 4),
                Text(
                  '上次写入: ${controller.lastPushTime?.toLocal().toString().substring(0, 19) ?? '尚未写入'}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: controller.isGpsSyncEnabled,
                  onChanged: controller.isConnected
                      ? controller.setGpsSyncEnabled
                      : null,
                  title: const Text('后台连续写入 GPS（位置变化每 5 秒同步）'),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const Key('btn_push_gps'),
                      onPressed:
                          controller.isConnected ? controller.pushGeoOnce : null,
                      icon: const Icon(Icons.my_location, size: 18),
                      label: const Text('立即写入 GPS'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('btn_sync_time'),
                      onPressed: controller.isConnected
                          ? controller.syncCameraClock
                          : null,
                      icon: const Icon(Icons.access_time, size: 18),
                      label: const Text('同步相机时间'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('btn_ble_wifi_wakeup'),
                      onPressed: controller.isConnected
                          ? controller.triggerWifiWakeup
                          : null,
                      icon: const Icon(Icons.wifi_tethering, size: 18),
                      label: const Text('尝试 Wi-Fi 唤醒'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),

        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'BLE GATT 报文十六进制诊断',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(text: controller.exportLogsText()),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已复制 GATT 诊断日志')),
                        );
                      },
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text('复制'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                _HexPreviewRow(
                  label: '0x2006 TIME (10B)',
                  hex: NikonBleCodec.formatHex(controller.latestTimePayload),
                ),
                const SizedBox(height: 6),
                _HexPreviewRow(
                  label: '0x2007 GEO  (26B)',
                  hex: NikonBleCodec.formatHex(controller.latestGeoPayload),
                ),
                const Divider(height: 20, color: ShutterDropColors.border),
                if (controller.logs.isEmpty)
                  const Text(
                    AppBuildConfig.enableDemoSim
                        ? '暂无 BLE 收发日志，请先进行真机扫描或点击“模拟 BLE 配对”。'
                        : '暂无 BLE 收发日志，请先扫描并配对相机蓝牙。',
                    style: TextStyle(
                      fontSize: 12,
                      color: ShutterDropColors.textSecondary,
                    ),
                  )
                else
                  ...controller.logs.take(12).map(
                        (log) => Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${log.direction} · ${log.characteristicUuid.split('-').first} · ${log.note}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                log.hexPayload,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 11,
                                  color: ShutterDropColors.cyan,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _HexPreviewRow extends StatelessWidget {
  const _HexPreviewRow({required this.label, required this.hex});

  final String label;
  final String hex;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: ShutterDropColors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: ShutterDropColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              color: ShutterDropColors.textSecondary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            hex,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 11,
              color: ShutterDropColors.gold,
            ),
          ),
        ],
      ),
    );
  }
}
