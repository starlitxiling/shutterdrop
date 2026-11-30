import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nikon_ptp/nikon_ptp.dart';

import '../state/ble_gps_controller.dart';
import '../theme/zbridge_theme.dart';

class BleGpsScreen extends StatelessWidget {
  const BleGpsScreen({super.key, required this.controller});
  final BleGpsController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final timeHex = NikonBleCodec.formatHex(controller.latestTimePayload);
        final geoHex = NikonBleCodec.formatHex(controller.latestGeoPayload);

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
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
                              ? Icons.bluetooth_connected_rounded
                              : Icons.bluetooth_searching_rounded,
                          color: controller.isConnected
                              ? ZBridgeColors.cyan
                              : ZBridgeColors.textSecondary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            controller.connectedDeviceName ?? 'Nikon Z5 BLE 后台服务',
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (controller.isConnected)
                          FilledButton.tonalIcon(
                            key: const ValueKey('btn_ble_disconnect'),
                            onPressed: controller.disconnect,
                            icon: const Icon(Icons.link_off_rounded, size: 18),
                            label: const Text('断开'),
                          ),
                      ],
                    ),
                    if (controller.isConnected) ...[
                      const SizedBox(height: 6),
                      const Text(
                        'BLE 已连接，可同步相机时间、写入 GPS 或断开当前配对。',
                        style: TextStyle(
                          fontSize: 12,
                          color: ZBridgeColors.textSecondary,
                        ),
                      ),
                    ] else ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: controller.isScanning
                                ? controller.stopScan
                                : controller.startScan,
                            icon: Icon(
                              controller.isScanning
                                  ? Icons.stop_rounded
                                  : Icons.search_rounded,
                            ),
                            label: Text(
                              controller.isScanning ? '停止扫描' : '扫描 Z5 蓝牙',
                            ),
                          ),
                          FilledButton.icon(
                            key: const ValueKey('btn_sim_ble'),
                            onPressed: controller.connectSimulatedZ5Ble,
                            style: FilledButton.styleFrom(
                              backgroundColor: ZBridgeColors.accent,
                              foregroundColor: const Color(0xFF141108),
                            ),
                            icon: const Icon(Icons.memory_rounded, size: 18),
                            label: const Text('模拟 Z5 BLE 配对'),
                          ),
                        ],
                      ),
                      if (controller.discovered.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        ...controller.discovered.map(
                          (d) => ListTile(
                            dense: true,
                            title: Text(d.name),
                            subtitle: Text('${d.deviceId} · RSSI ${d.rssi}'),
                            trailing: FilledButton(
                              onPressed: () => controller.connectDevice(d),
                              child: const Text('配对'),
                            ),
                          ),
                        ),
                      ],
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
                      'GPS 定位注入 & 时钟同步',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '坐标 (Nikon DMS): ${controller.formattedDms}',
                      style: const TextStyle(
                        fontSize: 13,
                        color: ZBridgeColors.cyan,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 10),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        '持续写入 GPS 位置 (GATT 0x2007)',
                        style: TextStyle(fontSize: 13),
                      ),
                      value: controller.isGpsSyncEnabled,
                      onChanged: controller.isConnected
                          ? controller.setGpsSyncEnabled
                          : null,
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          key: const ValueKey('btn_sync_time'),
                          onPressed: controller.isConnected
                              ? controller.syncCameraClock
                              : null,
                          icon: const Icon(Icons.schedule_rounded, size: 18),
                          label: const Text('同步相机时间 (0x2006)'),
                        ),
                        FilledButton.tonalIcon(
                          key: const ValueKey('btn_push_gps'),
                          onPressed: controller.isConnected
                              ? controller.pushGeoOnce
                              : null,
                          icon: const Icon(Icons.my_location_rounded, size: 18),
                          label: const Text('立即写入 GPS'),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('btn_wifi_wakeup'),
                          onPressed: controller.isConnected
                              ? controller.triggerWifiWakeup
                              : null,
                          icon: const Icon(Icons.wifi_tethering_rounded, size: 18),
                          label: const Text('实验性 Wi-Fi 唤醒探测'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _HexPreviewBox(title: '0x2006 TIME 报文预览', hex: timeHex),
                    const SizedBox(height: 8),
                    _HexPreviewBox(title: '0x2007 GEO 报文预览', hex: geoHex),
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
                            'BLE GATT 诊断日志',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: controller.logs.isEmpty
                              ? null
                              : () async {
                                  await Clipboard.setData(
                                    ClipboardData(
                                      text: controller.exportLogsText(),
                                    ),
                                  );
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text('已复制 GATT 诊断日志'),
                                      ),
                                    );
                                  }
                                },
                          icon: const Icon(Icons.copy_rounded, size: 16),
                          label: const Text('复制'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (controller.logs.isEmpty)
                      const Text(
                        '暂无报文记录，配对或模拟连接后将在此记录十六进制 TX/RX 帧。',
                        style: TextStyle(
                          fontSize: 12,
                          color: ZBridgeColors.textSecondary,
                        ),
                      )
                    else
                      ...controller.logs.take(15).map(
                            (l) => Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: ZBridgeColors.surfaceElevated,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${l.direction} · ${l.characteristicUuid.substring(4, 8)} · ${l.note}',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: ZBridgeColors.accent,
                                      ),
                                    ),
                                    if (l.payload.isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Text(
                                        l.hexPayload,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontFamily: 'monospace',
                                          color: ZBridgeColors.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _HexPreviewBox extends StatelessWidget {
  const _HexPreviewBox({required this.title, required this.hex});
  final String title;
  final String hex;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: ZBridgeColors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: ZBridgeColors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            hex,
            style: const TextStyle(
              fontSize: 11,
              fontFamily: 'monospace',
              color: ZBridgeColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}
