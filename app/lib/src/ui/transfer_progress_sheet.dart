import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../state/camera_session_controller.dart';
import '../state/foreground_service_coordinator.dart';
import '../theme/shutterdrop_theme.dart';
import 'widgets/optical_craft_widgets.dart';

/// Unified Wildlight two-detent transfer sheet (Opus v0.5.1 §1.2).
/// Replaces the separate TransferProgressSheet and TransfersScreen with a single
/// compact-to-expanded DraggableScrollableSheet containing the live progress
/// header and grouped task sections (进行中 / 失败 / 已完成).
class TransferSheet extends StatefulWidget {
  const TransferSheet({
    super.key,
    required this.controller,
    this.onOpenQueue,
    required this.onGoDarkroom,
    this.onOpenItemPreview,
    this.scrollController,
    this.draggableController,
    this.initialExpanded = false,
  });

  final CameraSessionController controller;

  /// Legacy optional callback kept for source compatibility; the unified sheet
  /// expands in-place instead of launching a second sheet.
  final VoidCallback? onOpenQueue;
  final VoidCallback onGoDarkroom;
  final ValueChanged<CameraMediaItem>? onOpenItemPreview;
  final ScrollController? scrollController;
  final DraggableScrollableController? draggableController;
  final bool initialExpanded;

  static Future<void> show(
    BuildContext context, {
    required CameraSessionController controller,
    VoidCallback? onOpenQueue,
    required VoidCallback onGoDarkroom,
    ValueChanged<CameraMediaItem>? onOpenItemPreview,
    bool? startExpanded,
  }) {
    final expandInitially = startExpanded ?? !controller.transferBatch.isActive;
    final initialSize = expandInitially ? 0.86 : 0.46;
    final draggableController = DraggableScrollableController();

    return showModalBottomSheet<void>(
      context: context,
      isDismissible: true,
      enableDrag: true,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (_) => DraggableScrollableSheet(
        controller: draggableController,
        initialChildSize: initialSize,
        minChildSize: 0.36,
        maxChildSize: 0.90,
        snap: true,
        snapSizes: const [0.46, 0.90],
        expand: false,
        builder: (sheetCtx, scrollCtrl) => TransferSheet(
          controller: controller,
          onOpenQueue: onOpenQueue,
          onGoDarkroom: onGoDarkroom,
          onOpenItemPreview: onOpenItemPreview,
          scrollController: scrollCtrl,
          draggableController: draggableController,
          initialExpanded: expandInitially,
        ),
      ),
    ).whenComplete(draggableController.dispose);
  }

  static String middleEllipsis(String input, {int maxChars = 22}) {
    if (input.length <= maxChars) return input;
    final head = (maxChars * 0.58).floor().clamp(4, maxChars - 4);
    final tail = (maxChars - head - 1).clamp(3, maxChars - 5);
    return '${input.substring(0, head)}…${input.substring(input.length - tail)}';
  }

  @override
  State<TransferSheet> createState() => _TransferSheetState();
}

/// Source-compatible alias for tests referencing `TransferProgressSheet`.
typedef TransferProgressSheet = TransferSheet;

