import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:nikon_ptp/nikon_ptp.dart';

import '../state/camera_session_controller.dart';
import '../theme/zbridge_theme.dart';

Future<void> showMediaPreviewDialog({
  required BuildContext context,
  required CameraSessionController controller,
  required CameraMediaItem item,
  required VoidCallback onDownloadTriggered,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _MediaPreviewDialog(
      controller: controller,
      item: item,
      onDownloadTriggered: onDownloadTriggered,
    ),
  );
}

class _MediaPreviewDialog extends StatefulWidget {
  const _MediaPreviewDialog({
    required this.controller,
    required this.item,
    required this.onDownloadTriggered,
  });

  final CameraSessionController controller;
  final CameraMediaItem item;
  final VoidCallback onDownloadTriggered;

  @override
  State<_MediaPreviewDialog> createState() => _MediaPreviewDialogState();
}

class _MediaPreviewDialogState extends State<_MediaPreviewDialog> {
  late final Future<Uint8List?> _previewFuture;

  @override
  void initState() {
    super.initState();
    _previewFuture = widget.controller.fetchLargePreview(widget.item.handle);
  }

  String _formatSize(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final cached = widget.controller.cachedThumbnail(item.handle);

    return Dialog(
      backgroundColor: ZBridgeColors.surface,
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: ZBridgeColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.filename,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AspectRatio(
                aspectRatio: 4 / 3,
                child: FutureBuilder<Uint8List?>(
                  future: _previewFuture,
                  builder: (context, snap) {
                    final bytes = snap.data ?? cached;
                    if (bytes == null) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    return Image.memory(
                      bytes,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _MetaChip(label: item.extensionLabel),
                _MetaChip(label: _formatSize(item.sizeBytes)),
                _MetaChip(label: '卡槽 ${item.slotNumber}'),
                if (item.width > 0 && item.height > 0)
                  _MetaChip(label: '${item.width}×${item.height}'),
              ],
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('btn_single_download'),
                onPressed: () {
                  widget.controller.enqueueItems([item]);
                  Navigator.of(context).pop();
                  widget.onDownloadTriggered();
                },
                style: FilledButton.styleFrom(
                  backgroundColor: ZBridgeColors.accent,
                  foregroundColor: const Color(0xFF141108),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                icon: const Icon(Icons.bolt_rounded),
                label: Text('极速导入原文件 (${_formatSize(item.sizeBytes)})'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: ZBridgeColors.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: ZBridgeColors.border),
      ),
      child: Text(
        label,
        style: const TextStyle(fontSize: 12, color: ZBridgeColors.textPrimary),
      ),
    );
  }
}
