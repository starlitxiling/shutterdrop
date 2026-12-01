import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../config/app_build_config.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../state/guest_drop_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'media_preview_dialog.dart';

class GalleryScreen extends StatelessWidget {
  const GalleryScreen({
    super.key,
    required this.controller,
    required this.filterController,
    required this.guestDropController,
    required this.onGoConnect,
    required this.onGoGuestDrop,
    required this.onGoTransfers,
  });

  final CameraSessionController controller;
  final FilterLibraryController filterController;
  final GuestDropController guestDropController;
  final VoidCallback onGoConnect;
  final VoidCallback onGoGuestDrop;
  final VoidCallback onGoTransfers;

  @override
  Widget build(BuildContext context) {
    if (!controller.isConnected) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.photo_camera_back_outlined,
                size: 56,
                color: ShutterDropColors.textSecondary,
              ),
              const SizedBox(height: 12),
              const Text(
                '尚未连接到任何相机',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                AppBuildConfig.enableDemoSim
                    ? '请通过 USB-C、Wi-Fi、FTP 接收端或五品牌虚拟相机加载照片。'
                    : '请通过 USB-C、Wi-Fi 或 FTP 接收端加载相机照片。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: ShutterDropColors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: onGoConnect,
                icon: const Icon(Icons.cable),
                label: const Text('前往连接相机'),
              ),
            ],
          ),
        ),
      );
    }

    final items = controller.filteredMedia;
    final selectedCount = controller.selectedIds.length;
    final brandColor = ShutterDropColors.forBrand(controller.activeBrand);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('全部存储'),
                  selected: controller.selectedStorageId == null,
                  onSelected: (_) => controller.setStorageFilter(null),
                ),
                ...controller.storages.map(
                  (storage) => Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ChoiceChip(
                      label: Text(storage.label),
                      selected: controller.selectedStorageId == storage.id,
                      onSelected: (_) => controller.setStorageFilter(storage.id),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ...MediaFilter.values.map(
                  (f) => Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: FilterChip(
                      label: Text(_filterLabel(f)),
                      selected: controller.mediaFilter == f,
                      onSelected: (_) => controller.setMediaFilter(f),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),

        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '共 ${items.length} 项 · 精选 ${controller.pickedCount} · 已导入 ${controller.completedTransferCount}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: controller.selectAllUntransferred,
                icon: const Icon(Icons.select_all, size: 16),
                label: const Text('全选未传', style: TextStyle(fontSize: 12)),
              ),
              IconButton(
                tooltip: '刷新相机列表',
                onPressed:
                    controller.isLoadingMedia ? null : controller.reloadMedia,
                icon: const Icon(Icons.refresh, size: 18),
              ),
            ],
          ),
        ),

        Expanded(
          child: controller.isLoadingMedia
              ? const Center(child: CircularProgressIndicator())
              : items.isEmpty
                  ? const Center(
                      child: Text(
                        '当前筛选条件下没有媒体文件',
                        style: TextStyle(
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                    )
                  : GridView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 88),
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
                          brandColor: brandColor,
                          isSelected: controller.selectedIds.contains(item.id),
                          isTransferred: controller.isTransferred(item),
                          isPicked: controller.isPicked(item),
                          onTap: () => _openPreview(context, item),
                          onLongPress: () => controller.toggleSelection(item.id),
                          onTogglePick: () => controller.togglePick(item),
                        );
                      },
                    ),
        ),

        if (selectedCount > 0)
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              decoration: const BoxDecoration(
                color: ShutterDropColors.surface,
                border: Border(
                  top: BorderSide(color: ShutterDropColors.border),
                ),
              ),
              child: Row(
                children: [
                  Text(
                    '已选 $selectedCount 项',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: controller.clearSelection,
                    child: const Text('清空'),
                  ),
                  const Spacer(),
                  OutlinedButton.icon(
                    key: const Key('btn_batch_guest_drop'),
                    onPressed: guestDropController.isBusy
                        ? null
                        : () async {
                            final chosen = items
                                .where(
                                  (m) => controller.selectedIds.contains(m.id),
                                )
                                .toList(growable: false);
                            final ok = await guestDropController.startDropFromMedia(
                              items: chosen,
                              cam: controller,
                              filters: filterController,
                            );
                            if (ok) {
                              controller.clearSelection();
                              onGoGuestDrop();
                            }
                          },
                    icon: const Icon(Icons.qr_code_2, size: 17),
                    label: Text('扫码送图 ($selectedCount)'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: () {
                      controller.enqueueSelected();
                      onGoTransfers();
                    },
                    icon: const Icon(Icons.bolt),
                    label: Text('极速导入 ($selectedCount)'),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  void _openPreview(BuildContext context, CameraMediaItem item) {
    showDialog<void>(
      context: context,
      builder: (_) => MediaPreviewDialog(
        item: item,
        controller: controller,
        filterController: filterController,
        guestDropController: guestDropController,
        onQueuedDownload: onGoTransfers,
        onLaunchGuestDrop: onGoGuestDrop,
      ),
    );
  }

  String _filterLabel(MediaFilter f) => switch (f) {
        MediaFilter.all => '全部类型',
        MediaFilter.picked => '精选 ★',
        MediaFilter.jpeg => 'JPEG',
        MediaFilter.raw => 'RAW',
        MediaFilter.video => '视频',
        MediaFilter.untransferred => '未导入',
      };
}

class _GalleryTile extends StatefulWidget {
  const _GalleryTile({
    required this.item,
    required this.controller,
    required this.brandColor,
    required this.isSelected,
    required this.isTransferred,
    required this.isPicked,
    required this.onTap,
    required this.onLongPress,
    required this.onTogglePick,
  });

  final CameraMediaItem item;
  final CameraSessionController controller;
  final Color brandColor;
  final bool isSelected;
  final bool isTransferred;
  final bool isPicked;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onTogglePick;

  @override
  State<_GalleryTile> createState() => _GalleryTileState();
}

class _GalleryTileState extends State<_GalleryTile> {
  @override
  void initState() {
    super.initState();
    widget.controller.ensureThumbnail(widget.item.id);
  }

  @override
  void didUpdateWidget(covariant _GalleryTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      widget.controller.ensureThumbnail(widget.item.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final thumb = widget.controller.cachedThumbnail(widget.item.id);

    return GestureDetector(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: Container(
        decoration: BoxDecoration(
          color: ShutterDropColors.surfaceElevated,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: widget.isSelected
                ? widget.brandColor
                : ShutterDropColors.border,
            width: widget.isSelected ? 2.2 : 1,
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
                  color: ShutterDropColors.textSecondary,
                ),
              ),

            // Top badges: format + star pick button
            Positioned(
              top: 5,
              left: 5,
              right: 5,
              child: Row(
                children: [
                  _TinyPill(
                    text: widget.item.formatTag,
                    color: widget.item.isRaw
                        ? widget.brandColor
                        : widget.item.mediaKind == MediaKind.video
                            ? ShutterDropColors.cyan
                            : Colors.black87,
                    textColor: widget.item.isRaw ||
                            widget.item.mediaKind == MediaKind.video
                        ? Colors.black
                        : Colors.white,
                  ),
                  const Spacer(),
                  GestureDetector(
                    onTap: widget.onTogglePick,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Icon(
                        widget.isPicked ? Icons.star : Icons.star_border,
                        size: 14,
                        color: widget.isPicked
                            ? ShutterDropColors.gold
                            : Colors.white70,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Bottom gradient + filename
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(6, 12, 6, 5),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black87],
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.item.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (widget.isTransferred)
                      const Icon(
                        Icons.verified,
                        size: 13,
                        color: ShutterDropColors.success,
                      ),
                  ],
                ),
              ),
            ),

            if (widget.isSelected)
              Positioned(
                bottom: 24,
                right: 5,
                child: CircleAvatar(
                  radius: 10,
                  backgroundColor: widget.brandColor,
                  child: const Icon(
                    Icons.check,
                    size: 13,
                    color: Colors.black,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TinyPill extends StatelessWidget {
  const _TinyPill({
    required this.text,
    required this.color,
    required this.textColor,
  });

  final String text;
  final Color color;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w800,
          color: textColor,
        ),
      ),
    );
  }
}
