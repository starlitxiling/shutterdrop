import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'media_preview_dialog.dart';
import 'widgets/optical_craft_widgets.dart';

class GalleryScreen extends StatefulWidget {
  const GalleryScreen({
    super.key,
    required this.controller,
    required this.filterController,
    required this.onGoConnect,
    required this.onGoTransfers,
    this.onStartedTransfer,
    this.onOpenGuestDrop,
    this.onSelectionBarVisibilityChanged,
    this.isActive = true,
  });

  final CameraSessionController controller;
  final FilterLibraryController filterController;
  final VoidCallback onGoConnect;
  final VoidCallback onGoTransfers;
  final VoidCallback? onStartedTransfer;
  final ValueChanged<List<CameraMediaItem>>? onOpenGuestDrop;
  final ValueChanged<bool>? onSelectionBarVisibilityChanged;
  final bool isActive;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  bool _selectionMode = false;
  bool _isContactSheetView = false;
  bool _lastReportedSelectionBarVisible = false;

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

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final controller = widget.controller;
    if (!controller.isConnected) {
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
                              'CONTACT SHEET · 胶片印样',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.5,
                                color: c.accent,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '等待加载胶卷',
                              style: TextStyle(
                                fontSize: 25,
                                fontWeight: FontWeight.w900,
                                fontFamilyFallback:
                                    ShutterDropPalette.serifFontFallback,
                                color: c.textPrimary,
                                letterSpacing: -0.3,
                                height: 1.22,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '连接相机后可即刻浏览原片缩略图；也可从本机挑照片体验 45 款胶片配方与画框水印。',
                              style: TextStyle(
                                fontSize: 13.5,
                                height: 1.6,
                                color: c.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 18),
                            SizedBox(
                              width: double.infinity,
                              child: WildlightGradientButton(
                                label: '前往连接相机',
                                icon: const Icon(Icons.photo_camera_outlined),
                                tone: c.isDark
                                    ? WildlightButtonTone.ember
                                    : WildlightButtonTone.moss,
                                height: 48,
                                onPressed: widget.onGoConnect,
                              ),
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                key: const Key('btn_open_local_raw'),
                                onPressed: controller.isConnecting
                                    ? null
                                    : () async {
                                        await controller.openLocalMediaFile(
                                          preferGallery: true,
                                        );
                                      },
                                icon: const Icon(
                                  Icons.photo_library_outlined,
                                  size: 18,
                                ),
                                label: const Text('从系统相册选原片'),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Center(
                              child: TextButton.icon(
                                key: const Key('btn_open_local_raw_files'),
                                onPressed: controller.isConnecting
                                    ? null
                                    : () async {
                                        await controller.openLocalMediaFile(
                                          preferGallery: false,
                                        );
                                      },
                                icon: const Icon(
                                  Icons.folder_open_rounded,
                                  size: 15,
                                ),
                                label: const Text('从文件管理选 RAW'),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: c.surfaceElevated,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: c.border),
                              ),
                              child: Text(
                                '支持 NEF · ARW · CR3 · RAF · 3FR · RW2 · ORF · DNG 原片',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: c.textMuted,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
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
          ],
        ),
      );
    }

    final items = controller.filteredMedia;
    final selectedCount = controller.selectedIds.length;
    final isMultiSelectActive = _selectionMode || selectedCount > 0;
    _syncSelectionBarVisibility(isMultiSelectActive);
    final hasMultiStorage = controller.storages.length > 1;
    final isPickedOnly = controller.mediaFilter == MediaFilter.picked;
    final hasActiveFilter = controller.mediaFilter != MediaFilter.all ||
        controller.selectedStorageId != null;
    final cleanModel = formatCleanCameraModel(
      controller.cameraModel,
      controller.activeBrand,
    );

