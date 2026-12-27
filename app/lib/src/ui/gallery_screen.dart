import 'dart:async';
import 'dart:math' as math;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/gestures.dart' show HitTestResult;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderMetaData;
import 'package:flutter/services.dart';

import '../share/exif_watermark_renderer.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'batch_grade_export_sheet.dart';
import 'fullscreen_photo_viewer.dart';
import 'widgets/optical_craft_widgets.dart';

/// Groups gallery items into contiguous capture-day sections while preserving
/// their exact display order and tracking each group's starting flat index for
/// O(1) cross-Sliver drag-to-select.
class GalleryDayGroup {
  const GalleryDayGroup({
    required this.dayKey,
    required this.label,
    required this.items,
    required this.startFlatIndex,
  });

  final String dayKey;
  final String label;
  final List<CameraMediaItem> items;
  final int startFlatIndex;
}

List<GalleryDayGroup> groupMediaByCaptureDay(
  List<CameraMediaItem> items, {
  DateTime? now,
}) {
  if (items.isEmpty) return const [];
  final refNow = (now ?? DateTime.now()).toLocal();
  final today = DateTime(refNow.year, refNow.month, refNow.day);
  final yesterday = today.subtract(const Duration(days: 1));

  final groups = <GalleryDayGroup>[];
  String? currentKey;
  String currentLabel = '';
  var currentStart = 0;
  var bucket = <CameraMediaItem>[];

  void flush() {
    final key = currentKey;
    if (bucket.isEmpty || key == null) return;
    groups.add(
      GalleryDayGroup(
        dayKey: key,
        label: currentLabel,
        items: List<CameraMediaItem>.unmodifiable(bucket),
        startFlatIndex: currentStart,
      ),
    );
    bucket = <CameraMediaItem>[];
  }

  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    final key = CameraSessionController.captureDayKeyOf(item);
    final dt = (item.captureDate ?? item.exif?.dateTaken)?.toLocal();
    final String label;
    if (dt == null) {
      label = '未知日期';
    } else {
      final d = DateTime(dt.year, dt.month, dt.day);
      if (d == today) {
        label = '今天 · ${d.month}月${d.day}日';
      } else if (d == yesterday) {
        label = '昨天 · ${d.month}月${d.day}日';
      } else if (d.year == today.year) {
        label = '${d.month}月${d.day}日';
      } else {
        label = '${d.year}年${d.month}月${d.day}日';
      }
    }

    if (currentKey != key) {
      flush();
      currentKey = key;
      currentLabel = label;
      currentStart = i;
    }
    bucket.add(item);
  }
  flush();
  return groups;
}

class _GalleryTileHitMeta {
  const _GalleryTileHitMeta(this.flatIndex);

  final int flatIndex;
}

class GalleryScreen extends StatefulWidget {
  const GalleryScreen({
    super.key,
    required this.controller,
    required this.filterController,
    required this.onGoConnect,
    required this.onGoTransfers,
    this.onGoConnectAndConnect,
    this.onStartedTransfer,
    this.onOpenGuestDrop,
    this.onOpenGuestDropWithWatermark,
    this.onSelectionBarVisibilityChanged,
    this.photographerCard,
    this.photographerCardEnabled = false,
    this.isActive = true,
  });

  final CameraSessionController controller;
  final FilterLibraryController filterController;
  final VoidCallback onGoConnect;
  final VoidCallback onGoTransfers;
  final VoidCallback? onGoConnectAndConnect;
  final VoidCallback? onStartedTransfer;
  final ValueChanged<List<CameraMediaItem>>? onOpenGuestDrop;
  final void Function(
    List<CameraMediaItem> items,
    WatermarkStyle watermarkStyle,
  )? onOpenGuestDropWithWatermark;
  final ValueChanged<bool>? onSelectionBarVisibilityChanged;
  final PhotographerCard? photographerCard;
  final bool photographerCardEnabled;
  final bool isActive;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  bool _selectionMode = false;
  bool _isContactSheetView = false;
  bool _lastReportedSelectionBarVisible = false;

  // Cross-Sliver O(1) drag-to-select state
  final ScrollController _gridScrollController = ScrollController();
  final GlobalKey _gridViewportKey = GlobalKey();
  bool _isDragSelecting = false;
  int _dragAnchorIndex = -1;
  int _dragLastIndex = -1;
  bool _dragTargetSelected = true;
  Set<String> _preDragSelectedIds = const <String>{};
  List<CameraMediaItem> _dragVisibleItems = const <CameraMediaItem>[];
  Timer? _autoScrollTimer;
  double _autoScrollVelocity = 0.0;
  Offset? _lastDragGlobalPos;

  @override
  void dispose() {
    _autoScrollTimer?.cancel();
    _gridScrollController.dispose();
    super.dispose();
  }

  void _startDragSelect(
    int flatIndex,
    List<CameraMediaItem> visibleItems,
    Offset globalPosition,
  ) {
    if (flatIndex < 0 || flatIndex >= visibleItems.length) return;
    final screenW = MediaQuery.sizeOf(context).width;
    // Yield 28dp screen edges to Android 14/15 predictive back gesture.
    if (globalPosition.dx < 28 || globalPosition.dx > screenW - 28) {
      widget.controller.toggleSelection(visibleItems[flatIndex].id);
      return;
    }
    final item = visibleItems[flatIndex];
    final targetSelected = !widget.controller.selectedIds.contains(item.id);
    HapticFeedback.mediumImpact();
    setState(() {
      _selectionMode = true;
      _isDragSelecting = true;
      _dragAnchorIndex = flatIndex;
      _dragLastIndex = flatIndex;
      _dragTargetSelected = targetSelected;
      _preDragSelectedIds = Set<String>.of(widget.controller.selectedIds);
      _dragVisibleItems = visibleItems;
    });
    _applyDragSelectionRange(flatIndex);
  }

  void _applyDragSelectionRange(int currentIndex) {
    if (!_isDragSelecting || _dragAnchorIndex < 0 || _dragVisibleItems.isEmpty) {
      return;
    }
    final clamped = currentIndex.clamp(0, _dragVisibleItems.length - 1);
    final start = math.min(_dragAnchorIndex, clamped);
    final end = math.max(_dragAnchorIndex, clamped);
    final next = Set<String>.of(_preDragSelectedIds);
    for (var i = start; i <= end; i++) {
      final id = _dragVisibleItems[i].id;
      if (_dragTargetSelected) {
        next.add(id);
      } else {
        next.remove(id);
      }
    }
    widget.controller.replaceSelection(next);
  }

