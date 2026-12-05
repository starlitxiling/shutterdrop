import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../config/app_build_config.dart';
import '../state/camera_session_controller.dart';
import '../theme/shutterdrop_theme.dart';

class TransfersScreen extends StatelessWidget {
  const TransfersScreen({super.key, required this.controller});

  final CameraSessionController controller;

  @override
  Widget build(BuildContext context) {
    final tasks = controller.tasks;
    final totalMb =
        (controller.totalTransferredBytes / (1024 * 1024)).toStringAsFixed(2);
    final isFtpMode =
        controller.connectionKind == CameraConnectionKind.ftpReceiver;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _StatColumn(
                          label: '当前速率',
                          value:
                              '${controller.currentSpeedMBps.toStringAsFixed(1)} MB/s',
                          highlight: controller.currentSpeedMBps > 0,
                        ),
                      ),
                      Container(
                        width: 1,
                        height: 30,
                        color: ShutterDropColors.border,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: _StatColumn(
                          label: '累计导入',
                          value: '$totalMb MB',
                        ),
                      ),
                      Container(
                        width: 1,
                        height: 30,
                        color: ShutterDropColors.border,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: _StatColumn(
                          label: '已完成',
                          value: '${controller.completedTransferCount} 项',
                        ),
                      ),
                    ],
                  ),
                  if (isFtpMode && AppBuildConfig.enableDemoSim) ...[
                    const SizedBox(height: 14),
                    OutlinedButton.icon(
                      key: const Key('btn_ftp_push_another'),
                      onPressed: () => controller.simulateFtpPush(
                        senderBrand: CameraBrand.sony,
                      ),
                      icon: const Icon(Icons.add_a_photo_outlined, size: 17),
                      label: const Text('触发一次相机 FTP 推图（索尼 α7R V）'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Row(
            children: [
              Text(
                '传输与接收队列 (${tasks.length})',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: ShutterDropColors.textPrimary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const Spacer(),
              if (tasks.isNotEmpty)
                TextButton(
                  onPressed: controller.clearCompletedTasks,
                  child: const Text('清理已完成'),
                ),
            ],
          ),
        ),
        Expanded(
          child: tasks.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: const BoxDecoration(
                            color: ShutterDropColors.surfaceElevated,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.swap_vert_rounded,
                            size: 22,
                            color: ShutterDropColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          '暂无传输任务',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: ShutterDropColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          '在“相册”中选择照片导入，或在连接页开启 FTP 自动传图。',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: ShutterDropColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  itemCount: tasks.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final t = tasks[index];
                    return _TransferTile(task: t, controller: controller);
                  },
                ),
        ),
      ],
    );
  }
}

class _StatColumn extends StatelessWidget {
  const _StatColumn({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  final String label;
  final String value;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 11.5,
            color: ShutterDropColors.textSecondary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
            color: highlight
                ? ShutterDropColors.accent
                : ShutterDropColors.textPrimary,
          ),
        ),
      ],
    );
  }
}

class _TransferTile extends StatelessWidget {
  const _TransferTile({required this.task, required this.controller});

  final TransferTaskItem task;
  final CameraSessionController controller;

