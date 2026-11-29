import 'package:flutter/material.dart';

import '../state/camera_session_controller.dart';
import '../theme/zbridge_theme.dart';

class TransfersScreen extends StatelessWidget {
  const TransfersScreen({super.key, required this.controller});
  final CameraSessionController controller;

  @override
  Widget build(BuildContext context) {
    final tasks = controller.tasks;
    final totalMb = controller.totalTransferredBytes / (1024 * 1024);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  _MetricTile(
                    label: '实时吞吐',
                    value: '${controller.currentSpeedMBps.toStringAsFixed(1)} MB/s',
                    color: ZBridgeColors.cyan,
                  ),
                  _MetricTile(
                    label: '已完成',
                    value: '${controller.completedTransferCount} 项',
                    color: ZBridgeColors.success,
                  ),
                  _MetricTile(
                    label: '累计导入',
                    value: '${totalMb.toStringAsFixed(1)} MB',
                    color: ZBridgeColors.accent,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (tasks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Text(
                  '传输队列 (${tasks.length})',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
                const Spacer(),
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
                    '暂无传输任务，可在“相册”中选片极速导入',
                    style: TextStyle(color: ZBridgeColors.textSecondary),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                  itemCount: tasks.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, idx) {
                    final task = tasks[idx];
                    return _TransferTaskCard(
                      task: task,
                      onCancel: () => controller.cancelTask(task),
                      onRetry: () => controller.retryTask(task),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 11, color: ZBridgeColors.textSecondary),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _TransferTaskCard extends StatelessWidget {
  const _TransferTaskCard({
    required this.task,
    required this.onCancel,
    required this.onRetry,
  });

  final TransferTaskItem task;
  final VoidCallback onCancel;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final sizeMb = (task.item.sizeBytes / (1024 * 1024)).toStringAsFixed(2);
    final statusLabel = switch (task.status) {
      TransferStatus.queued => '等待中',
      TransferStatus.downloading =>
        '传输中 · ${(task.speedBytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s',
      TransferStatus.completed => task.savedLocation ?? '已导入',
      TransferStatus.failed => task.errorMessage ?? '传输失败',
      TransferStatus.cancelled => '已取消',
    };

    final statusColor = switch (task.status) {
      TransferStatus.completed => ZBridgeColors.success,
      TransferStatus.failed => ZBridgeColors.danger,
      TransferStatus.downloading => ZBridgeColors.cyan,
      _ => ZBridgeColors.textSecondary,
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${task.item.filename} ($sizeMb MB)',
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                ),
                if (task.status == TransferStatus.queued ||
                    task.status == TransferStatus.downloading)
                  IconButton(
                    tooltip: '取消',
                    onPressed: onCancel,
                    icon: const Icon(Icons.close_rounded, size: 18),
                  )
                else if (task.status == TransferStatus.failed ||
                    task.status == TransferStatus.cancelled)
                  IconButton(
                    tooltip: '重试',
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: task.status == TransferStatus.completed ? 1.0 : task.progress,
              backgroundColor: ZBridgeColors.surfaceElevated,
              color: statusColor,
              minHeight: 6,
              borderRadius: BorderRadius.circular(999),
            ),
            const SizedBox(height: 6),
            Text(
              statusLabel,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: statusColor),
            ),
          ],
        ),
      ),
    );
  }
}