  void _hitTestAndSelectAt(Offset globalPos) {
    if (!_isDragSelecting || !mounted) return;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      globalPos,
      View.of(context).viewId,
    );
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData && target.metaData is _GalleryTileHitMeta) {
        final idx = (target.metaData as _GalleryTileHitMeta).flatIndex;
        if (idx != _dragLastIndex) {
          _dragLastIndex = idx;
          HapticFeedback.selectionClick();
          _applyDragSelectionRange(idx);
        }
        break;
      }
    }
  }

  void _handleDragPointerMove(PointerMoveEvent event) {
    if (!_isDragSelecting) return;
    _lastDragGlobalPos = event.position;
    _hitTestAndSelectAt(event.position);
    _updateEdgeAutoScroll(event.position);
  }

  void _updateEdgeAutoScroll(Offset globalPos) {
    final box =
        _gridViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !_gridScrollController.hasClients) {
      _stopEdgeAutoScroll();
      return;
    }
    final local = box.globalToLocal(globalPos);
    const edgeZone = 64.0;
    if (local.dy < edgeZone) {
      final factor = ((edgeZone - local.dy) / edgeZone).clamp(0.15, 1.0);
      _autoScrollVelocity = -14.0 * factor;
      _ensureAutoScrollTimer();
    } else if (local.dy > box.size.height - edgeZone) {
      final factor =
          ((local.dy - (box.size.height - edgeZone)) / edgeZone).clamp(0.15, 1.0);
      _autoScrollVelocity = 14.0 * factor;
      _ensureAutoScrollTimer();
    } else {
      _stopEdgeAutoScroll();
    }
  }

  void _ensureAutoScrollTimer() {
    if (_autoScrollTimer != null) return;
    _autoScrollTimer = Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!_isDragSelecting || !_gridScrollController.hasClients) {
        _stopEdgeAutoScroll();
        return;
      }
      final pos = _gridScrollController.position;
      final nextOffset =
          (pos.pixels + _autoScrollVelocity).clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if ((nextOffset - pos.pixels).abs() > 0.2) {
        _gridScrollController.jumpTo(nextOffset);
        final dragPos = _lastDragGlobalPos;
        if (dragPos != null) {
          _hitTestAndSelectAt(dragPos);
        }
      }
    });
  }

  void _stopEdgeAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _autoScrollVelocity = 0.0;
  }

  void _resetDragSelectSilently() {
    if (!_isDragSelecting && _autoScrollTimer == null) return;
    _stopEdgeAutoScroll();
    _lastDragGlobalPos = null;
    _isDragSelecting = false;
    _dragAnchorIndex = -1;
    _dragLastIndex = -1;
    _dragVisibleItems = const <CameraMediaItem>[];
  }

  void _endDragSelect() {
    if (!_isDragSelecting) return;
    _stopEdgeAutoScroll();
    _lastDragGlobalPos = null;
    setState(() {
      _isDragSelecting = false;
      _dragAnchorIndex = -1;
      _dragLastIndex = -1;
      _dragVisibleItems = const <CameraMediaItem>[];
    });
  }

  Future<void> _openBatchGradeExportSheet(
    BuildContext context,
    CameraSessionController controller,
  ) async {
    await controller.waitForPendingDaySelections();
    if (!context.mounted) return;
    final selectedItems = controller.allMedia
        .where((m) => controller.selectedIds.contains(m.id))
        .toList(growable: false);
    if (selectedItems.isEmpty) return;
    final result = await BatchGradeExportSheet.show(
      context,
      items: selectedItems,
      controller: controller,
      filterController: widget.filterController,
      photographerCard: widget.photographerCard,
      photographerCardEnabled: widget.photographerCardEnabled,
    );
    if (!context.mounted || result == null) return;
    _exitSelectionModeAndClear();
    if (result.exportedCount > 0) {
      final skipNote = result.skippedVideoCount > 0
          ? '（已跳过 ${result.skippedVideoCount} 个视频）'
          : '';
      showWildlightSnackBar(
        context,
        result.cancelled
            ? '已取消剩余导出 · 已存 ${result.exportedCount} 张成片$skipNote'
            : '已导出 ${result.exportedCount} 张套色成片至相册$skipNote',
      );
    } else if (result.failedCount > 0) {
      showWildlightSnackBar(context, '批量套色导出失败，请检查相机连接后重试');
    }
  }

  void _syncSelectionBarVisibility(bool visible) {
    if (_lastReportedSelectionBarVisible == visible) return;
    _lastReportedSelectionBarVisible = visible;
    final callback = widget.onSelectionBarVisibilityChanged;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        callback(visible);
      }
    });
  }

  void _toggleSelectionMode(bool isMultiSelectActive) {
    if (isMultiSelectActive) {
      setState(() => _selectionMode = false);
      widget.controller.clearSelection();
    } else {
      setState(() => _selectionMode = true);
    }
  }

  void _exitSelectionModeAndClear() {
    if (_selectionMode) {
      setState(() => _selectionMode = false);
    }
    widget.controller.clearSelection();
  }

  void _showLocalImportSheet(
    BuildContext context,
    CameraSessionController controller,
  ) {
    showModalBottomSheet<void>(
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
                  '从手机导入原片',
                  style: TextStyle(
                    fontSize: 18,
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
                        key: const Key('row_local_import_gallery'),
                        leading: Icon(
                          Icons.photo_library_outlined,
                          color: sc.accent,
                        ),
                        title: Text(
                          '系统相册',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: sc.textPrimary,
                          ),
                        ),
                        subtitle: Text(
                          '挑选手机照片套用 45 款配方与画框',
                          style: TextStyle(
                            fontSize: 12,
                            color: sc.textSecondary,
                          ),
                        ),
                        trailing: Icon(
                          Icons.chevron_right_rounded,
                          color: sc.textMuted,
                        ),
                        onTap: () async {
                          Navigator.of(sheetCtx).pop();
                          await controller.openLocalMediaFile(
                            preferGallery: true,
                          );
                        },
                      ),
                      Divider(height: 1, indent: 56, color: sc.border),
                      ListTile(
                        key: const Key('btn_open_local_raw_files'),
                        leading: Icon(
                          Icons.folder_open_rounded,
                          color: sc.accent,
                        ),
                        title: Text(
                          '文件管理（RAW）',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: sc.textPrimary,
                          ),
                        ),
                        subtitle: Text(
                          '直接打开本地目录中的原始 RAW 文件',
                          style: TextStyle(
                            fontSize: 12,
                            color: sc.textSecondary,
                          ),
                        ),
                        trailing: Icon(
                          Icons.chevron_right_rounded,
                          color: sc.textMuted,
                        ),
                        onTap: () async {
                          Navigator.of(sheetCtx).pop();
                          await controller.openLocalMediaFile(
                            preferGallery: false,
                          );
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '支持 NEF · ARW · CR3 · RAF · 3FR · RW2 · ORF · DNG 原片',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: sc.textMuted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final controller = widget.controller;
    if (!controller.isConnected) {
      _resetDragSelectSilently();
      _selectionMode = false;
      _syncSelectionBarVisibility(false);
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: c.isDark
              ? const RadialGradient(
                  center: Alignment(0.0, -0.6),
                  radius: 1.0,
                  colors: [Color(0xFF221A12), Color(0xFF0C0E0B)],
                )
              : const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFFF5E6C9), Color(0xFFEFE9DC)],
                ),
        ),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 98),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: TactileSurfaceCard(
                  radius: 22,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.fromLTRB(8, 8, 8, 0),
                        child: ContactSheetEmptyArtwork(),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '这里会出现你的照片',
                              style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w900,
                                fontFamilyFallback:
                                    ShutterDropPalette.serifFontFallback,
                                color: c.textPrimary,
                                letterSpacing: -0.3,
                                height: 1.24,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '连接相机后即可浏览和导入原片，也可从本机导入原片体验配方与画框。',
                              style: TextStyle(
                                fontSize: 13.5,
                                height: 1.55,
                                color: c.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 18),
                            SizedBox(
                              width: double.infinity,
                              child: WildlightGradientButton(
                                key: const Key('btn_gallery_empty_connect'),
                                label: '连接相机',
                                icon: const Icon(Icons.photo_camera_outlined),
                                tone: c.isDark
                                    ? WildlightButtonTone.ember
                                    : WildlightButtonTone.moss,
                                height: 48,
                                onPressed: widget.onGoConnectAndConnect ??
                                    widget.onGoConnect,
                              ),
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                key: const Key('btn_open_local_raw'),
                                onPressed: controller.isConnecting
                                    ? null
                                    : () => _showLocalImportSheet(
                                          context,
                                          controller,
                                        ),
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(0, 44),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(13),
                                  ),
                                ),
                                icon: const Icon(
                                  Icons.photo_library_outlined,
                                  size: 18,
                                ),
                                label: const Text('从手机导入原片'),
                              ),
                            ),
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
      );
    }

    final items = controller.filteredMedia;
    if (controller.isLoadingMedia || items.isEmpty) {
      _resetDragSelectSilently();
    }
    final untransferredCount =
        items.where(controller.isUntransferredForCurrentMode).length;
    final countSuffix = controller.hasMoreMedia ? '+' : '';
    final selectedCount = controller.selectedIds.length;
    final isMultiSelectActive = _selectionMode || selectedCount > 0;
    _syncSelectionBarVisibility(isMultiSelectActive);
    final hasMultiStorage = controller.storages.length > 1;
    final hasActiveFilter =
        controller.mediaFilter != CameraSessionController.defaultMediaFilter ||
            controller.selectedStorageId != null;
    final cleanModel = formatCleanCameraModel(
      controller.cameraModel,
      controller.activeBrand,
    );
    final activeStorageLabel = controller.selectedStorageId == null
        ? '全部卡'
        : (controller.storages
                .where((s) => s.id == controller.selectedStorageId)
                .firstOrNull
                ?.label ??
            '卡 1');

    return ColoredBox(
      color: c.canvas,
      child: Stack(
        children: [
          Column(
            children: [
              // Opus §3.2: Compact 2-Row Atmospheric Mist / Volcanic Header Band
              ClipRect(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: Image.asset(
                        c.isDark
                            ? WildlightAssets.aurora
                            : WildlightAssets.layeredMist,
                        fit: BoxFit.cover,
                        alignment: const Alignment(0, 0.35),
                      ),
                    ),
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: c.isDark
                                ? const [
                                    Color(0xD815120D),
                                    Color(0xED0C0E0B),
                                  ]
                                : const [
                                    Color(0xC2142B20),
                                    Color(0xD8142B20),
                                  ],
                          ),
                        ),
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Row 1: Normal (`248 张 · 未导入 36` + `[▦|🎞]` + `☑`) OR Multi-select (`✕ 已选 N` + `全选未导入`)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                          child: isMultiSelectActive
                              ? Row(
                                  children: [
                                    InkWell(
                                      key: const Key('btn_toggle_select_mode'),
                                      onTap: _exitSelectionModeAndClear,
                                      borderRadius: BorderRadius.circular(999),
                                      child: Container(
                                        width: 30,
                                        height: 30,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: const Color(0x28FFFFFF),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                        ),
                                        child: const Icon(
                                          Icons.close_rounded,
                                          size: 17,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        '已选 $selectedCount',
                                        style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w800,
                                          color: Colors.white,
                                          fontFeatures: [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ),
                                    InkWell(
                                      key: const Key(
                                          'btn_select_all_untransferred'),
                                      onTap: controller.isExpandingUntransferred
                                          ? null
                                          : () => unawaited(
                                                controller
                                                    .selectAllUntransferred(),
                                              ),
                                      borderRadius: BorderRadius.circular(999),
                                      child: Container(
                                        height: 30,
                                        alignment: Alignment.center,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 11,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0x28FFFFFF),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          border: Border.all(
                                            color: const Color(0x36FFFFFF),
                                          ),
                                        ),
                                        child: Text(
                                          controller.isExpandingUntransferred
                                              ? '扫描未导入…'
                                              : '全选未导入',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFFFFF8EA),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              : Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${items.length}$countSuffix 张 · 未导入 $untransferredCount$countSuffix',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          fontFamily: 'monospace',
                                          color: Colors.white,
                                          fontFeatures: [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    _ViewModeSegmentedPill(
                                      isContactSheet: _isContactSheetView,
                                      onSelectGrid: () {
                                        _endDragSelect();
                                        if (_isContactSheetView) {
                                          setState(
                                            () => _isContactSheetView = false,
                                          );
                                        }
                                      },
                                      onSelectContactSheet: () {
                                        _endDragSelect();
                                        if (!_isContactSheetView) {
                                          setState(
                                            () => _isContactSheetView = true,
                                          );
                                        }
                                      },
                                    ),
                                    const SizedBox(width: 8),
                                    Tooltip(
                                      message: '多选',
                                      child: InkWell(
                                        key: const Key(
                                            'btn_toggle_select_mode'),
                                        onTap: () => _toggleSelectionMode(
                                            isMultiSelectActive),
                                        borderRadius: BorderRadius.circular(10),
                                        child: Container(
                                          width: 32,
                                          height: 30,
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            color: const Color(0x28FFFFFF),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            border: Border.all(
                                              color: const Color(0x2EFFFFFF),
                                            ),
                                          ),
                                          child: const Icon(
                                            Icons.check_box_outlined,
                                            size: 16,
                                            color: Color(0xFFFFF8EA),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                        // Row 2: Filter chips (`[卡 1 ▾]` + `全部 / 未导入 / 精选 / RAW / JPEG / 视频`)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(0, 2, 0, 10),
                          child: EdgeFadeScrollView(
                            padding: const EdgeInsets.only(left: 16),
                            child: Row(
                              children: [
                                if (hasMultiStorage) ...[
                                  PopupMenuButton<String?>(
                                    tooltip: '切换存储卡',
                                    initialValue: controller.selectedStorageId,
                                    onSelected: controller.setStorageFilter,
                                    itemBuilder: (_) => [
                                      const PopupMenuItem<String?>(
                                        value: null,
                                        child: Text('全部存储卡'),
                                      ),
                                      for (final storage in controller.storages)
                                        PopupMenuItem<String?>(
                                          value: storage.id,
                                          child: Text(storage.label),
                                        ),
                                    ],
                                    child: Container(
                                      height: 29,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: controller.selectedStorageId !=
                                                null
                                            ? ShutterDropPalette.honey
                                            : const Color(0x24FFFFFF),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        border: Border.all(
                                          color: const Color(0x36FFFFFF),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            activeStorageLabel,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w700,
                                              color: controller
                                                          .selectedStorageId !=
                                                      null
                                                  ? const Color(0xFF2A1604)
                                                  : const Color(0xFFFFF8EA),
                                            ),
                                          ),
                                          const SizedBox(width: 2),
                                          Icon(
                                            Icons.arrow_drop_down_rounded,
                                            size: 16,
                                            color: controller
                                                        .selectedStorageId !=
                                                    null
                                                ? const Color(0xFF2A1604)
                                                : const Color(0xFFFFF8EA),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                for (final f in const [
                                  MediaFilter.jpeg,
                                  MediaFilter.untransferred,
                                  MediaFilter.picked,
                                  MediaFilter.video,
                                  MediaFilter.raw,
                                  MediaFilter.all,
                                ])
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: _FilterCapsule(
                                      key: Key('filter_capsule_${f.name}'),
                                      label: _filterLabel(f),
                                      overBand: true,
                                      icon: f == MediaFilter.picked
                                          ? (controller.mediaFilter == f
                                              ? Icons.star_rounded
                                              : Icons.star_outline_rounded)
                                          : null,
                                      iconColor: f == MediaFilter.picked
                                          ? (controller.mediaFilter == f
                                              ? const Color(0xFF2A1604)
                                              : ShutterDropPalette.honey)
                                          : null,
                                      selected: controller.mediaFilter == f,
                                      onTap: () => controller.setMediaFilter(
                                        controller.mediaFilter == f &&
                                                f !=
                                                    CameraSessionController
                                                        .defaultMediaFilter
                                            ? CameraSessionController
                                                .defaultMediaFilter
                                            : f,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

          if (controller.statusError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: c.dangerSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: c.danger.withValues(alpha: 0.25),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 16,
                      color: c.danger,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        controller.statusError!,
                        style: TextStyle(
                          fontSize: 12,
                          color: c.danger,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: controller.isLoadingMedia
                          ? null
                          : controller.reloadMedia,
                      style: TextButton.styleFrom(
                        foregroundColor: c.danger,
                        minimumSize: Size.zero,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                      ),
                      child: const Text('重试', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ),
            ),

          Divider(height: 1, thickness: 1, color: c.border),

          Expanded(
            child: controller.isLoadingMedia
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: c.accent,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '正在读取相机胶卷…',
                          style: TextStyle(
                            fontSize: 13,
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  )
                : items.isEmpty
                    ? controller.isScanningFilteredMedia
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.2,
                                      color: c.accent,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    '正在扫描更早照片…',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                  if (hasActiveFilter) ...[
                                    const SizedBox(height: 14),
                                    OutlinedButton(
                                      onPressed: () {
                                        controller.setStorageFilter(null);
                                        controller.setMediaFilter(
                                          CameraSessionController
                                              .defaultMediaFilter,
                                        );
                                      },
                                      child: const Text('重置筛选'),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                        : Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.photo_library_outlined,
                                    size: 36,
                                    color: c.textMuted,
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    controller.mediaFilter ==
                                                MediaFilter.jpeg &&
                                            controller.allMedia.isNotEmpty
                                        ? '当前卡内没有 JPEG 照片'
                                        : '当前筛选条件下没有媒体文件',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                  if (controller.mediaFilter ==
                                          MediaFilter.jpeg &&
                                      controller.allMedia.isNotEmpty) ...[
                                    const SizedBox(height: 14),
                                    OutlinedButton(
                                      key: const Key('btn_empty_view_raw_or_all'),
                                      onPressed: () {
                                        final hasRaw = controller.allMedia.any(
                                          (m) => m.mediaKind == MediaKind.raw,
                                        );
                                        controller.setMediaFilter(
                                          hasRaw
                                              ? MediaFilter.raw
                                              : MediaFilter.all,
                                        );
                                      },
                                      child: Text(
                                        controller.allMedia.any(
                                          (m) => m.mediaKind == MediaKind.raw,
                                        )
                                            ? '查看 RAW 照片'
                                            : '查看全部文件',
                                      ),
                                    ),
                                  ] else if (hasActiveFilter) ...[
                                    const SizedBox(height: 14),
                                    OutlinedButton(
                                      onPressed: () {
                                        controller.setStorageFilter(null);
                                        controller.setMediaFilter(
                                          CameraSessionController
                                              .defaultMediaFilter,
                                        );
                                      },
                                      child: const Text('重置筛选'),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                    : RefreshIndicator(
                        color: c.accent,
                        onRefresh: controller.reloadMedia,
                        child: NotificationListener<ScrollNotification>(
                          onNotification: (notification) {
                            if (notification.metrics.extentAfter < 280 &&
                                controller.hasMoreMedia &&
                                !controller.isLoadingMoreMedia) {
                              controller.loadMoreMedia();
                            }
                            return false;
                          },
                          child: _isContactSheetView
                              ? _buildContactSheetList(
                                  c,
                                  controller,
                                  items,
                                  cleanModel,
                                  isMultiSelectActive,
                                  selectedCount,
                                )
                              : _buildGroupedPhotoGrid(
                                  c,
                                  controller,
                                  items,
                                  isMultiSelectActive,
                                  selectedCount,
                                ),
                        ),
                      ),
          ),
            ],
          ),

          if (selectedCount > 0)
            Positioned(
              left: 12,
              right: 12,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 76),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: c.isDark
                            ? const [Color(0xFF2A1A10), Color(0xFF1A1712)]
                            : const [Color(0xFF1F3D2F), Color(0xFF122419)],
                      ),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: c.isDark
                            ? const Color(0x45FF6A2C)
                            : const Color(0x30FFFFFF),
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x55142B20),
                          blurRadius: 24,
                          offset: Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            key: const Key('btn_toggle_import_mode'),
                            borderRadius: BorderRadius.circular(12),
                            onTap: () {
                              final next = controller.importQualityMode ==
                                      ImportQualityMode.original
                                  ? ImportQualityMode.fast2k
                                  : ImportQualityMode.original;
                              HapticFeedback.selectionClick();
                              unawaited(
                                controller.setImportQualityMode(next),
                              );
                              final hasVideos = controller.allMedia.any(
                                (m) =>
                                    controller.selectedIds.contains(m.id) &&
                                    m.mediaKind == MediaKind.video,
                              );
                              showWildlightSnackBar(
                                context,
                                next == ImportQualityMode.fast2k
                                    ? (hasVideos
                                        ? '极速 2K：照片秒传，视频按原片导入'
                                        : '极速 2K：照片秒传，不覆盖原片记录')
                                    : '已切回原片直传模式',
                                bottomMargin: 162,
                              );
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                                vertical: 3,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    controller.isExpandingDaySelection
                                        ? '全选加载 $selectedCount+ 项'
                                        : '已选 $selectedCount 项',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: Color(0xFFFFF8EA),
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: controller.importQualityMode ==
                                              ImportQualityMode.fast2k
                                          ? ShutterDropPalette.honey
                                              .withValues(alpha: 0.22)
                                          : const Color(0x1EFFFFFF),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: controller.importQualityMode ==
                                                ImportQualityMode.fast2k
                                            ? ShutterDropPalette.honey
                                                .withValues(alpha: 0.65)
                                            : const Color(0x2BFFFFFF),
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (controller.importQualityMode ==
                                            ImportQualityMode.fast2k) ...[
                                          const Icon(
                                            Icons.bolt_rounded,
                                            size: 11,
                                            color: ShutterDropPalette.honey,
                                          ),
                                          const SizedBox(width: 2),
                                        ],
                                        Flexible(
                                          child: Text(
                                            controller.importQualityMode ==
                                                    ImportQualityMode.fast2k
                                                ? '极速 2K ▾'
                                                : '原片直传 ▾',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w700,
                                              color: controller
                                                          .importQualityMode ==
                                                      ImportQualityMode.fast2k
                                                  ? ShutterDropPalette.honey
                                                  : const Color(0xEEFFF8EA),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Tooltip(
                          message: '批量套色与画框',
                          child: Material(
                            color: Colors.transparent,
                            borderRadius: BorderRadius.circular(13),
                            child: InkWell(
                              key: const Key('btn_batch_grade_export'),
                              borderRadius: BorderRadius.circular(13),
                              onTap: () => _openBatchGradeExportSheet(
                                context,
                                controller,
                              ),
                              child: Container(
                                width: 44,
                                height: 42,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(13),
                                  border: Border.all(
                                    color: const Color(0x3DFFF8EA),
                                    width: 1,
                                  ),
                                ),
                                child: const Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.palette_outlined,
                                      size: 17,
                                      color: Color(0xFFFFF8EA),
                                    ),
                                    SizedBox(height: 1),
                                    Text(
                                      '套色',
                                      maxLines: 1,
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        height: 1.05,
                                        fontWeight: FontWeight.w700,
                                        color: Color(0xFFFFF8EA),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (widget.onOpenGuestDrop != null) ...[
                          Tooltip(
                            message: '送给路人',
                            child: Material(
                              color: Colors.transparent,
                              borderRadius: BorderRadius.circular(13),
                              child: InkWell(
                                key: const Key('btn_batch_guest_drop'),
                                borderRadius: BorderRadius.circular(13),
                                onTap: () async {
                                  await controller.waitForPendingDaySelections();
                                  if (!mounted) return;
                                  final selectedItems = controller.allMedia
                                      .where(
                                        (m) =>
                                            controller.selectedIds.contains(m.id),
                                      )
                                      .toList(growable: false);
                                  if (selectedItems.isEmpty) return;
                                  _exitSelectionModeAndClear();
                                  widget.onOpenGuestDrop!(selectedItems);
                                },
                                child: Container(
                                  width: 44,
                                  height: 42,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(13),
                                    border: Border.all(
                                      color: ShutterDropPalette.honey
                                          .withValues(alpha: 0.35),
                                      width: 1,
                                    ),
                                  ),
                                  child: const Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.qr_code_2_rounded,
                                        size: 17,
                                        color: ShutterDropPalette.honey,
                                      ),
                                      SizedBox(height: 1),
                                      Text(
                                        '送图',
                                        maxLines: 1,
                                        style: TextStyle(
                                          fontSize: 9.5,
                                          height: 1.05,
                                          fontWeight: FontWeight.w700,
                                          color: ShutterDropPalette.honey,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 112),
                          child: _CompactBatchImportButton(
                            key: const Key('btn_batch_import_originals'),
                            isLoading: controller.isExpandingDaySelection,
                            label: controller.isExpandingDaySelection
                                ? (controller.isExpandingUntransferred
                                    ? '扫描未导入…'
                                    : '加载当天…')
                                : (controller.importQualityMode ==
                                        ImportQualityMode.fast2k
                                    ? '2K 导 $selectedCount 张'
                                    : '导入 $selectedCount 张'),
                            tone: c.isDark
                                ? WildlightButtonTone.ember
                                : WildlightButtonTone.amber,
                            onPressed: () async {
                              await controller.waitForPendingDaySelections();
                              if (!mounted || controller.selectedIds.isEmpty) {
                                return;
                              }
                              controller.enqueueSelected();
                              if (_selectionMode) {
                                setState(() => _selectionMode = false);
                              }
                              (widget.onStartedTransfer ??
                                  widget.onGoTransfers)();
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else if (_selectionMode)
            Positioned(
              left: 14,
              right: 14,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 76),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: c.border),
                      boxShadow: [
                        BoxShadow(
                          color: c.shadowColor,
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.check_circle_outline_rounded,
                          size: 16,
                          color: c.accent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _isContactSheetView
                                ? '印样圈片模式 · 点帧画即可红圈标选'
                                : '多选模式 · 点选或长按滑动拖选',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: c.textSecondary,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _exitSelectionModeAndClear,
                          style: TextButton.styleFrom(
                            foregroundColor: c.accent,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            minimumSize: Size.zero,
                          ),
                          child: const Text(
                            '完成',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildGroupedPhotoGrid(
    ShutterDropPalette c,
    CameraSessionController controller,
    List<CameraMediaItem> items,
    bool isMultiSelectActive,
    int selectedCount,
  ) {
    if (_isDragSelecting && _dragVisibleItems.length != items.length) {
      _dragVisibleItems = items;
    }
    final dayGroups = groupMediaByCaptureDay(items);
    final bottomPad = selectedCount > 0 || _selectionMode ? 162.0 : 98.0;

    return Listener(
      key: _gridViewportKey,
      onPointerMove: _handleDragPointerMove,
      onPointerUp: (_) => _endDragSelect(),
      onPointerCancel: (_) => _endDragSelect(),
      child: CustomScrollView(
        controller: _gridScrollController,
        physics: _isDragSelecting
            ? const NeverScrollableScrollPhysics()
            : const AlwaysScrollableScrollPhysics(),
        slivers: [
          for (final group in dayGroups) ...[
            SliverToBoxAdapter(
              child: _DaySectionHeader(
                group: group,
                isFullyLoaded: controller.isDayFullyLoaded(group.dayKey),
                isExpanding: controller.isDayExpanding(group.dayKey),
                allSelected: controller.isDayFullyLoaded(group.dayKey) &&
                    group.items.isNotEmpty &&
                    group.items
                        .every((m) => controller.selectedIds.contains(m.id)),
                onToggleSelectDay: () {
                  HapticFeedback.selectionClick();
                  unawaited(controller.toggleDaySelection(group.dayKey));
                },
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 0.9,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, localIdx) {
                    final item = group.items[localIdx];
                    final flatIdx = group.startFlatIndex + localIdx;
                    return MetaData(
                      metaData: _GalleryTileHitMeta(flatIdx),
                      behavior: HitTestBehavior.translucent,
                      child: _GalleryTile(
                        item: item,
                        controller: controller,
                        isActive: widget.isActive,
                        isMultiSelectActive: isMultiSelectActive,
                        isSelected: controller.selectedIds.contains(item.id),
                        isTransferred: controller.isTransferred(item),
                        isPreview2kTransferred:
                            controller.isPreview2kTransferred(item),
                        isPicked: controller.isPicked(item),
                        onTap: isMultiSelectActive
                            ? () => controller.toggleSelection(item.id)
                            : () => _openPreview(context, item),
                        onToggleSelect: () =>
                            controller.toggleSelection(item.id),
                        onLongPressStart: (details) => _startDragSelect(
                          flatIdx,
                          items,
                          details.globalPosition,
                        ),
                        onTogglePick: () => controller.togglePick(item),
                      ),
                    );
                  },
                  childCount: group.items.length,
                ),
              ),
            ),
          ],
          if (controller.isScanningFilteredMedia ||
              controller.isLoadingMoreMedia)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: c.accent,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      controller.isScanningFilteredMedia
                          ? '正在扫描更早照片…'
                          : '正在加载更多照片…',
                      style: TextStyle(
                        fontSize: 12,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
        ],
      ),
    );
  }

  Widget _buildContactSheetList(
    ShutterDropPalette c,
    CameraSessionController controller,
    List<CameraMediaItem> items,
    String cleanModel,
    bool isMultiSelectActive,
    int selectedCount,
  ) {
    final stripCount = (items.length / 3).ceil();
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
        0,
        12,
        0,
        selectedCount > 0 || _selectionMode ? 162 : 98,
      ),
      itemCount: stripCount + 1,
      itemBuilder: (context, rowIdx) {
        if (rowIdx == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Text(
                  '印样视图 · 油性红笔圈选导入',
                  style: TextStyle(
                    fontSize: 12,
                    color: c.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                Container(
                  width: 15,
                  height: 10,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: ShutterDropPalette.ember,
                      width: 1.8,
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  '圈选',
                  style: TextStyle(fontSize: 11, color: c.textMuted),
                ),
              ],
            ),
          );
        }
        final stripIndex = rowIdx - 1;
        final start = stripIndex * 3;
        final end = (start + 3).clamp(0, items.length);
        final rowItems = items.sublist(start, end);
        return _FilmRollStripRow(
          rollIndex: stripCount - stripIndex,
          cameraLabel: cleanModel,
          startNumber: start + 1,
          items: rowItems,
          controller: controller,
          isActive: widget.isActive,
          isMultiSelectActive: isMultiSelectActive,
          onOpenPreview: (item) => _openPreview(context, item),
        );
      },
    );
  }

  void _openPreview(BuildContext context, CameraMediaItem item) {
    FullscreenPhotoViewer.show(
      context,
      initialItem: item,
      controller: widget.controller,
      filterController: widget.filterController,
      onQueuedDownload: widget.onStartedTransfer ?? widget.onGoTransfers,
      photographerCard: widget.photographerCard,
      photographerCardEnabled: widget.photographerCardEnabled,
      onOpenGuestDrop: widget.onOpenGuestDrop == null
          ? null
          : (mediaItem) => widget.onOpenGuestDrop!([mediaItem]),
      onOpenGuestDropWithWatermark: widget.onOpenGuestDropWithWatermark == null
          ? null
          : (mediaItem, style) =>
              widget.onOpenGuestDropWithWatermark!([mediaItem], style),
    );
  }

  String _filterLabel(MediaFilter f) => switch (f) {
        MediaFilter.all => '全部',
        MediaFilter.picked => '精选',
        MediaFilter.jpeg => 'JPEG',
        MediaFilter.raw => 'RAW',
        MediaFilter.video => '视频',
        MediaFilter.untransferred => '未导入',
      };
}

class _FilterCapsule extends StatelessWidget {
  const _FilterCapsule({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.iconColor,
    this.overBand = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final Color? iconColor;
  final bool overBand;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final Color bgColor;
    final Color borderColor;
    final Color fgColor;
    if (overBand) {
      final activeBg =
          c.isDark ? ShutterDropPalette.ember : ShutterDropPalette.amber;
      final activeFg =
          c.isDark ? const Color(0xFF1D0700) : const Color(0xFF2A1604);
      bgColor = selected ? activeBg : const Color(0x22FFFFFF);
      borderColor = selected ? Colors.transparent : const Color(0x30FFFFFF);
      fgColor = selected ? activeFg : Colors.white;
    } else if (c.isDark) {
      bgColor = selected ? c.accentSoft : c.surface;
      borderColor = selected ? c.accent : c.border;
      fgColor = selected ? c.accent : c.textPrimary;
    } else {
      bgColor = selected ? c.ink : c.surface;
      borderColor = selected ? c.ink : c.border;
      fgColor = selected ? c.onInk : c.textPrimary;
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(9999),
            border: Border.all(
              color: borderColor,
              width: (c.isDark && selected) ? 1.2 : 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 13,
                  color: iconColor ?? (selected ? fgColor : c.textSecondary),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: fgColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DaySectionHeader extends StatelessWidget {
  const _DaySectionHeader({
    required this.group,
    required this.isFullyLoaded,
    required this.isExpanding,
    required this.allSelected,
    required this.onToggleSelectDay,
  });

  final GalleryDayGroup group;
  final bool isFullyLoaded;
  final bool isExpanding;
  final bool allSelected;
  final VoidCallback onToggleSelectDay;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final actionColor = (allSelected || isExpanding)
        ? c.textSecondary
        : (c.isDark ? ShutterDropPalette.honey : ShutterDropPalette.moss);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    group.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: c.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '${group.items.length}${isFullyLoaded ? '' : '+'} 张',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontFamily: 'monospace',
                    color: c.textMuted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          InkWell(
            key: Key('btn_day_select_${group.dayKey}'),
            onTap: onToggleSelectDay,
            borderRadius: BorderRadius.circular(999),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isExpanding) ...[
                    SizedBox(
                      width: 11,
                      height: 11,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.7,
                        color: c.accent,
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  Text(
                    isExpanding
                        ? '加载当天…'
                        : (allSelected ? '取消当天' : '全选当天'),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: actionColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GalleryTile extends StatefulWidget {
  const _GalleryTile({
    required this.item,
    required this.controller,
    required this.isActive,
    required this.isMultiSelectActive,
    required this.isSelected,
    required this.isTransferred,
    this.isPreview2kTransferred = false,
    required this.isPicked,
    required this.onTap,
    required this.onToggleSelect,
    required this.onLongPressStart,
    required this.onTogglePick,
  });

  final CameraMediaItem item;
  final CameraSessionController controller;
  final bool isActive;
  final bool isMultiSelectActive;
  final bool isSelected;
  final bool isTransferred;
  final bool isPreview2kTransferred;
  final bool isPicked;
  final VoidCallback onTap;
  final VoidCallback onToggleSelect;
  final GestureLongPressStartCallback onLongPressStart;
  final VoidCallback onTogglePick;

  @override
  State<_GalleryTile> createState() => _GalleryTileState();
}

class _GalleryTileState extends State<_GalleryTile> {
  @override
  void initState() {
    super.initState();
    if (widget.isActive) {
      widget.controller.ensureThumbnail(widget.item.id);
    }
  }

  @override
  void didUpdateWidget(covariant _GalleryTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive &&
        (!oldWidget.isActive || oldWidget.item.id != widget.item.id)) {
      widget.controller.ensureThumbnail(widget.item.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final thumb = widget.controller.cachedThumbnail(widget.item.id);

    return GestureDetector(
      onTap: widget.onTap,
      onLongPressStart: widget.onLongPressStart,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: widget.isSelected ? c.accent : c.border,
            width: widget.isSelected ? 2 : 0.8,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (thumb != null)
              Image.memory(thumb, fit: BoxFit.cover, gaplessPlayback: true)
            else
              Center(
                child: Icon(
                  Icons.image_outlined,
                  size: 22,
                  color: c.textMuted,
                ),
              ),

            if (widget.isSelected)
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(
                    color: c.accent.withValues(alpha: 0.14),
                  ),
                ),
              ),

            // Top-left checkbox always mountable & tappable; quiet frosted ring
            // when unselected so it never mars photography.
            Positioned(
              top: 0,
              left: 0,
              child: GestureDetector(
                key: Key('tile_select_${widget.item.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: widget.onToggleSelect,
                child: SizedBox(
                  width: 40,
                  height: 40,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6, left: 6),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        width: widget.isSelected
                            ? 22
                            : (widget.isMultiSelectActive ? 20 : 18),
                        height: widget.isSelected
                            ? 22
                            : (widget.isMultiSelectActive ? 20 : 18),
                        decoration: BoxDecoration(
                          color: widget.isSelected
                              ? c.accent
                              : (widget.isMultiSelectActive
                                  ? const Color(0x66000000)
                                  : const Color(0x28000000)),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: widget.isSelected
                                ? c.onAccent
                                : Colors.white.withValues(
                                    alpha:
                                        widget.isMultiSelectActive ? 0.90 : 0.48,
                                  ),
                            width: widget.isSelected ? 1.5 : 1.1,
                          ),
                        ),
                        child: widget.isSelected
                            ? Icon(
                                Icons.check_rounded,
                                size: 13.5,
                                color: c.onAccent,
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Top-right quiet star toggle
            Positioned(
              top: 5,
              right: 5,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTogglePick,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: widget.isPicked
                        ? const Color(0x99141210)
                        : const Color(0x38000000),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    widget.isPicked
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    size: 13,
                    color: widget.isPicked
                        ? c.gold
                        : Colors.white.withValues(alpha: 0.78),
                  ),
                ),
              ),
            ),

            // Bottom restrained dark scrim with format badge & filename
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(6, 16, 6, 5),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Color(0xC9141210),
                    ],
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: widget.item.isRaw
                            ? c.accent.withValues(alpha: 0.90)
                            : const Color(0x38FFFFFF),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        widget.item.formatTag,
                        style: const TextStyle(
                          fontSize: 8.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                          letterSpacing: 0.2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        widget.item.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    if (widget.isTransferred) ...[
                      const SizedBox(width: 3),
                      Icon(
                        Icons.check_circle_rounded,
                        size: 12,
                        color: c.success,
                      ),
                    ] else if (widget.isPreview2kTransferred) ...[
                      const SizedBox(width: 3),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 3,
                          vertical: 0.5,
                        ),
                        decoration: BoxDecoration(
                          color: ShutterDropPalette.honey.withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: const Text(
                          '2K',
                          style: TextStyle(
                            fontSize: 7.5,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF2A1604),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ViewModeSegmentedPill extends StatelessWidget {
  const _ViewModeSegmentedPill({
    required this.isContactSheet,
    required this.onSelectGrid,
    required this.onSelectContactSheet,
  });

  final bool isContactSheet;
  final VoidCallback onSelectGrid;
  final VoidCallback onSelectContactSheet;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 72,
      height: 30,
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: const Color(0x28FFFFFF),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0x2EFFFFFF)),
      ),
      child: Row(
        children: [
          Expanded(
            child: _seg(
              icon: Icons.grid_view_rounded,
              tooltip: '网格',
              active: !isContactSheet,
              onTap: onSelectGrid,
              key: const Key('gallery_view_grid'),
            ),
          ),
          Expanded(
            child: _seg(
              icon: Icons.view_week_rounded,
              tooltip: '印样',
              active: isContactSheet,
              onTap: onSelectContactSheet,
              key: const Key('gallery_view_contact_sheet'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _seg({
    required IconData icon,
    required String tooltip,
    required bool active,
    required VoidCallback onTap,
    required Key key,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          height: 25,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? const Color(0xFF2C2219) : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Icon(
            icon,
            size: 15,
            color: active ? ShutterDropPalette.ember : const Color(0xCCFFF8EA),
          ),
        ),
      ),
    );
  }
}

class _FilmRollStripRow extends StatelessWidget {
  const _FilmRollStripRow({
    required this.rollIndex,
    required this.cameraLabel,
    required this.startNumber,
    required this.items,
    required this.controller,
    required this.isActive,
    required this.isMultiSelectActive,
    required this.onOpenPreview,
  });

  final int rollIndex;
  final String cameraLabel;
  final int startNumber;
  final List<CameraMediaItem> items;
  final CameraSessionController controller;
  final bool isActive;
  final bool isMultiSelectActive;
  final ValueChanged<CameraMediaItem> onOpenPreview;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final rollTag = 'ROLL ${rollIndex.toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '$rollTag · $cameraLabel',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: c.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  '${items.first.formatTag} ▸',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: c.textMuted,
                  ),
                ),
              ],
            ),
          ),
          Container(
            height: 132,
            decoration: const BoxDecoration(
              color: Color(0xFF1C140D),
              border: Border.symmetric(
                horizontal: BorderSide(color: Color(0x28FFB464), width: 0.8),
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(painter: const FilmSprocketRowPainter()),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 17, 10, 30),
                  child: Row(
                    children: [
                      for (var i = 0; i < 3; i++) ...[
                        if (i > 0) const SizedBox(width: 6),
                        Expanded(
                          child: i < items.length
                              ? _ContactSheetFrameTile(
                                  frameLabel:
                                      '▸ ${(startNumber + i).toString().padLeft(2, '0')}A',
                                  item: items[i],
                                  controller: controller,
                                  isActive: isActive,
                                  isMultiSelectActive: isMultiSelectActive,
                                  onOpenPreview: () => onOpenPreview(items[i]),
                                )
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ContactSheetFrameTile extends StatelessWidget {
  const _ContactSheetFrameTile({
    required this.frameLabel,
    required this.item,
    required this.controller,
    required this.isActive,
    required this.isMultiSelectActive,
    required this.onOpenPreview,
  });

  final String frameLabel;
  final CameraMediaItem item;
  final CameraSessionController controller;
  final bool isActive;
  final bool isMultiSelectActive;
  final VoidCallback onOpenPreview;

  @override
  Widget build(BuildContext context) {
    if (isActive) {
      controller.ensureThumbnail(item.id);
    }
    final thumb = controller.cachedThumbnail(item.id);
    final selected = controller.selectedIds.contains(item.id);

    return GestureDetector(
      key: Key('tile_select_${item.id}'),
      onTap: isMultiSelectActive
          ? () => controller.toggleSelection(item.id)
          : onOpenPreview,
      onLongPress: () => controller.toggleSelection(item.id),
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: thumb != null
                ? Image.memory(thumb, fit: BoxFit.cover, gaplessPlayback: true)
                : const ColoredBox(
                    color: Color(0xFF282018),
                    child: Center(
                      child: Icon(
                        Icons.photo_outlined,
                        size: 20,
                        color: Color(0x66F2A64A),
                      ),
                    ),
                  ),
          ),
          if (selected)
            Positioned.fill(
              child: CustomPaint(
                painter: const GreasePencilMarkPainter(
                  selected: true,
                  color: ShutterDropPalette.ember,
                ),
              ),
            ),
          Positioned(
            bottom: -14,
            left: 2,
            child: Text(
              frameLabel,
              style: const TextStyle(
                fontSize: 8.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFFF2A64A),
                letterSpacing: 0.5,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactBatchImportButton extends StatelessWidget {
  const _CompactBatchImportButton({
    super.key,
    required this.label,
    required this.tone,
    required this.onPressed,
    this.isLoading = false,
  });

  final String label;
  final WildlightButtonTone tone;
  final VoidCallback onPressed;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final (topColor, bottomColor, fgColor, glowColor) =
        tone == WildlightButtonTone.ember
            ? (
                const Color(0xFFFF8A4C),
                const Color(0xFFF25A1C),
                const Color(0xFF1D0700),
                const Color(0x52FF6A2C),
              )
            : (
                const Color(0xFFFFBE5C),
                const Color(0xFFF0982A),
                const Color(0xFF2A1604),
                const Color(0x52F19A2C),
              );

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(13),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(13),
        child: Ink(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [topColor, bottomColor],
            ),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: const Color(0x55FFFFFF), width: 0.9),
            boxShadow: [
              BoxShadow(
                color: glowColor,
                blurRadius: 14,
                offset: const Offset(0, 5),
              ),
            ],
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isLoading)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: fgColor,
                    ),
                  )
                else
                  Icon(Icons.download_rounded, size: 17, color: fgColor),
                const SizedBox(width: 6),
                Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: fgColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