class _TransferSheetState extends State<TransferSheet> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initialExpanded;
    widget.draggableController?.addListener(_syncSnapState);
  }

  @override
  void didUpdateWidget(covariant TransferSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.draggableController != widget.draggableController) {
      oldWidget.draggableController?.removeListener(_syncSnapState);
      widget.draggableController?.addListener(_syncSnapState);
    }
  }

  @override
  void dispose() {
    widget.draggableController?.removeListener(_syncSnapState);
    super.dispose();
  }

  void _syncSnapState() {
    final dc = widget.draggableController;
    if (dc == null || !dc.isAttached) return;
    final isNowExpanded = dc.size >= 0.66;
    if (isNowExpanded != _expanded && mounted) {
      setState(() => _expanded = isNowExpanded);
    }
  }

  void _toggleExpanded() {
    final next = !_expanded;
    final dc = widget.draggableController;
    if (dc != null && dc.isAttached) {
      dc.animateTo(
        next ? 0.90 : 0.46,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
    setState(() => _expanded = next);
  }

  void _handleRetryFailed(BuildContext context) {
    if (!widget.controller.isConnected) {
      showWildlightSnackBar(context, '相机已断开，请先回到「相机」页重新连接后再重试');
      return;
    }
    widget.controller.retryFailedTransfers();
  }

  void _handleRetrySingle(BuildContext context, TransferTaskItem task) {
    if (!widget.controller.isConnected) {
      showWildlightSnackBar(context, '相机已断开，请先回到「相机」页重新连接后再重试');
      return;
    }
    widget.controller.retryTask(task);
  }

  Future<void> _confirmCancel(
    BuildContext context,
    TransferBatchSnapshot batch,
  ) async {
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
      widget.controller.cancelActiveTransfers();
      if (context.mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final c = context.sdColors;
        final batch = controller.transferBatch;
        final visibleTasks = controller.tasks
            .where((t) => t.status != TransferStatus.cancelled)
            .toList(growable: false);
        final cleanModel = formatCleanCameraModel(
          controller.cameraModel,
          controller.activeBrand,
        );

        final activeDownloading = visibleTasks
            .where(
              (t) =>
                  t.status == TransferStatus.downloading &&
                  !t.isPublishingToGallery,
            )
            .toList(growable: false);
        final activePublishing = visibleTasks
            .where(
              (t) =>
                  t.status == TransferStatus.downloading &&
                  t.isPublishingToGallery,
            )
            .toList(growable: false);
        final activeQueued = visibleTasks.reversed
            .where((t) => t.status == TransferStatus.queued)
            .toList(growable: false);
        final activeTasks = <TransferTaskItem>[
          ...activeDownloading,
          ...activePublishing,
          ...activeQueued,
        ];
        final failedTasks = visibleTasks
            .where((t) => t.status == TransferStatus.failed)
            .toList(growable: false);
        final completedTasks = visibleTasks
            .where((t) => t.status == TransferStatus.completed)
            .toList(growable: false);
        final showCompletedHeader =
            (batch.isCompleted && failedTasks.isEmpty) ||
            (activeTasks.isEmpty &&
                failedTasks.isEmpty &&
                completedTasks.isNotEmpty);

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
            child: ListView(
              controller: widget.scrollController,
              shrinkWrap: widget.scrollController == null,
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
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
                if (visibleTasks.isEmpty)
                  _buildEmptyHeader(c)
                else if (showCompletedHeader)
                  _buildCompletedHeader(
                    context,
                    c,
                    batch.isCompleted
                        ? batch
                        : _synthesizeCompletedSnapshot(completedTasks),
                  )
                else
                  _buildProgressOrFailureHeader(context, c, batch, cleanModel),

                if (visibleTasks.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  InkWell(
                    key: const Key('btn_transfer_expand_handle'),
                    onTap: _toggleExpanded,
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            _expanded
                                ? '收起列表 (${visibleTasks.length} 项)'
                                : '全部 ${visibleTasks.length} 项',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: c.textSecondary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            _expanded
                                ? Icons.keyboard_arrow_down_rounded
                                : Icons.keyboard_arrow_up_rounded,
                            size: 16,
                            color: c.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],

                if (_expanded && visibleTasks.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Divider(height: 1, color: c.border),
                  const SizedBox(height: 12),
                  if (activeTasks.isNotEmpty) ...[
                    _buildSectionHeader(
                      c,
                      title: '进行中 (${activeTasks.length})',
                    ),
                    const SizedBox(height: 8),
                    for (final task in activeTasks)
                      _buildTaskRow(context, c, task),
                    const SizedBox(height: 12),
                  ],
                  if (failedTasks.isNotEmpty) ...[
                    _buildSectionHeader(
                      c,
                      title: '失败 (${failedTasks.length})',
                      actionLabel: '全部重试',
                      actionColor: c.danger,
                      onAction: () => _handleRetryFailed(context),
                    ),
                    const SizedBox(height: 8),
                    for (final task in failedTasks)
                      _buildTaskRow(context, c, task),
                    const SizedBox(height: 12),
                  ],
                  if (completedTasks.isNotEmpty) ...[
                    _buildSectionHeader(
                      c,
                      title: '已完成 (${completedTasks.length})',
                      actionLabel: '清理',
                      actionColor: c.textSecondary,
                      onAction: controller.clearCompletedTasks,
                    ),
                    const SizedBox(height: 8),
                    for (final task in completedTasks)
                      _buildTaskRow(context, c, task),
                  ],
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildEmptyHeader(ShutterDropPalette c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: c.surfaceElevated,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.swap_vert_rounded,
              size: 22,
              color: c.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '暂无导入记录',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: c.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '在照片页挑选原片导入，进度与历史会在这里显示。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              color: c.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  TransferBatchSnapshot _synthesizeCompletedSnapshot(
    List<TransferTaskItem> completedTasks,
  ) {
    var totalBytes = 0;
    for (final t in completedTasks) {
      if (t.isFast2kStill && t.bytesReceived > 0) {
        totalBytes += t.bytesReceived;
      } else {
        totalBytes += t.item.sizeBytes > 0 ? t.item.sizeBytes : t.bytesReceived;
      }
    }
    return TransferBatchSnapshot(
      batchId: 0,
      totalCount: completedTasks.length,
      completedCount: completedTasks.length,
      failedCount: 0,
      activeCount: 0,
      currentIndex: completedTasks.length,
      currentTask: null,
      totalBytes: totalBytes,
      transferredBytes: totalBytes,
      overallProgress: 1.0,
      speedBytesPerSec: 0,
      etaSeconds: null,
      elapsed: Duration.zero,
      completedAt: null,
      failureSummary: null,
    );
  }

  Widget _buildCompletedHeader(
    BuildContext context,
    ShutterDropPalette c,
    TransferBatchSnapshot batch,
  ) {
    final summaryText = batch.elapsed > Duration.zero
        ? '共 ${formatTransferBytes(batch.totalBytes)} · 用时 ${formatTransferElapsedZh(batch.elapsed)}'
        : '共 ${formatTransferBytes(batch.totalBytes)}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 50,
            height: 50,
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
              size: 26,
              color: c.success,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          '${batch.completedCount} 张已存入相册',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w900,
            fontFamilyFallback: ShutterDropPalette.serifFontFallback,
            color: c.textPrimary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 5),
        Text(
          summaryText,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            fontFamily: 'monospace',
            color: c.textSecondary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            OutlinedButton(
              key: const Key('btn_transfer_done_close'),
              onPressed: () {
                if (Navigator.of(context).canPop()) {
                  Navigator.of(context).pop();
                }
              },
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
                  if (Navigator.of(context).canPop()) {
                    Navigator.of(context).pop();
                  }
                  widget.onGoDarkroom();
                },
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildProgressOrFailureHeader(
    BuildContext context,
    ShutterDropPalette c,
    TransferBatchSnapshot batch,
    String cleanModel,
  ) {
    final currentTask = batch.currentTask;
    final thumbBytes = currentTask != null
        ? widget.controller.cachedThumbnail(currentTask.item.id)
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
                    : '导入记录',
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
                            TransferSheet.middleEllipsis(
                              currentTask.item.filename,
                            ),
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
                          currentTask.isFast2kStill
                              ? (currentTask.bytesReceived > 0
                                  ? '2K · ${formatTransferBytes(currentTask.bytesReceived)}'
                                  : '极速 2K')
                              : formatTransferBytes(currentTask.item.sizeBytes),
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
        if (batch.isActive &&
            widget.controller.isConnectedWifi24Ghz &&
            batch.totalBytes >= 100 * 1024 * 1024) ...[
          const SizedBox(height: 8),
          Row(
            key: const Key('hint_transfer_wifi_24ghz'),
            children: [
              Icon(
                Icons.speed_rounded,
                size: 13,
                color: c.textMuted,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  '当前为 2.4G Wi-Fi 传输；大视频或大批量导入可靠近机身，或用 USB-C 数据线直连提速',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.3,
                    color: c.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ],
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
                onPressed: widget.controller.clearCompletedTasks,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(84, 44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                child: const Text('清理已完成'),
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
                  onPressed: () => _handleRetryFailed(context),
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
                    : () {
                        if (Navigator.of(context).canPop()) {
                          Navigator.of(context).pop();
                        }
                      },
                style: TextButton.styleFrom(
                  foregroundColor: c.danger,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  minimumSize: const Size(76, 44),
                ),
                child: const Text(
                  '取消全部',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: WildlightGradientButton(
                  key: const Key('btn_transfer_sheet_background'),
                  label: '后台传输',
                  height: 44,
                  borderRadius: 13,
                  tone: c.isDark
                      ? WildlightButtonTone.ember
                      : WildlightButtonTone.amber,
                  onPressed: () {
                    if (Navigator.of(context).canPop()) {
                      Navigator.of(context).pop();
                    }
                  },
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildSectionHeader(
    ShutterDropPalette c, {
    required String title,
    String? actionLabel,
    Color? actionColor,
    VoidCallback? onAction,
  }) {
    return Row(
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: c.textSecondary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const Spacer(),
        if (actionLabel != null && onAction != null)
          TextButton(
            onPressed: onAction,
            style: TextButton.styleFrom(
              foregroundColor: actionColor ?? c.accent,
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            child: Text(actionLabel),
          ),
      ],
    );
  }

  static String _friendlyShareError(Object error) {
    final raw = error.toString().trim();
    const badStatePrefix = 'Bad state: ';
    if (raw.startsWith(badStatePrefix)) {
      return raw.substring(badStatePrefix.length);
    }
    return raw.isEmpty ? '分享失败，请重试' : raw;
  }

  Future<void> _shareCompletedTask(
    BuildContext context,
    TransferTaskItem task,
  ) async {
    try {
      if (!task.item.isRaw || task.isFast2kStill) {
        await widget.controller.shareCompletedTask(task);
        return;
      }
      final choice = await showModalBottomSheet<bool>(
        context: context,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (sheetCtx) {
          final sc = sheetCtx.sdColors;
          return EditorialModalSheetScaffold(
            child: Padding(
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
                        color: sc.borderStrong,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '分享 ${task.item.filename}',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      fontFamilyFallback: ShutterDropPalette.serifFontFallback,
                      color: sc.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TactileSurfaceCard(
                    radius: 16,
                    child: Column(
                      children: [
                        ListTile(
                          key: const Key('btn_share_raw_original'),
                          leading:
                              Icon(Icons.raw_on_rounded, color: sc.accent),
                          title: Text('分享原格式 RAW (.${task.item.formatTag})'),
                          subtitle: const Text('保留完整原始传感器数据'),
                          onTap: () => Navigator.of(sheetCtx).pop(true),
                        ),
                        Divider(height: 1, indent: 56, color: sc.border),
                        ListTile(
                          key: const Key('btn_share_raw_preview'),
                          leading:
                              Icon(Icons.image_outlined, color: sc.accent),
                          title: const Text('分享高清预览 JPEG'),
                          subtitle: const Text('适合直接发给朋友或社交平台'),
                          onTap: () => Navigator.of(sheetCtx).pop(false),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
      if (choice != null) {
        await widget.controller.shareCompletedTask(
          task,
          preferOriginalRaw: choice,
        );
      }
    } catch (e) {
      if (context.mounted) {
        showWildlightSnackBar(
          context,
          _friendlyShareError(e),
          isError: true,
        );
      }
    }
  }

  Widget _buildTaskRow(
    BuildContext context,
    ShutterDropPalette c,
    TransferTaskItem task,
  ) {
    final thumb = widget.controller.cachedThumbnail(task.item.id);
    final isActive = task.status == TransferStatus.downloading ||
        task.status == TransferStatus.queued;
    final isFailed = task.status == TransferStatus.failed;
    final isCompleted = task.status == TransferStatus.completed;
    final sizeText = task.isFast2kStill
        ? (task.bytesReceived > 0
            ? '2K · ${formatTransferBytes(task.bytesReceived)}'
            : '极速 2K')
        : formatTransferBytes(task.item.sizeBytes);
    final pct = (task.progress * 100).round().clamp(0, 100);

    Widget rowContent = InkWell(
      onTap: isCompleted && widget.onOpenItemPreview != null
          ? () {
              if (Navigator.of(context).canPop()) {
                Navigator.of(context).pop();
              }
              widget.onOpenItemPreview!(task.item);
            }
          : null,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: c.surfaceElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isFailed ? c.danger.withValues(alpha: 0.30) : c.border,
          ),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                width: 40,
                height: 40,
                color: c.surfaceSunken,
                child: thumb != null
                    ? Image.memory(
                        thumb,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                      )
                    : Icon(
                        Icons.photo_outlined,
                        size: 18,
                        color: c.textMuted,
                      ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          TransferSheet.middleEllipsis(
                            task.item.filename,
                            maxChars: 20,
                          ),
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
                      const SizedBox(width: 6),
                      Text(
                        isActive ? '$pct%' : sizeText,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontFamily: 'monospace',
                          color: isFailed
                              ? c.danger
                              : (isCompleted ? c.success : c.textSecondary),
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  if (isActive)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: task.progress.clamp(0.0, 1.0),
                        minHeight: 3,
                        backgroundColor: c.surfaceSunken,
                        valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                      ),
                    )
                  else
                    Text(
                      isFailed
                          ? (task.resumableBytes > 0
                              ? '${task.errorMessage ?? '导入失败'} · 已保留 ${formatTransferBytes(task.resumableBytes)} 可断点续传'
                              : (task.errorMessage ?? '导入失败'))
                          : (task.savedLocation != null &&
                                  task.savedLocation!.isNotEmpty
                              ? '${task.savedLocation}${task.resumedFromPartial ? ' · 已续传' : ''} · 轻点预览'
                              : '已存入相册 · 轻点预览'),
                      maxLines: isFailed ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: isFailed ? c.danger : c.textMuted,
                      ),
                    ),
                ],
              ),
            ),
            if (isFailed)
              IconButton(
                tooltip: '重试',
                visualDensity: VisualDensity.compact,
                onPressed: () => _handleRetrySingle(context, task),
                icon: Icon(Icons.refresh_rounded, size: 18, color: c.accent),
              )
            else if (isActive)
              IconButton(
                tooltip: '取消',
                visualDensity: VisualDensity.compact,
                onPressed: () => widget.controller.cancelTask(task),
                icon: Icon(
                  Icons.close_rounded,
                  size: 17,
                  color: c.textSecondary,
                ),
              )
            else if (isCompleted)
              IconButton(
                tooltip: '分享',
                visualDensity: VisualDensity.compact,
                onPressed: () => _shareCompletedTask(context, task),
                icon: Icon(
                  Icons.ios_share_rounded,
                  size: 17,
                  color: c.textSecondary,
                ),
              ),
          ],
        ),
      ),
    );

    if (isActive) {
      rowContent = Dismissible(
        key: ValueKey<String>('transfer_task_${task.item.id}'),
        direction: DismissDirection.endToStart,
        background: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.only(right: 16),
          alignment: Alignment.centerRight,
          decoration: BoxDecoration(
            color: c.danger,
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Text(
            '取消',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ),
        onDismissed: (_) => widget.controller.cancelTask(task),
        child: rowContent,
      );
    }

    return rowContent;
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
