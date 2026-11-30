import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../share/exif_watermark_renderer.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../state/guest_drop_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'cube_import_dialog.dart';

class MediaPreviewDialog extends StatefulWidget {
  const MediaPreviewDialog({
    super.key,
    required this.item,
    required this.controller,
    required this.filterController,
    required this.guestDropController,
    required this.onQueuedDownload,
    required this.onLaunchGuestDrop,
  });

  final CameraMediaItem item;
  final CameraSessionController controller;
  final FilterLibraryController filterController;
  final GuestDropController guestDropController;
  final VoidCallback onQueuedDownload;
  final VoidCallback onLaunchGuestDrop;

  @override
  State<MediaPreviewDialog> createState() => _MediaPreviewDialogState();
}

class _MediaPreviewDialogState extends State<MediaPreviewDialog> {
  late Future<InstantPreviewData?> _previewFuture;
  WatermarkStyle _watermarkStyle = WatermarkStyle.classicWhite;
  bool _compareOriginal = false;
  String? _shareFeedback;

  @override
  void initState() {
    super.initState();
    _previewFuture = widget.controller.fetchInstantPreview(widget.item);
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.controller;
    final flt = widget.filterController;
    final gd = widget.guestDropController;
    final sizeMb = (widget.item.sizeBytes / (1024 * 1024)).toStringAsFixed(2);
    final sizeLabel = widget.item.sizeBytes < 1024 * 1024
        ? '${(widget.item.sizeBytes / 1024).toStringAsFixed(0)} KB'
        : '$sizeMb MB';
    final picked = cam.isPicked(widget.item);

    return AnimatedBuilder(
      animation: Listenable.merge([cam, flt, gd]),
      builder: (context, _) {
        final activeFilter = flt.activePreset;
        final isTinted = !activeFilter.isIdentity && flt.intensity > 0.001;

        return Dialog(
          backgroundColor: ShutterDropColors.surface,
          insetPadding: const EdgeInsets.all(14),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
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
                          style:
                              TextStyle(color: ShutterDropColors.textSecondary),
                        ),
                      );
                    }

                    final exif = preview.exif ?? widget.item.exif;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        GestureDetector(
                          onLongPressStart: (_) =>
                              setState(() => _compareOriginal = true),
                          onLongPressEnd: (_) =>
                              setState(() => _compareOriginal = false),
                          child: Stack(
                            children: [
                              WatermarkPreviewFrame(
                                imageBytes: preview.jpegBytes,
                                style: _watermarkStyle,
                                brand: cam.activeBrand,
                                filename: widget.item.filename,
                                exif: exif,
                                filterPreset: activeFilter,
                                filterIntensity: flt.intensity,
                                showOriginal: _compareOriginal,
                                crossBrandMatch: flt.crossBrandMatch,
                              ),
                              if (_compareOriginal)
                                Positioned(
                                  top: 8,
                                  left: 8,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.black87,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Text(
                                      '原图对比',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: ShutterDropColors.gold,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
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
                            if (isTinted && !_compareOriginal)
                              _MetaTag(
                                text:
                                    '${activeFilter.name} ${(flt.intensity * 100).round()}%',
                                highlight: true,
                              ),
                            if (activeFilter.sceneTag != null && !_compareOriginal)
                              _MetaTag(text: activeFilter.sceneTag!),
                            if (exif?.exposureSummary.isNotEmpty == true)
                              _MetaTag(text: exif!.exposureSummary),
                            if (widget.item.width > 0 &&
                                widget.item.height > 0)
                              _MetaTag(
                                text:
                                    '${widget.item.width}×${widget.item.height}',
                              ),
                          ],
                        ),
                      ],
                    );
                  },
                ),