  @override
  Widget build(BuildContext context) {
    final totalMb = (task.item.sizeBytes / (1024 * 1024)).toStringAsFixed(2);
    final mbps = (task.speedBytesPerSec / (1024 * 1024)).toStringAsFixed(1);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _statusDot(task.status),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    task.item.filename,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13.5,
                      color: ShutterDropColors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '$totalMb MB',
                  style: const TextStyle(
                    fontSize: 12,
                    color: ShutterDropColors.textSecondary,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 4),
                if (task.status == TransferStatus.downloading ||
                    task.status == TransferStatus.queued)
                  IconButton(
                    tooltip: '取消',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => controller.cancelTask(task),
                    icon: const Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: ShutterDropColors.textSecondary,
                    ),
                  )
                else if (task.status == TransferStatus.completed)
                  IconButton(
                    tooltip: '分享',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _handleShareCompletedTask(context),
                    icon: const Icon(
                      Icons.ios_share_rounded,
                      size: 18,
                      color: ShutterDropColors.ink,
                    ),
                  )
                else if (task.status == TransferStatus.failed ||
                    task.status == TransferStatus.cancelled)
                  TextButton(
                    onPressed: () => controller.retryTask(task),
                    child: const Text('重试'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: task.status == TransferStatus.completed
                    ? 1.0
                    : task.progress,
                backgroundColor: ShutterDropColors.surfaceElevated,
                color: switch (task.status) {
                  TransferStatus.failed => ShutterDropColors.danger,
                  TransferStatus.completed => ShutterDropColors.success,
                  TransferStatus.downloading => ShutterDropColors.ink,
                  TransferStatus.queued ||
                  TransferStatus.cancelled =>
                    ShutterDropColors.textMuted,
                },
                minHeight: 4,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              switch (task.status) {
                TransferStatus.queued => '排队等待中 · ${task.item.storageLabel}',
                TransferStatus.downloading =>
                  '传输中 · $mbps MB/s · ${(task.progress * 100).toStringAsFixed(0)}%',
                TransferStatus.completed =>
                  task.savedLocation ?? '已保存到 ShutterDrop',
                TransferStatus.failed => task.errorMessage ?? '传输失败',
                TransferStatus.cancelled => '已取消',
              },
              style: TextStyle(
                fontSize: 12,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: task.status == TransferStatus.failed
                    ? ShutterDropColors.danger
                    : ShutterDropColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleShareCompletedTask(BuildContext context) async {
    if (task.item.isRaw && task.localFilePath != null) {
      final preferOriginalRaw = await showModalBottomSheet<bool>(
        context: context,
        useSafeArea: true,
        showDragHandle: false,
        backgroundColor: ShutterDropColors.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (sheetContext) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: ShutterDropColors.borderStrong,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  '分享 ${task.item.filename}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: ShutterDropColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${CameraMediaItem.describeRawFormat(task.item.filename)} 原生 RAW · 选择发送格式',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                Material(
                  color: ShutterDropColors.canvas,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: const BorderSide(color: ShutterDropColors.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        key: const Key('btn_share_raw_original'),
                        leading: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: ShutterDropColors.accentSoft,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(
                            Icons.raw_on_rounded,
                            size: 20,
                            color: ShutterDropColors.accent,
                          ),
                        ),
                        title: Text(
                          '分享原格式 RAW (.${task.item.formatTag})',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: ShutterDropColors.textPrimary,
                          ),
                        ),
                        subtitle: const Text(
                          '无损原文件，直达 Lightroom / Capture One / 附近互传',
                          style: TextStyle(
                            fontSize: 12,
                            color: ShutterDropColors.textSecondary,
                          ),
                        ),
                        trailing: const Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: ShutterDropColors.textMuted,
                        ),
                        onTap: () => Navigator.of(sheetContext).pop(true),
                      ),
                      const Divider(height: 1, indent: 68),
                      ListTile(
                        key: const Key('btn_share_raw_preview'),
                        leading: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: ShutterDropColors.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(
                            Icons.photo_outlined,
                            size: 19,
                            color: ShutterDropColors.textPrimary,
                          ),
                        ),
                        title: const Text(
                          '分享高清预览图',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: ShutterDropColors.textPrimary,
                          ),
                        ),
                        subtitle: const Text(
                          '快速发送高清直出图，方便微信与社交平台直接查看',
                          style: TextStyle(
                            fontSize: 12,
                            color: ShutterDropColors.textSecondary,
                          ),
                        ),
                        trailing: const Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: ShutterDropColors.textMuted,
                        ),
                        onTap: () => Navigator.of(sheetContext).pop(false),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      );
      if (preferOriginalRaw == null) return;
      final msg = await controller.shareCompletedTask(
        task,
        preferOriginalRaw: preferOriginalRaw,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg)),
        );
      }
      return;
    }

    final msg = await controller.shareCompletedTask(task);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg)),
      );
    }
  }

  Widget _statusDot(TransferStatus status) {
    final color = switch (status) {
      TransferStatus.queued => ShutterDropColors.textMuted,
      TransferStatus.downloading => ShutterDropColors.accent,
      TransferStatus.completed => ShutterDropColors.success,
      TransferStatus.failed => ShutterDropColors.danger,
      TransferStatus.cancelled => ShutterDropColors.textMuted,
    };
    return Container(
      width: 6,
      height: 6,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
      ),
    );
  }
}