    return ColoredBox(
      color: c.canvas,
      child: Stack(
        children: [
          Column(
            children: [
              // Atmospheric Mist / Volcanic Header Band (Wildlight s05 / s06)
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
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      'FILM ROLL · $cleanModel',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 1.4,
                                        color: ShutterDropPalette.honey,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _ViewModeSegmentedPill(
                                    isContactSheet: _isContactSheetView,
                                    onSelectGrid: () => setState(
                                        () => _isContactSheetView = false),
                                    onSelectContactSheet: () => setState(
                                        () => _isContactSheetView = true),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  Expanded(
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        alignment: Alignment.centerLeft,
                                        child: Text.rich(
                                          TextSpan(
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: Color(0xCCFFF8EA),
                                              fontFeatures: [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                            children: [
                                              TextSpan(
                                                text: '共 ${items.length} 张',
                                                style: const TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w800,
                                                  color: Colors.white,
                                                ),
                                              ),
                                              TextSpan(
                                                text:
                                                    ' · 精选 ${controller.pickedCount} · 已导入 ${controller.completedTransferCount}',
                                              ),
                                            ],
                                          ),
                                          maxLines: 1,
                                          softWrap: false,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    height: 30,
                                    decoration: BoxDecoration(
                                      color: const Color(0x28FFFFFF),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: const Color(0x30FFFFFF),
                                        width: 1,
                                      ),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        InkWell(
                                          key: const Key(
                                              'btn_toggle_select_mode'),
                                          onTap: () => _toggleSelectionMode(
                                              isMultiSelectActive),
                                          child: Container(
                                            height: 30,
                                            alignment: Alignment.center,
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 9),
                                            color: isMultiSelectActive
                                                ? (c.isDark
                                                    ? ShutterDropPalette.ember
                                                    : ShutterDropPalette.amber)
                                                : Colors.transparent,
                                            child: Text(
                                              isMultiSelectActive ? '完成' : '多选',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                                color: isMultiSelectActive
                                                    ? const Color(0xFF1D0700)
                                                    : Colors.white,
                                              ),
                                            ),
                                          ),
                                        ),
                                        Container(
                                          width: 1,
                                          height: 14,
                                          color: const Color(0x2EFFFFFF),
                                        ),
                                        InkWell(
                                          onTap:
                                              controller.selectAllUntransferred,
                                          child: Container(
                                            height: 30,
                                            alignment: Alignment.center,
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8),
                                            child: const Text(
                                              '全选未传',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w600,
                                                color: Color(0xE8FFF8EA),
                                              ),
                                            ),
                                          ),
                                        ),
                                        Container(
                                          width: 1,
                                          height: 14,
                                          color: const Color(0x2EFFFFFF),
                                        ),
                                        Tooltip(
                                          message: '刷新相机列表',
                                          child: InkWell(
                                            onTap: controller.isLoadingMedia
                                                ? null
                                                : controller.reloadMedia,
                                            child: const SizedBox(
                                              width: 30,
                                              height: 30,
                                              child: Icon(
                                                Icons.refresh_rounded,
                                                size: 15,
                                                color: Color(0xE8FFF8EA),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(0, 2, 0, 10),
                          child: EdgeFadeScrollView(
                            padding: const EdgeInsets.only(left: 16),
                            child: Row(
                              children: [
                                if (hasMultiStorage) ...[
                                  _FilterCapsule(
                                    label: '全部存储',
                                    overBand: true,
                                    selected:
                                        controller.selectedStorageId == null,
                                    onTap: () =>
                                        controller.setStorageFilter(null),
                                  ),
                                  ...controller.storages.map(
                                    (storage) => Padding(
                                      padding: const EdgeInsets.only(left: 6),
                                      child: _FilterCapsule(
                                        label: storage.label,
                                        overBand: true,
                                        selected: controller.selectedStorageId ==
                                            storage.id,
                                        onTap: () => controller
                                            .setStorageFilter(storage.id),
                                      ),
                                    ),
                                  ),
                                  Container(
                                    width: 1,
                                    height: 15,
                                    margin: const EdgeInsets.symmetric(
                                        horizontal: 8),
                                    color: const Color(0x38FFFFFF),
                                  ),
                                ],
                                _FilterCapsule(
                                  label: '只看精选',
                                  overBand: true,
                                  icon: isPickedOnly
                                      ? Icons.star_rounded
                                      : Icons.star_outline_rounded,
                                  iconColor: isPickedOnly
                                      ? const Color(0xFF2A1604)
                                      : ShutterDropPalette.honey,
                                  selected: isPickedOnly,
                                  onTap: () => controller.setMediaFilter(
                                    isPickedOnly
                                        ? MediaFilter.all
                                        : MediaFilter.picked,
                                  ),
                                ),
                                ...[
                                  MediaFilter.jpeg,
                                  MediaFilter.raw,
                                  MediaFilter.video,
                                  MediaFilter.untransferred,
                                ].map((f) {
                                  final active = controller.mediaFilter == f;
                                  return Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: _FilterCapsule(
                                      label: _filterLabel(f),
                                      overBand: true,
                                      selected: active,
                                      onTap: () => controller.setMediaFilter(
                                        active ? MediaFilter.all : f,
                                      ),
                                    ),
                                  );
                                }),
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
                    ? Center(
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
                                '当前筛选条件下没有媒体文件',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  color: c.textSecondary,
                                ),
                              ),
                              if (hasActiveFilter) ...[
                                const SizedBox(height: 14),
                                OutlinedButton(
                                  onPressed: () {
                                    controller.setStorageFilter(null);
                                    controller.setMediaFilter(MediaFilter.all);
                                  },
                                  child: const Text('重置筛选'),
                                ),
                              ],
                            ],
                          ),
                        ),
                      )
                    : NotificationListener<ScrollNotification>(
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
                            : GridView.builder(
                                scrollCacheExtent:
                                    ScrollCacheExtent.pixels(100),
                                padding: EdgeInsets.fromLTRB(
                                  12,
                                  10,
                                  12,
                                  selectedCount > 0 || _selectionMode
                                      ? 162
                                      : 98,
                                ),
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  mainAxisSpacing: 8,
                                  crossAxisSpacing: 8,
                                  childAspectRatio: 0.9,
                                ),
                                itemCount: items.length,
                                itemBuilder: (context, index) {
                                  final item = items[index];
                                  return _GalleryTile(
                                    item: item,
                                    controller: controller,
                                    isActive: widget.isActive,
                                    isMultiSelectActive: isMultiSelectActive,
                                    isSelected:
                                        controller.selectedIds.contains(item.id),
                                    isTransferred:
                                        controller.isTransferred(item),
                                    isPicked: controller.isPicked(item),
                                    onTap: isMultiSelectActive
                                        ? () =>
                                            controller.toggleSelection(item.id)
                                        : () => _openPreview(context, item),
                                    onToggleSelect: () =>
                                        controller.toggleSelection(item.id),
                                    onLongPress: () =>
                                        controller.toggleSelection(item.id),
                                    onTogglePick: () =>
                                        controller.togglePick(item),
                                  );
                                },
                              ),
                      ),
          ),
            ],
          ),

          if (selectedCount > 0)
            Positioned(
              left: 14,
              right: 14,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 76),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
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
                        Tooltip(
                          message: '清空已选',
                          child: InkWell(
                            key: const Key('btn_clear_selection'),
                            onTap: _exitSelectionModeAndClear,
                            borderRadius: BorderRadius.circular(10),
                            child: Container(
                              width: 32,
                              height: 32,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: const Color(0x18FFFFFF),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: Color(0xDDFFF8EA),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '已选 $selectedCount 项',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFFFFF8EA),
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                              const Text(
                                '原片直传保存',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: Color(0xAAFFF8EA),
                                ),
                              ),
                            ],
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
                                onTap: () {
                                  final selectedItems = controller.allMedia
                                      .where(
                                        (m) =>
                                            controller.selectedIds.contains(m.id),
                                      )
                                      .toList(growable: false);
                                  _exitSelectionModeAndClear();
                                  widget.onOpenGuestDrop!(selectedItems);
                                },
                                child: Container(
                                  width: 46,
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
                                        size: 18,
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
                          const SizedBox(width: 8),
                        ],
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 120),
                          child: _CompactBatchImportButton(
                            key: const Key('btn_batch_import_originals'),
                            label: '导入 $selectedCount 张',
                            tone: c.isDark
                                ? WildlightButtonTone.ember
                                : WildlightButtonTone.amber,
                            onPressed: () {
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
                                : '多选模式 · 点击照片即可勾选',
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
    showDialog<void>(
      context: context,
      useSafeArea: false,
      builder: (_) => MediaPreviewDialog(
        item: item,
        controller: widget.controller,
        filterController: widget.filterController,
        onQueuedDownload: widget.onStartedTransfer ?? widget.onGoTransfers,
        onOpenGuestDrop: widget.onOpenGuestDrop == null
            ? null
            : (mediaItem) => widget.onOpenGuestDrop!([mediaItem]),
      ),
    );
  }

  String _filterLabel(MediaFilter f) => switch (f) {
        MediaFilter.all => '全部',
        MediaFilter.picked => '只看精选',
        MediaFilter.jpeg => 'JPEG',
        MediaFilter.raw => 'RAW',
        MediaFilter.video => '视频',
        MediaFilter.untransferred => '未导入',
      };
}

class _FilterCapsule extends StatelessWidget {
  const _FilterCapsule({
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

class _GalleryTile extends StatefulWidget {
  const _GalleryTile({
    required this.item,
    required this.controller,
    required this.isActive,
    required this.isMultiSelectActive,
    required this.isSelected,
    required this.isTransferred,
    required this.isPicked,
    required this.onTap,
    required this.onToggleSelect,
    required this.onLongPress,
    required this.onTogglePick,
  });

  final CameraMediaItem item;
  final CameraSessionController controller;
  final bool isActive;
  final bool isMultiSelectActive;
  final bool isSelected;
  final bool isTransferred;
  final bool isPicked;
  final VoidCallback onTap;
  final VoidCallback onToggleSelect;
  final VoidCallback onLongPress;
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
      onLongPress: widget.onLongPress,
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
      height: 30,
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: const Color(0x28FFFFFF),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0x2EFFFFFF)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _seg('网格', !isContactSheet, onSelectGrid,
              const Key('gallery_view_grid')),
          _seg('印样', isContactSheet, onSelectContactSheet,
              const Key('gallery_view_contact_sheet')),
        ],
      ),
    );
  }

  Widget _seg(String text, bool active, VoidCallback onTap, Key key) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      child: Container(
        height: 25,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? const Color(0xFF2C2219) : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 11,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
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
  });

  final String label;
  final WildlightButtonTone tone;
  final VoidCallback onPressed;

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
