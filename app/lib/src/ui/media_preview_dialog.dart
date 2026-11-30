import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../share/exif_watermark_renderer.dart';
import '../state/camera_session_controller.dart';
import '../theme/shutterdrop_theme.dart';

class MediaPreviewDialog extends StatefulWidget {
  const MediaPreviewDialog({
    super.key,
    required this.item,
    required this.controller,
    required this.onQueuedDownload,
  });

  final CameraMediaItem item;
  final CameraSessionController controller;
  final VoidCallback onQueuedDownload;

  @override
  State<MediaPreviewDialog> createState() => _MediaPreviewDialogState();
}

class _MediaPreviewDialogState extends State<MediaPreviewDialog> {
  late Future<InstantPreviewData?> _previewFuture;
  WatermarkStyle _watermarkStyle = WatermarkStyle.classicWhite;
  String? _shareFeedback;

  @override
  void initState() {
    super.initState();
    _previewFuture = widget.controller.fetchInstantPreview(widget.item);
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.controller;
    final sizeMb = (widget.item.sizeBytes / (1024 * 1024)).toStringAsFixed(2);
    final sizeLabel = widget.item.sizeBytes < 1024 * 1024
        ? '${(widget.item.sizeBytes / 1024).toStringAsFixed(0)} KB'
        : '$sizeMb MB';
    final picked = cam.isPicked(widget.item);

    return Dialog(
      backgroundColor: ShutterDropColors.surface,
      insetPadding: const EdgeInsets.all(14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.item.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                      Text(
                        '${widget.item.storageLabel} · $sizeLabel',
                        style: const TextStyle(
                          fontSize: 11,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: picked ? '取消精选' : '标记精选',
                  onPressed: () async {
                    await cam.togglePick(widget.item);
                    if (mounted) setState(() {});
                  },
                  icon: Icon(
                    picked ? Icons.star : Icons.star_border,
                    color: picked
                        ? ShutterDropColors.gold
                        : ShutterDropColors.textSecondary,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 10),

            FutureBuilder<InstantPreviewData?>(
              future: _previewFuture,
              builder: (context, snap) {
                if (snap.connectionState == ConnectionState.waiting) {
                  return Container(
                    height: 210,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: ShutterDropColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const CircularProgressIndicator(),
                  );
                }
                final preview = snap.data;
                if (preview == null) {
                  return Container(
                    height: 180,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: ShutterDropColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Text(
                      '该文件无内嵌预览，可直接导入原文件',
                      style: TextStyle(color: ShutterDropColors.textSecondary),
                    ),
                  );
                }

                final exif = preview.exif ?? widget.item.exif;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    WatermarkPreviewFrame(
                      imageBytes: preview.jpegBytes,
                      style: _watermarkStyle,
                      brand: cam.activeBrand,
                      filename: widget.item.filename,
                      exif: exif,
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _MetaTag(
                          text: preview.sourceLabel,
                          highlight: widget.item.isRaw,
                        ),
                        if (exif?.exposureSummary.isNotEmpty == true)
                          _MetaTag(text: exif!.exposureSummary),
                        if (widget.item.width > 0 && widget.item.height > 0)
                          _MetaTag(
                            text: '${widget.item.width}×${widget.item.height}',
                          ),
                      ],
                    ),
                  ],
                );
              },
            ),

            const SizedBox(height: 12),
            const Text(
              'EXIF 水印相框模板（点击实时切换）',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: ShutterDropColors.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: WatermarkStyle.values.map((style) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      key: Key('wm_${style.name}'),
                      label: Text(style.label),
                      selected: _watermarkStyle == style,
                      onSelected: (_) => setState(() => _watermarkStyle = style),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),

            if (_shareFeedback != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: ShutterDropColors.success.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: ShutterDropColors.success.withValues(alpha: 0.5),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.check_circle_outline,
                      size: 16,
                      color: ShutterDropColors.success,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _shareFeedback!,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('btn_share_watermark'),
                    onPressed: cam.isSharing
                        ? null
                        : () async {
                            try {
                              final msg = await cam.sharePreviewWithWatermark(
                                item: widget.item,
                                style: _watermarkStyle,
                              );
                              if (mounted) {
                                setState(() => _shareFeedback = msg);
                              }
                            } catch (e) {
                              if (mounted) {
                                setState(() => _shareFeedback = '生成分享图失败: $e');
                              }
                            }
                          },
                    icon: const Icon(Icons.ios_share, size: 17),
                    label: Text(cam.isSharing ? '合成中…' : '一键分享'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    key: const Key('btn_download_original'),
                    onPressed: () {
                      cam.enqueueItems([widget.item]);
                      Navigator.of(context).pop();
                      widget.onQueuedDownload();
                    },
                    icon: const Icon(Icons.download_rounded, size: 17),
                    label: Text(
                      '导入 ($sizeLabel)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaTag extends StatelessWidget {
  const _MetaTag({required this.text, this.highlight = false});

  final String text;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: highlight
            ? ShutterDropColors.accent.withValues(alpha: 0.16)
            : ShutterDropColors.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: highlight
              ? ShutterDropColors.accent.withValues(alpha: 0.5)
              : ShutterDropColors.border,
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          color: highlight
              ? ShutterDropColors.accent
              : ShutterDropColors.textPrimary,
          fontWeight: highlight ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }
}
