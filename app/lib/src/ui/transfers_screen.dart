import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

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
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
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
                          highlight: true,
                        ),
                      ),
                      Expanded(
                        child: _StatColumn(
                          label: '累计导入',
                          value: '$totalMb MB',
                        ),
                      ),
                      Expanded(
                        child: _StatColumn(
                          label: '已完成',
                          value: '${controller.completedTransferCount} 项',
                        ),
                      ),
                    ],
                  ),
                  if (isFtpMode) ...[
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      key: const Key('btn_ftp_push_another'),
                      onPressed: () => controller.simulateFtpPush(
                        senderBrand: CameraBrand.sony,
                      ),
                      icon: const Icon(Icons.add_a_photo_outlined, size: 18),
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
                style: const TextStyle(fontWeight: FontWeight.w700),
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
              ? const Center(
                  child: Text(
                    '暂无传输任务，请在“相册”中点击预览或批量导入，或开启 FTP 接收端。',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: ShutterDropColors.textSecondary),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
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
            fontSize: 11,
            color: ShutterDropColors.textSecondary,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: highlight
                ? ShutterDropColors.cyan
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
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _statusIcon(task.status),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${task.item.filename} ($totalMb MB)',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                ),
                if (task.status == TransferStatus.downloading ||
                    task.status == TransferStatus.queued)
                  IconButton(
                    tooltip: '取消',
                    onPressed: () => controller.cancelTask(task),
                    icon: const Icon(Icons.close, size: 18),
                  )
                else if (task.status == TransferStatus.completed)
                  IconButton(
                    tooltip: '一键分享',
                    onPressed: () async {
                      final msg = await controller.shareCompletedTask(task);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(msg)),
                        );
                      }
                    },
                    icon: const Icon(
                      Icons.ios_share,
                      size: 18,
                      color: ShutterDropColors.accent,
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
            LinearProgressIndicator(
              value: task.status == TransferStatus.completed
                  ? 1.0
                  : task.progress,
              backgroundColor: ShutterDropColors.surfaceElevated,
              color: task.status == TransferStatus.failed
                  ? ShutterDropColors.danger
                  : task.status == TransferStatus.completed
                      ? ShutterDropColors.success
                      : ShutterDropColors.cyan,
              minHeight: 6,
              borderRadius: BorderRadius.circular(999),
            ),
            const SizedBox(height: 6),
            Text(
              switch (task.status) {
                TransferStatus.queued => '排队等待中 · ${task.item.storageLabel}',
                TransferStatus.downloading =>
                  '极速流式传输中 · $mbps MB/s · ${(task.progress * 100).toStringAsFixed(0)}%',
                TransferStatus.completed =>
                  task.savedLocation ?? '已保存到 ShutterDrop',
                TransferStatus.failed => task.errorMessage ?? '传输失败',
                TransferStatus.cancelled => '已取消',
              },
              style: const TextStyle(
                fontSize: 11,
                color: ShutterDropColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusIcon(TransferStatus status) {
    return switch (status) {
      TransferStatus.queued => const Icon(
          Icons.schedule,
          size: 18,
          color: ShutterDropColors.textSecondary,
        ),
      TransferStatus.downloading => const Icon(
          Icons.downloading,
          size: 18,
          color: ShutterDropColors.cyan,
        ),
      TransferStatus.completed => const Icon(
          Icons.check_circle,
          size: 18,
          color: ShutterDropColors.success,
        ),
      TransferStatus.failed => const Icon(
          Icons.error,
          size: 18,
          color: ShutterDropColors.danger,
        ),
      TransferStatus.cancelled => const Icon(
          Icons.cancel_outlined,
          size: 18,
          color: ShutterDropColors.textSecondary,
        ),
    };
  }
}
