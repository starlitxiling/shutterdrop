import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:nikon_ptp/nikon_ptp.dart';

import '../state/camera_session_controller.dart';
import '../theme/zbridge_theme.dart';
import 'media_preview_dialog.dart';

class GalleryScreen extends StatelessWidget {
  const GalleryScreen({
    super.key,
    required this.controller,
    required this.onOpenConnectTab,
    required this.onOpenTransfersTab,
  });

  final CameraSessionController controller;
  final VoidCallback onOpenConnectTab;
  final VoidCallback onOpenTransfersTab;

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
                color: ZBridgeColors.textSecondary,
              ),
              const SizedBox(height: 14),
              const Text(
                '尚未连接相机',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                '请先通过 USB-C、Wi-Fi PTP/IP 或 Z5 虚拟相机建立连接',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: ZBridgeColors.textSecondary),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: onOpenConnectTab,
                style: FilledButton.styleFrom(
                  backgroundColor: ZBridgeColors.accent,
                  foregroundColor: const Color(0xFF141108),
                ),
                child: const Text('前往连接相机'),
              ),
            ],
          ),
        ),
      );
    }

    final items = controller.filteredMedia;
    final selectedCount = controller.selectedHandles.length;

    return Stack(
      children: [
        Column(
          children: [
            _SlotAndFilterHeader(controller: controller),
            Expanded(
              child: controller.isLoadingMedia
                  ? const Center(child: CircularProgressIndicator())
                  : items.isEmpty
                      ? const Center(
                          child: Text(
                            '当前筛选条件下没有照片或视频',
                            style: TextStyle(color: ZBridgeColors.textSecondary),
                          ),
                        )
                      : LayoutBuilder(
                          builder: (context, constraints) {
                            final cols = constraints.maxWidth >= 720 ? 5 : 3;
                            return GridView.builder(
                              padding: EdgeInsets.fromLTRB(
                                12,
                                8,
                                12,
                                selectedCount > 0 ? 84 : 16,
                              ),
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: cols,
                                mainAxisSpacing: 8,
                                crossAxisSpacing: 8,
                                childAspectRatio: 0.92,
                              ),
                              itemCount: items.length,
                              itemBuilder: (context, idx) {
                                final item = items[idx];
                                return _MediaGridTile(
                                  controller: controller,
                                  item: item,
                                  onTap: () {
                                    if (selectedCount > 0) {
                                      controller.toggleSelection(item.handle);
                                    } else {
                                      showMediaPreviewDialog(
                                        context: context,
                                        controller: controller,
                                        item: item,
                                        onDownloadTriggered: onOpenTransfersTab,
                                      );
                                    }
                                  },
                                  onLongPress: () =>
                                      controller.toggleSelection(item.handle),
                                );
                              },
                            );
                          },
                        ),
            ),
          ],
        ),
        if (selectedCount > 0)
          Positioned(
            left: 16,
            right: 16,
            bottom: 12,
            child: Material(
              elevation: 8,
              borderRadius: BorderRadius.circular(16),
              color: ZBridgeColors.surfaceElevated,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: ZBridgeColors.accent.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  children: [
                    TextButton(
                      onPressed: controller.selectAllUntransferred,
                      child: const Text('全选未传'),
                    ),
                    TextButton(
                      onPressed: controller.clearSelection,
                      child: const Text('取消'),
                    ),
                    const Spacer(),
                    FilledButton.icon(
                      key: const ValueKey('btn_batch_download'),
                      onPressed: () {
                        controller.enqueueSelected();
                        onOpenTransfersTab();
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: ZBridgeColors.accent,
                        foregroundColor: const Color(0xFF141108),
                      ),
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: Text('极速下载 ($selectedCount)'),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _SlotAndFilterHeader extends StatelessWidget {
  const _SlotAndFilterHeader({required this.controller});
  final CameraSessionController controller;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: ZBridgeColors.border)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: SegmentedButton<int?>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment<int?>(value: null, label: Text('全部卡槽')),
                    ButtonSegment<int?>(value: 1, label: Text('卡槽 1')),
                    ButtonSegment<int?>(value: 2, label: Text('卡槽 2')),
                  ],
                  selected: {controller.selectedSlot},
                  onSelectionChanged: (s) => controller.setSlotFilter(s.first),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: '全选未传',
                onPressed: controller.selectAllUntransferred,
                icon: const Icon(Icons.done_all_rounded, size: 20),
              ),
              IconButton(
                tooltip: '刷新列表',
                onPressed: controller.reloadMedia,
                icon: const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _filterChip('全部', MediaFilter.all),
                _filterChip('JPEG', MediaFilter.jpeg),
                _filterChip('NEF RAW', MediaFilter.raw),
                _filterChip('视频', MediaFilter.video),
                _filterChip('仅未传', MediaFilter.untransferred),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(String label, MediaFilter filter) {
    final selected = controller.mediaFilter == filter;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => controller.setMediaFilter(filter),
      ),
    );
  }
}

class _MediaGridTile extends StatefulWidget {
  const _MediaGridTile({
    required this.controller,
    required this.item,
    required this.onTap,
    required this.onLongPress,
  });

  final CameraSessionController controller;
  final CameraMediaItem item;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<_MediaGridTile> createState() => _MediaGridTileState();
}

class _MediaGridTileState extends State<_MediaGridTile> {
  @override
  void initState() {
    super.initState();
    widget.controller.ensureThumbnail(widget.item.handle);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final thumb = widget.controller.cachedThumbnail(item.handle);
    final selected = widget.controller.selectedHandles.contains(item.handle);
    final transferred = widget.controller.isTransferred(item);

    return GestureDetector(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          color: ZBridgeColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? ZBridgeColors.accent : ZBridgeColors.border,
            width: selected ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (thumb != null)
              Image.memory(
                Uint8List.fromList(thumb),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, __, ___) => _PlaceholderThumb(item: item),
              )
            else
              _PlaceholderThumb(item: item),
            Positioned(
              left: 6,
              top: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  item.extensionLabel,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: item.mediaKind == MediaKind.raw
                        ? ZBridgeColors.accent
                        : ZBridgeColors.textPrimary,
                  ),
                ),
              ),
            ),
            Positioned(
              right: 6,
              top: 6,
              child: InkWell(
                onTap: () => widget.controller.toggleSelection(item.handle),
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: selected
                        ? ZBridgeColors.accent
                        : Colors.black.withValues(alpha: 0.55),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white70, width: 1.2),
                  ),
                  child: selected
                      ? const Icon(Icons.check, size: 14, color: Color(0xFF141108))
                      : null,
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                color: Colors.black.withValues(alpha: 0.72),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10),
                      ),
                    ),
                    if (transferred)
                      const Icon(
                        Icons.verified_rounded,
                        size: 13,
                        color: ZBridgeColors.success,
                      )
                    else
                      Text(
                        'S${item.slotNumber}',
                        style: const TextStyle(
                          fontSize: 10,
                          color: ZBridgeColors.textSecondary,
                        ),
                      ),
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

class _PlaceholderThumb extends StatelessWidget {
  const _PlaceholderThumb({required this.item});
  final CameraMediaItem item;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: ZBridgeColors.surfaceElevated,
      child: Center(
        child: Icon(
          item.mediaKind == MediaKind.video
              ? Icons.videocam_rounded
              : Icons.image_outlined,
          color: ZBridgeColors.textSecondary,
          size: 28,
        ),
      ),
    );
  }
}
