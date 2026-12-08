import 'package:flutter/material.dart';

import '../state/camera_session_controller.dart';
import '../state/foreground_service_coordinator.dart';
import '../theme/shutterdrop_theme.dart';
import 'widgets/optical_craft_widgets.dart';

/// Compact Wildlight foreground progress BottomSheet shown when importing
/// originals. Dismissing (tap outside / swipe down) minimizes to the global
/// Activity Pill and keeps background transfer alive.
class TransferProgressSheet extends StatelessWidget {
  const TransferProgressSheet({
    super.key,
    required this.controller,
    required this.onOpenQueue,
    required this.onGoDarkroom,
  });

  final CameraSessionController controller;
  final VoidCallback onOpenQueue;
  final VoidCallback onGoDarkroom;

  static Future<void> show(
    BuildContext context, {
    required CameraSessionController controller,
    required VoidCallback onOpenQueue,
    required VoidCallback onGoDarkroom,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isDismissible: true,
      enableDrag: true,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (_) => TransferProgressSheet(
        controller: controller,
        onOpenQueue: onOpenQueue,
        onGoDarkroom: onGoDarkroom,
      ),
    );
  }

  static String middleEllipsis(String input, {int maxChars = 22}) {
    if (input.length <= maxChars) return input;
    final head = (maxChars * 0.58).floor().clamp(4, maxChars - 4);
    final tail = (maxChars - head - 1).clamp(3, maxChars - 5);
    return '${input.substring(0, head)}…${input.substring(input.length - tail)}';
  }