                const SizedBox(height: 12),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '多品牌滤镜库（可跨品牌混用 · 长按对比原图）',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                    ),
                    FilterChip(
                      key: const Key('btn_compare_original'),
                      label: const Text('对比原图'),
                      selected: _compareOriginal,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) => setState(() => _compareOriginal = v),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: BuiltInFilterPresets.categories.map((cat) {
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          key: Key('cat_$cat'),
                          label: Text(cat),
                          visualDensity: VisualDensity.compact,
                          selected: flt.selectedCategory == cat,
                          onSelected: (_) => flt.setSelectedCategory(cat),
                        ),
                      );
                    }).toList(growable: false),
                  ),
                ),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ...flt.filteredPresets.map((preset) {
                        return Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            key: Key('flt_${preset.id}'),
                            label: Text(preset.name),
                            selected: activeFilter.id == preset.id,
                            onSelected: (_) => flt.selectPreset(preset.id),
                          ),
                        );
                      }),
                      ActionChip(
                        key: const Key('btn_import_cube_in_preview'),
                        avatar: const Icon(Icons.add, size: 15),
                        label: const Text('导入 .NP3/.xmp/.cube'),
                        onPressed: () {
                          showDialog<String?>(
                            context: context,
                            builder: (_) =>
                                CubeImportDialog(filterController: flt),
                          );
                        },
                      ),
                    ],
                  ),
                ),

                if (activeFilter.sourceBrand != null &&
                    cam.activeBrand != CameraBrand.generic &&
                    activeFilter.sourceBrand != cam.activeBrand) ...[
                  const SizedBox(height: 8),
                  Container(
                    key: const Key('cross_brand_banner'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: ShutterDropColors.cyan.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: ShutterDropColors.cyan.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.auto_fix_high,
                          size: 16,
                          color: ShutterDropColors.cyan,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '跨品牌混用 · ${cam.activeBrand.englishName} → ${activeFilter.sourceBrand!.englishName}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: ShutterDropColors.cyan,
                                ),
                              ),
                              Text(
                                flt.crossBrandMatch
                                    ? CrossBrandColorProfile.describeCompatibility(
                                        sourceBrand: cam.activeBrand,
                                        targetBrand: activeFilter.sourceBrand!,
                                      )
                                    : '已关闭底色校准，直接套用目标品牌曲线',
                                style: const TextStyle(
                                  fontSize: 10,
                                  color: ShutterDropColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          key: const Key('switch_cross_brand_match'),
                          value: flt.crossBrandMatch,
                          onChanged: flt.setCrossBrandMatch,
                        ),
                      ],
                    ),
                  ),
                ],

                if (!activeFilter.isIdentity) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Text(
                        '滤镜强度',
                        style: TextStyle(
                          fontSize: 11,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          key: const Key('slider_filter_intensity'),
                          value: flt.intensity,
                          min: 0.0,
                          max: 1.0,
                          divisions: 20,
                          onChanged: flt.setIntensity,
                        ),
                      ),
                      Text(
                        '${(flt.intensity * 100).round()}%',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ],

                const SizedBox(height: 8),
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
                          onSelected: (_) =>
                              setState(() => _watermarkStyle = style),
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
                      child: FilledButton.tonalIcon(
                        key: const Key('btn_preview_guest_drop'),
                        onPressed: gd.isBusy
                            ? null
                            : () async {
                                final nav = Navigator.of(context);
                                final ok = await gd.startDropFromMedia(
                                  items: [widget.item],
                                  cam: cam,
                                  filters: flt,
                                  watermarkStyleOverride: _watermarkStyle,
                                );
                                if (!mounted) return;
                                if (ok) {
                                  nav.pop();
                                  widget.onLaunchGuestDrop();
                                } else {
                                  setState(
                                    () => _shareFeedback =
                                        gd.lastError ?? '生成扫码取图失败',
                                  );
                                }
                              },
                        icon: const Icon(Icons.qr_code_2, size: 17),
                        label: Text(gd.isBusy ? '生成中…' : '扫码送路人'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('btn_share_watermark'),
                        onPressed: cam.isSharing
                            ? null
                            : () async {
                                try {
                                  final msg =
                                      await cam.sharePreviewWithWatermark(
                                    item: widget.item,
                                    style: _watermarkStyle,
                                    filterPreset: flt.exportPreset,
                                    filterIntensity: flt.intensity,
                                    crossBrandMatch: flt.crossBrandMatch,
                                  );
                                  if (mounted) {
                                    setState(() => _shareFeedback = msg);
                                  }
                                } catch (e) {
                                  if (mounted) {
                                    setState(
                                      () => _shareFeedback = '生成分享图失败: $e',
                                    );
                                  }
                                }
                              },
                        icon: const Icon(Icons.ios_share, size: 17),
                        label: Text(cam.isSharing ? '合成中…' : '一键分享'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('btn_export_graded'),
                        onPressed: cam.isSharing
                            ? null
                            : () async {
                                try {
                                  final msg =
                                      await cam.saveFilteredExportToGallery(
                                    item: widget.item,
                                    style: _watermarkStyle,
                                    filterPreset: flt.exportPreset,
                                    filterIntensity: flt.intensity,
                                    crossBrandMatch: flt.crossBrandMatch,
                                  );
                                  if (mounted) {
                                    setState(() => _shareFeedback = msg);
                                  }
                                } catch (e) {
                                  if (mounted) {
                                    setState(
                                      () => _shareFeedback = '导出成片失败: $e',
                                    );
                                  }
                                }
                              },
                        icon: const Icon(Icons.auto_awesome, size: 17),
                        label: const Text('导出成片'),
                      ),
                    ),
                    const SizedBox(width: 8),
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
      },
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
