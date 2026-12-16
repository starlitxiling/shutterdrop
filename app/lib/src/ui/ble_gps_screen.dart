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
    final c = context.sdColors;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final statusColor = controller.isConnected
            ? c.success
            : controller.isScanning
                ? c.accent
                : c.textMuted;
        final hasLocation =
            controller.hasRealLocationFix || controller.isSimulated;
        final canSyncTimeAndGps =
            controller.isConnected && controller.supportsCompanionTimeAndGps;
        final showUnsupportedBrandNotice =
            controller.isConnected && !controller.supportsCompanionTimeAndGps;
        final lastError = controller.lastError;

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            if (lastError != null && lastError.trim().isNotEmpty)
              Container(
                key: const Key('banner_ble_error'),
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                decoration: BoxDecoration(
                  color: c.dangerSoft,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: c.danger.withValues(alpha: 0.25),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.error_outline_rounded,
                        size: 17,
                        color: c.danger,
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        lastError,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.45,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: statusColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            controller.isConnected
                                ? (controller.connectedDeviceName ?? '已配对相机')
                                : '蓝牙伴侣',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        if (controller.isConnected)
                          Text(
                            '已连接',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: c.success,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '低功耗保持配对，用于自动写入拍摄位置、同步相机时间与包内唤醒相机。',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.5,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 14),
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
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          FilledButton.icon(
                            key: const Key('btn_ble_scan'),
                            onPressed: controller.isScanning
                                ? controller.stopScan
                                : () => controller.startScan(),
                            icon: Icon(
                              controller.isScanning
                                  ? Icons.stop_rounded
                                  : Icons.bluetooth_searching_rounded,
                              size: 18,
                            ),
                            label: Text(
                              controller.isScanning ? '停止扫描' : '扫描相机蓝牙',
                            ),
                          ),
                          if (AppBuildConfig.enableDemoSim)
                            OutlinedButton.icon(
                              key: const Key('btn_ble_sim_pair'),
                              onPressed: controller.connectSimulatedBle,
                              icon: const Icon(Icons.memory_rounded, size: 17),
                              label: const Text('模拟 BLE 配对'),
                            ),
                        ],
                      ),
                    if (!controller.isConnected &&
                        controller.discovered.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      const Divider(),
                      ...controller.discovered.map(
                        (dev) => Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      dev.name,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${dev.deviceId} · ${dev.rssi} dBm',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: c.textSecondary,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              OutlinedButton(
                                onPressed: controller.isConnecting
                                    ? null
                                    : () => controller.connectDevice(dev),
                                child: Text(
                                  controller.connectingDeviceId == dev.deviceId
                                      ? '配对中…'
                                      : '配对',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '定位与时间同步',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: c.surfaceElevated,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.border),
                      ),
                      child: Column(
                        children: [
                          _MetricRow(
                            label: '当前坐标',
                            value: hasLocation
                                ? controller.formattedDms
                                : '等待获取真实 GPS 定位',
                          ),
                          const SizedBox(height: 6),
                          _MetricRow(
                            label: '海拔高度',
                            value: hasLocation
                                ? '${controller.altitudeMeters.toStringAsFixed(1)} m'
                                : '等待获取真实 GPS 定位',
                          ),
                          const SizedBox(height: 6),
                          _MetricRow(
                            label: '上次写入',
                            value: controller.lastPushTime
                                    ?.toLocal()
                                    .toString()
                                    .substring(0, 19) ??
                                '尚未写入',
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (showUnsupportedBrandNotice)
                      Container(
                        key: const Key('banner_ble_gps_unsupported_brand'),
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: c.surfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.border),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Icon(
                                Icons.info_outline_rounded,
                                size: 16,
                                color: c.textSecondary,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '当前已连 ${controller.connectedBrand.displayName} 相机暂不支持尼康 BLE 定位与时间同步，仍可使用下方 Wi-Fi 唤醒功能。',
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.45,
                                  color: c.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      value: controller.isGpsSyncEnabled,
                      onChanged: canSyncTimeAndGps
                          ? controller.setGpsSyncEnabled
                          : null,
                      title: Text(
                        '后台连续写入 GPS',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        showUnsupportedBrandNotice
                            ? '仅尼康机身支持 0x2006 / 0x2007 蓝牙位置与时间同步'
                            : controller.isWaitingForLocationFix
                                ? '正在获取 GPS 定位，定位成功后将自动写入相机（41B WGS-84）'
                                : '仅连蓝牙外出拍摄时自动写入位置与时间；Wi-Fi 传图期间蓝牙可能暂休',
                        style: TextStyle(
                          fontSize: 12,
                          color: controller.isWaitingForLocationFix &&
                                  !showUnsupportedBrandNotice
                              ? c.accent
                              : c.textSecondary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          key: const Key('btn_push_gps'),
                          onPressed: canSyncTimeAndGps
                              ? controller.pushGeoOnce
                              : null,
                          icon: const Icon(Icons.my_location_rounded, size: 17),
                          label: const Text('立即写入 GPS'),
                        ),
                        OutlinedButton.icon(
                          key: const Key('btn_sync_time'),
                          onPressed: canSyncTimeAndGps
                              ? controller.syncCameraClock
                              : null,
                          icon: const Icon(Icons.access_time_rounded, size: 17),
                          label: const Text('同步相机时间'),
                        ),
                        OutlinedButton.icon(
                          key: const Key('btn_ble_wifi_wakeup'),
                          onPressed: controller.isConnected
                              ? controller.triggerWifiWakeup
                              : null,
                          icon:
                              const Icon(Icons.wifi_tethering_rounded, size: 17),
                          label: const Text('尝试 Wi-Fi 唤醒'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              clipBehavior: Clip.antiAlias,
              child: Theme(
                data:
                    Theme.of(context).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  initiallyExpanded: false,
                  tilePadding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 4,
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                  title: Text(
                    '开发者报文诊断',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    controller.logs.isEmpty
                        ? '查看 BLE GATT 原始十六进制报文'
                        : '已记录 ${controller.logs.length} 条报文日志',
                    style: TextStyle(
                      fontSize: 12,
                      color: c.textSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  children: [
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () {
                          Clipboard.setData(
                            ClipboardData(text: controller.exportLogsText()),
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('已复制 GATT 诊断日志')),
                          );
                        },
                        icon: const Icon(Icons.copy_rounded, size: 15),
                        label: const Text('复制日志'),
                      ),
                    ),
                    const SizedBox(height: 4),
                    _HexPreviewRow(
                      label: '0x2006 TIME (10B)',
                      hex: NikonBleCodec.formatHex(controller.latestTimePayload),
                    ),
                    const SizedBox(height: 8),
                    _HexPreviewRow(
                      label: '0x2007 GEO  (41B)',
                      hex: NikonBleCodec.formatHex(controller.latestGeoPayload),
                    ),
                    const Divider(height: 20),
                    if (controller.logs.isEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          AppBuildConfig.enableDemoSim
                              ? '暂无 BLE 收发日志，请先扫描相机蓝牙或点击“模拟 BLE 配对”。'
                              : '暂无 BLE 收发日志，请先扫描并配对相机蓝牙。',
                          style: TextStyle(
                            fontSize: 12,
                            color: c.textSecondary,
                          ),
                        ),
                      )
                    else
                      ...controller.logs.take(12).map(
                            (log) => Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${log.direction} · ${log.characteristicUuid.split('-').first} · ${log.note}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      log.hexPayload,
                                      style: TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 11,
                                        color: c.cyan,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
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

class _MetricRow extends StatelessWidget {
  const _MetricRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            color: c.textSecondary,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: c.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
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
    final c = context.sdColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: c.textSecondary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            hex,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 11,
              color: c.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