  Future<void> _confirmCancel(
    BuildContext context,
    TransferBatchSnapshot batch,
  ) async {
    final c = context.sdColors;
    final shouldStop = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final dc = dialogContext.sdColors;
        return AlertDialog(
          backgroundColor: dc.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: dc.border),
          ),
          title: Text(
            '停止导入剩余 ${batch.remainingCount} 张？',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              fontFamilyFallback: ShutterDropPalette.serifFontFallback,
              color: dc.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          content: Text(
            '已导入的 ${batch.completedCount} 张会保留在相册。',
            style: TextStyle(
              fontSize: 13.5,
              height: 1.5,
              color: dc.textSecondary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          actions: [
            TextButton(
              key: const Key('btn_confirm_stop_transfer'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: TextButton.styleFrom(foregroundColor: dc.danger),
              child: const Text(
                '停止',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            WildlightGradientButton(
              key: const Key('btn_continue_transfer'),
              label: '继续导入',
              height: 40,
              borderRadius: 11,
              tone: dc.isDark
                  ? WildlightButtonTone.ember
                  : WildlightButtonTone.moss,
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
          ],
        );
      },
    );
    if (shouldStop == true) {
      controller.cancelActiveTransfers();
      if (context.mounted) {
        Navigator.of(context).pop();
      }
    }
    // Keep reference to c so analyzer never flags unused in future edits.
    assert(c.surface == c.surface);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final c = context.sdColors;
        final batch = controller.transferBatch;
        final cleanModel = formatCleanCameraModel(
          controller.cameraModel,
          controller.activeBrand,
        );

        return Container(
          key: const Key('sheet_transfer_progress'),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(
                color: c.isDark
                    ? ShutterDropPalette.ember.withValues(alpha: 0.25)
                    : c.border,
                width: 1,
              ),
            ),
            boxShadow: [
              BoxShadow(
                color: c.shadowColor,
                blurRadius: 24,
                offset: const Offset(0, -6),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: c.borderStrong,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (batch.isCompleted)
                    _buildCompletedBody(context, c, batch)
                  else
                    _buildProgressOrFailureBody(context, c, batch, cleanModel),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildCompletedBody(
    BuildContext context,
    ShutterDropPalette c,
    TransferBatchSnapshot batch,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: c.successSoft,
              shape: BoxShape.circle,
              border: Border.all(
                color: c.success.withValues(alpha: 0.30),
                width: 1,
              ),
            ),
            child: Icon(
              Icons.check_rounded,
              size: 28,
              color: c.success,
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '${batch.completedCount} 张已存入相册',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w900,
            fontFamilyFallback: ShutterDropPalette.serifFontFallback,
            color: c.textPrimary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '共 ${formatTransferBytes(batch.totalBytes)} · 用时 ${formatTransferElapsedZh(batch.elapsed)}',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            fontFamily: 'monospace',
            color: c.textSecondary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            OutlinedButton(
              key: const Key('btn_transfer_done_close'),
              onPressed: () => Navigator.of(context).pop(),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(88, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(13),
                ),
              ),
              child: const Text('完成'),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: WildlightGradientButton(
                key: const Key('btn_transfer_go_darkroom'),
                label: '去暗房调色',
                icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                height: 44,
                borderRadius: 13,
                tone: c.isDark
                    ? WildlightButtonTone.ember
                    : WildlightButtonTone.moss,
                onPressed: () {
                  Navigator.of(context).pop();
                  onGoDarkroom();
                },
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildProgressOrFailureBody(
    BuildContext context,
    ShutterDropPalette c,
    TransferBatchSnapshot batch,
    String cleanModel,
  ) {
    final currentTask = batch.currentTask;
    final thumbBytes = currentTask != null
        ? controller.cachedThumbnail(currentTask.item.id)
        : null;
    final speedMbps = batch.speedBytesPerSec / (1024 * 1024);
    final speedLabel = speedMbps > 0.05
        ? '${speedMbps.toStringAsFixed(1)} MB/s'
        : (batch.isActive ? '准备中' : '已暂停');
    final telemetryLine =
        '$speedLabel · ${formatTransferEtaZh(batch.etaSeconds)} · ${formatTransferBytes(batch.transferredBytes)} / ${formatTransferBytes(batch.totalBytes)}';
    final displayIndex = batch.totalCount > 0 ? batch.currentIndex : 0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'IMPORTING · ${cleanModel.toUpperCase()}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            fontFamily: 'monospace',
            letterSpacing: 1.5,
            color: c.accent,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                batch.totalCount > 0
                    ? '第 $displayIndex / ${batch.totalCount} 张'
                    : '暂无进行中任务',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  fontFamilyFallback: ShutterDropPalette.serifFontFallback,
                  color: c.textPrimary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Text(
              '${batch.progressPercent}%',
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w800,
                fontFamily: 'monospace',
                color: c.textPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        if (currentTask != null) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: 56,
                  height: 56,
                  color: c.surfaceElevated,
                  child: thumbBytes != null
                      ? Image.memory(
                          thumbBytes,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                        )
                      : Icon(
                          Icons.photo_camera_outlined,
                          size: 22,
                          color: c.textMuted,
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            middleEllipsis(currentTask.item.filename),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              fontFamily: 'monospace',
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          formatTransferBytes(currentTask.item.sizeBytes),
                          style: TextStyle(
                            fontSize: 12,
                            fontFamily: 'monospace',
                            color: c.textSecondary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: currentTask.progress.clamp(0.0, 1.0),
                        minHeight: 3,
                        backgroundColor: c.surfaceSunken,
                        valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        _WildlightTotalProgressBar(
          progress: batch.overallProgress,
          isDark: c.isDark,
          trackColor: c.surfaceSunken,
        ),
        const SizedBox(height: 8),
        Text(
          telemetryLine,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11,
            fontFamily: 'monospace',
            color: c.textSecondary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        if (batch.hasPartialFailure) ...[
          const SizedBox(height: 12),
          Container(
            key: const Key('banner_transfer_partial_failure'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: c.dangerSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.danger.withValues(alpha: 0.25)),
            ),
            child: Row(
              children: [
                Icon(Icons.wifi_off_rounded, size: 15, color: c.danger),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${batch.failedCount} 张失败 · ${batch.failureSummary ?? '相机 Wi-Fi 断开'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: c.danger,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ] else if (batch.isActive) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.cell_tower_rounded, size: 13, color: c.textMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '切回桌面不中断传输 · 相机占用 Wi-Fi，上网将自动走移动数据',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: c.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 18),
        if (batch.hasPartialFailure)
          Row(
            children: [
              OutlinedButton(
                key: const Key('btn_transfer_sheet_queue'),
                onPressed: () {
                  Navigator.of(context).pop();
                  onOpenQueue();
                },
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(96, 44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                child: const Text('查看队列'),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: WildlightGradientButton(
                  key: const Key('btn_transfer_retry_failed'),
                  label: '重试失败项',
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  height: 44,
                  borderRadius: 13,
                  tone: c.isDark
                      ? WildlightButtonTone.ember
                      : WildlightButtonTone.amber,
                  onPressed: controller.retryFailedTransfers,
                ),
              ),
            ],
          )
        else
          Row(
            children: [
              TextButton(
                key: const Key('btn_transfer_sheet_cancel'),
                onPressed: batch.isActive
                    ? () => _confirmCancel(context, batch)
                    : () => Navigator.of(context).pop(),
                style: TextButton.styleFrom(
                  foregroundColor: c.danger,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(52, 44),
                ),
                child: const Text(
                  '取消',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 6),
              OutlinedButton(
                key: const Key('btn_transfer_sheet_queue'),
                onPressed: () {
                  Navigator.of(context).pop();
                  onOpenQueue();
                },
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  minimumSize: const Size(86, 44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                child: const Text(
                  '查看队列',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: WildlightGradientButton(
                  key: const Key('btn_transfer_sheet_background'),
                  label: '后台传输',
                  height: 44,
                  borderRadius: 13,
                  tone: c.isDark
                      ? WildlightButtonTone.ember
                      : WildlightButtonTone.amber,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class _WildlightTotalProgressBar extends StatelessWidget {
  const _WildlightTotalProgressBar({
    required this.progress,
    required this.isDark,
    required this.trackColor,
  });

  final double progress;
  final bool isDark;
  final Color trackColor;

  @override
  Widget build(BuildContext context) {
    final clamped = progress.clamp(0.0, 1.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final fillWidth = (constraints.maxWidth * clamped).clamp(
          clamped > 0 ? 8.0 : 0.0,
          constraints.maxWidth,
        );
        return Container(
          height: 6,
          decoration: BoxDecoration(
            color: trackColor,
            borderRadius: BorderRadius.circular(999),
          ),
          alignment: Alignment.centerLeft,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            width: fillWidth,
            height: 6,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              gradient: LinearGradient(
                colors: isDark
                    ? const [
                        Color(0xFF8A2D0C),
                        ShutterDropPalette.ember,
                        Color(0xFFFFB36B),
                      ]
                    : const [
                        ShutterDropPalette.amber,
                        ShutterDropPalette.honey,
                      ],
              ),
              boxShadow: isDark && fillWidth > 0
                  ? [
                      BoxShadow(
                        color: ShutterDropPalette.ember.withValues(alpha: 0.40),
                        blurRadius: 12,
                      ),
                    ]
                  : null,
            ),
          ),
        );
      },
    );
  }
}
