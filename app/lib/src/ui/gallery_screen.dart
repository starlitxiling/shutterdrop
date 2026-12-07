import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../config/app_build_config.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../state/guest_drop_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'media_preview_dialog.dart';

class GalleryScreen extends StatefulWidget {
  const GalleryScreen({
    super.key,
    required this.controller,
    required this.filterController,
    required this.guestDropController,
    required this.onGoConnect,
    required this.onGoGuestDrop,
    required this.onGoTransfers,
    this.isActive = true,
  });

  final CameraSessionController controller;
  final FilterLibraryController filterController;
  final GuestDropController guestDropController;
  final VoidCallback onGoConnect;
  final VoidCallback onGoGuestDrop;
  final VoidCallback onGoTransfers;
  final bool isActive;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  bool _selectionMode = false;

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
    final controller = widget.controller;
    final filterController = widget.filterController;
    final guestDropController = widget.guestDropController;
    if (!controller.isConnected) {
      return ColoredBox(
        color: ShutterDropColors.canvas,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 68,
                    height: 68,
                    decoration: BoxDecoration(
                      color: ShutterDropColors.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: ShutterDropColors.border),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x0A1E1D1B),
                          blurRadius: 14,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.photo_camera_back_outlined,
                      size: 30,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    '尚未连接到相机',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: ShutterDropColors.textPrimary,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    AppBuildConfig.enableDemoSim
                        ? '通过 USB-C、Wi-Fi、FTP 接收端或五品牌虚拟相机加载照片，即可快速预览、调色与扫码送图。'
                        : '通过 USB-C、Wi-Fi 或 FTP 接收端连接相机后，照片将同步显示在这里。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.65,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 22),
                  FilledButton.icon(
                    onPressed: widget.onGoConnect,
                    icon: const Icon(Icons.cable_rounded, size: 18),
                    label: const Text('前往连接相机'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    key: const Key('btn_open_local_raw'),
                    onPressed: controller.isConnecting
                        ? null
                        : () async {
                            await controller.openLocalMediaFile(
                              preferGallery: true,
                            );
                          },
                    icon: const Icon(Icons.photo_library_outlined, size: 18),
                    label: const Text('打开系统相册选原片'),
                  ),
                  const SizedBox(height: 4),
                  TextButton.icon(
                    key: const Key('btn_open_local_raw_files'),
                    onPressed: controller.isConnecting
                        ? null
                        : () async {
                            await controller.openLocalMediaFile(
                              preferGallery: false,
                            );
                          },
                    icon: const Icon(Icons.folder_open_rounded, size: 15),
                    label: const Text('从文件管理选 RAW'),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '支持 NEF / ARW / CR3 / RAF / 3FR / RW2 / ORF / DNG 等',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.5,
                      color: ShutterDropColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final items = controller.filteredMedia;
    final selectedCount = controller.selectedIds.length;
    final isMultiSelectActive = _selectionMode || selectedCount > 0;
    final hasMultiStorage = controller.storages.length > 1;
    final isPickedOnly = controller.mediaFilter == MediaFilter.picked;
    final hasActiveFilter = controller.mediaFilter != MediaFilter.all ||
        controller.selectedStorageId != null;

    return ColoredBox(
      color: ShutterDropColors.canvas,
      child: Column(
        children: [
          // Quiet top summary & quick actions toolbar
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 2),
            child: Row(
              children: [
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      style: const TextStyle(
                        fontSize: 12,
                        color: ShutterDropColors.textSecondary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                      children: [
                        TextSpan(
                          text: '共 ${items.length} 项',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: ShutterDropColors.textPrimary,
                          ),
                        ),
                        TextSpan(
                          text:
                              '  ·  精选 ${controller.pickedCount}  ·  已导入 ${controller.completedTransferCount}',
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: const Key('btn_toggle_select_mode'),
                    onTap: () => _toggleSelectionMode(isMultiSelectActive),
                    borderRadius: BorderRadius.circular(9999),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: isMultiSelectActive
                            ? ShutterDropColors.ink
                            : ShutterDropColors.surface,
                        borderRadius: BorderRadius.circular(9999),
                        border: Border.all(
                          color: isMultiSelectActive
                              ? ShutterDropColors.ink
                              : ShutterDropColors.borderStrong,
                        ),
                      ),
                      child: Text(
                        isMultiSelectActive ? '完成' : '多选',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: isMultiSelectActive
                              ? Colors.white
                              : ShutterDropColors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                TextButton(
                  onPressed: controller.selectAllUntransferred,
                  style: TextButton.styleFrom(
                    foregroundColor: ShutterDropColors.textSecondary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    '全选未传',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                ),
                IconButton(
                  tooltip: '刷新相机列表',
                  onPressed:
                      controller.isLoadingMedia ? null : controller.reloadMedia,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  color: ShutterDropColors.textSecondary,
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),

          // Filter strip: storage pills ONLY when storages.length > 1, plus '只看精选' and quiet type filters
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  if (hasMultiStorage) ...[
                    _FilterCapsule(
                      label: '全部存储',
                      selected: controller.selectedStorageId == null,
                      onTap: () => controller.setStorageFilter(null),
                    ),
                    ...controller.storages.map(
                      (storage) => Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: _FilterCapsule(
                          label: storage.label,
                          selected: controller.selectedStorageId == storage.id,
                          onTap: () => controller.setStorageFilter(storage.id),
                        ),
                      ),
                    ),
                    Container(
                      width: 1,
                      height: 16,
                      margin: const EdgeInsets.symmetric(horizontal: 10),
                      color: ShutterDropColors.borderStrong,
                    ),
                  ],
                  _FilterCapsule(
                    label: '只看精选',
                    icon: isPickedOnly
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    iconColor: isPickedOnly
                        ? const Color(0xFFF3CA73)
                        : ShutterDropColors.gold,
                    selected: isPickedOnly,
                    onTap: () => controller.setMediaFilter(
                      isPickedOnly ? MediaFilter.all : MediaFilter.picked,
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

          if (controller.statusError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: ShutterDropColors.dangerSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: ShutterDropColors.danger.withValues(alpha: 0.25),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      size: 16,
                      color: ShutterDropColors.danger,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        controller.statusError!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: ShutterDropColors.danger,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: controller.isLoadingMedia
                          ? null
                          : controller.reloadMedia,
                      style: TextButton.styleFrom(
                        foregroundColor: ShutterDropColors.danger,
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

          const Divider(height: 1, thickness: 1, color: ShutterDropColors.border),

          Expanded(
            child: controller.isLoadingMedia
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: ShutterDropColors.ink,
                          ),
                        ),
                        SizedBox(height: 12),
                        Text(
                          '正在加载相机相册…',
                          style: TextStyle(
                            fontSize: 13,
                            color: ShutterDropColors.textSecondary,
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
                              const Icon(
                                Icons.photo_library_outlined,
                                size: 36,
                                color: ShutterDropColors.textMuted,
                              ),
                              const SizedBox(height: 10),
                              const Text(
                                '当前筛选条件下没有媒体文件',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  color: ShutterDropColors.textSecondary,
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
                        child: GridView.builder(
                          scrollCacheExtent: ScrollCacheExtent.pixels(100),
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 96),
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
                              isSelected:
                                  controller.selectedIds.contains(item.id),
                              isTransferred: controller.isTransferred(item),
                              isPicked: controller.isPicked(item),
                              onTap: isMultiSelectActive
                                  ? () => controller.toggleSelection(item.id)
                                  : () => _openPreview(context, item),
                              onToggleSelect: () =>
                                  controller.toggleSelection(item.id),
                              onLongPress: () =>
                                  controller.toggleSelection(item.id),
                              onTogglePick: () => controller.togglePick(item),
                            );
                          },
                        ),
                      ),
          ),

          if (selectedCount > 0)
            SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                decoration: const BoxDecoration(
                  color: ShutterDropColors.surface,
                  border: Border(
                    top: BorderSide(color: ShutterDropColors.border),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Color(0x0D1E1D1B),
                      blurRadius: 16,
                      offset: Offset(0, -4),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Text(
                      '已选 $selectedCount 项',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: ShutterDropColors.textPrimary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 4),
                    TextButton(
                      onPressed: _exitSelectionModeAndClear,
                      style: TextButton.styleFrom(
                        foregroundColor: ShutterDropColors.textSecondary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        minimumSize: Size.zero,
                      ),
                      child: const Text('清空', style: TextStyle(fontSize: 12)),
                    ),
                    const Spacer(),
                    OutlinedButton(
                      onPressed: () {
                        controller.enqueueSelected();
                        if (_selectionMode) {
                          setState(() => _selectionMode = false);
                        }
                        widget.onGoTransfers();
                      },
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                      ),
                      child: const Text('导入原图'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      key: const Key('btn_batch_guest_drop'),
                      onPressed: guestDropController.isBusy
                          ? null
                          : () async {
                              final messenger = ScaffoldMessenger.maybeOf(
                                context,
                              );
                              final chosen = items
                                  .where(
                                    (m) =>
                                        controller.selectedIds.contains(m.id),
                                  )
                                  .toList(growable: false);
                              final ok =
                                  await guestDropController.startDropFromMedia(
                                items: chosen,
                                cam: controller,
                                filters: filterController,
                              );
                              if (!mounted) return;
                              if (ok) {
                                _exitSelectionModeAndClear();
                                widget.onGoGuestDrop();
                              } else {
                                messenger?.showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      guestDropController.lastError ??
                                          '生成扫码取图失败',
                                    ),
                                  ),
                                );
                              }
                            },
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                      ),
                      icon: const Icon(Icons.qr_code_2_rounded, size: 16),
                      label: Text(
                        guestDropController.isBusy ? '生成中…' : '扫码送图',
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (_selectionMode)
            SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                decoration: const BoxDecoration(
                  color: ShutterDropColors.surface,
                  border: Border(
                    top: BorderSide(color: ShutterDropColors.border),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.check_box_outlined,
                      size: 16,
                      color: ShutterDropColors.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '多选模式 · 点击照片即可勾选',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _exitSelectionModeAndClear,
                      style: TextButton.styleFrom(
                        foregroundColor: ShutterDropColors.ink,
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
                          fontWeight: FontWeight.w600,
                        ),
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

  void _openPreview(BuildContext context, CameraMediaItem item) {
    showDialog<void>(
      context: context,
      builder: (_) => MediaPreviewDialog(
        item: item,
        controller: widget.controller,
        filterController: widget.filterController,
        guestDropController: widget.guestDropController,
        onQueuedDownload: widget.onGoTransfers,
        onLaunchGuestDrop: widget.onGoGuestDrop,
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
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? ShutterDropColors.ink
                : ShutterDropColors.surface,
            borderRadius: BorderRadius.circular(9999),
            border: Border.all(
              color: selected
                  ? ShutterDropColors.ink
                  : ShutterDropColors.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 13,
                  color: iconColor ??
                      (selected
                          ? Colors.white
                          : ShutterDropColors.textSecondary),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected
                      ? Colors.white
                      : ShutterDropColors.textPrimary,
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
    final thumb = widget.controller.cachedThumbnail(widget.item.id);

    return GestureDetector(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        decoration: BoxDecoration(
          color: ShutterDropColors.surfaceElevated,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: widget.isSelected
                ? ShutterDropColors.ink
                : ShutterDropColors.border,
            width: widget.isSelected ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (thumb != null)
              Image.memory(thumb, fit: BoxFit.cover, gaplessPlayback: true)
            else
              const Center(
                child: Icon(
                  Icons.image_outlined,
                  size: 22,
                  color: ShutterDropColors.textMuted,
                ),
              ),

            if (widget.isSelected)
              const Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(color: Color(0x261E1D1B)),
                ),
              ),

            // Always-visible top-left checkbox inside a generous 40x40 corner tap zone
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
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: widget.isSelected
                              ? ShutterDropColors.ink
                              : const Color(0x521E1D1B),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: widget.isSelected
                                ? Colors.white.withValues(alpha: 0.95)
                                : Colors.white.withValues(alpha: 0.92),
                            width: 1.6,
                          ),
                        ),
                        child: widget.isSelected
                            ? const Icon(
                                Icons.check_rounded,
                                size: 14,
                                color: Colors.white,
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
                        ? const Color(0x991E1D1B)
                        : const Color(0x521E1D1B),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    widget.isPicked
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    size: 13,
                    color: widget.isPicked
                        ? const Color(0xFFF3CA73)
                        : Colors.white.withValues(alpha: 0.85),
                  ),
                ),
              ),
            ),

            // Bottom restrained dark-scrim with format pill & filename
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
                      Color(0xC21E1D1B),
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
                            ? const Color(0xD9C85A32)
                            : const Color(0x47FFFFFF),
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
                      const Icon(
                        Icons.check_circle_rounded,
                        size: 12,
                        color: Color(0xFF86E3AE),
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
