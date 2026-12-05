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
  WatermarkStyle _watermarkStyle = WatermarkStyle.none;
  bool _compareOriginal = false;
  String? _shareFeedback;
  bool _shareFeedbackIsError = false;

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
        final showCrossBrandBanner = activeFilter.sourceBrand != null &&
            cam.activeBrand != CameraBrand.generic &&
            activeFilter.sourceBrand != cam.activeBrand;

        return Dialog(
          backgroundColor: ShutterDropColors.surface,
          surfaceTintColor: Colors.transparent,
          clipBehavior: Clip.antiAlias,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 16,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: ShutterDropColors.border),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.9,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // (a) Compact Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 10, 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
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
                                fontSize: 15.5,
                                color: ShutterDropColors.textPrimary,
                                letterSpacing: -0.2,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${widget.item.storageLabel} · $sizeLabel',
                              style: const TextStyle(
                                fontSize: 12,
                                color: ShutterDropColors.textSecondary,
                                fontFeatures: [FontFeature.tabularFigures()],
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
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          picked
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          size: 21,
                          color: picked
                              ? ShutterDropColors.gold
                              : ShutterDropColors.textMuted,
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭预览',
                        onPressed: () => Navigator.of(context).pop(),
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(
                  height: 1,
                  thickness: 1,
                  color: ShutterDropColors.border,
                ),

                // (b) Scrollable Preview, EXIF, Filter Studio & Watermark Selector
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [

                // Photo preview card + EXIF strip
                FutureBuilder<InstantPreviewData?>(
                  future: _previewFuture,
                  builder: (context, snap) {
                    if (snap.connectionState == ConnectionState.waiting) {
                      return Container(
                        height: 210,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: ShutterDropColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: ShutterDropColors.border),
                        ),
                        child: const Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: ShutterDropColors.ink,
                              ),
                            ),
                            SizedBox(height: 10),
                            Text(
                              '正在加载高清预览…',
                              style: TextStyle(
                                fontSize: 12,
                                color: ShutterDropColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      );
                    }
                    final preview = snap.data;
                    if (preview == null) {
                      return Container(
                        height: 180,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        decoration: BoxDecoration(
                          color: ShutterDropColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: ShutterDropColors.border),
                        ),
                        child: const Text(
                          '该文件无内嵌预览，可直接存原图',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: ShutterDropColors.textSecondary,
                          ),
                        ),
                      );
                    }

                    final exif = preview.exif ?? widget.item.exif;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            color: ShutterDropColors.surfaceElevated,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: ShutterDropColors.border),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x0D1E1D1B),
                                blurRadius: 14,
                                offset: Offset(0, 4),
                              ),
                            ],
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: GestureDetector(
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
                                    top: 10,
                                    left: 10,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xCC1E1D1B),
                                        borderRadius: BorderRadius.circular(
                                          9999,
                                        ),
                                      ),
                                      child: const Text(
                                        '原图对比',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            if (widget.item.isRaw)
                              _ExifMetaPill(
                                key: const Key('pill_native_raw_format'),
                                text:
                                    '${CameraMediaItem.describeRawFormat(widget.item.filename)} 原生 RAW',
                                accentTint: true,
                              ),
                            _ExifMetaPill(
                              text: preview.sourceLabel,
                              accentTint: false,
                            ),
                            if (isTinted && !_compareOriginal)
                              _ExifMetaPill(
                                text:
                                    '${activeFilter.name} ${(flt.intensity * 100).round()}%',
                                accentTint: true,
                              ),
                            if (activeFilter.sceneTag != null &&
                                !_compareOriginal)
                              _ExifMetaPill(text: activeFilter.sceneTag!),
                            if (exif?.exposureSummary.isNotEmpty == true)
                              _ExifMetaPill(text: exif!.exposureSummary),
                            if (widget.item.width > 0 &&
                                widget.item.height > 0)
                              _ExifMetaPill(
                                text:
                                    '${widget.item.width}×${widget.item.height}',
                              ),
                          ],
                        ),
                      ],
                    );
                  },
                ),

                const SizedBox(height: 16),
                const Divider(
                  height: 1,
                  thickness: 1,
                  color: ShutterDropColors.border,
                ),
                const SizedBox(height: 14),

                // Filter Section Header + quiet '对比原图' toggle
                Row(
                  children: [
                    const Text(
                      '色彩滤镜',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: ShutterDropColors.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text(
                        '长按画面对比原图',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: ShutterDropColors.textMuted,
                        ),
                      ),
                    ),
                    _QuietTogglePill(
                      key: const Key('btn_compare_original'),
                      label: '对比原图',
                      selected: _compareOriginal,
                      onTap: () =>
                          setState(() => _compareOriginal = !_compareOriginal),
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // Category capsules
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: BuiltInFilterPresets.categories.map((cat) {
                      final selected = flt.selectedCategory == cat;
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: _PreviewCapsuleChip(
                          key: Key('cat_$cat'),
                          label: cat,
                          selected: selected,
                          style: _CapsuleStyle.category,
                          onTap: () => flt.setSelectedCategory(cat),
                        ),
                      );
                    }).toList(growable: false),
                  ),
                ),
                const SizedBox(height: 8),

                // Preset pills + Import preset action
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ...flt.filteredPresets.map((preset) {
                        return Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: _PreviewCapsuleChip(
                            key: Key('flt_${preset.id}'),
                            label: preset.name,
                            selected: activeFilter.id == preset.id,
                            style: _CapsuleStyle.preset,
                            onTap: () => flt.selectPreset(preset.id),
                          ),
                        );
                      }),
                      Material(
                        color: Colors.transparent,
                        child: InkWell(
                          key: const Key('btn_import_cube_in_preview'),
                          onTap: () {
                            showDialog<String?>(
                              context: context,
                              builder: (_) =>
                                  CubeImportDialog(filterController: flt),
                            );
                          },
                          borderRadius: BorderRadius.circular(9999),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: ShutterDropColors.surfaceElevated,
                              borderRadius: BorderRadius.circular(9999),
                              border: Border.all(
                                color: ShutterDropColors.borderStrong,
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.add_rounded,
                                  size: 14,
                                  color: ShutterDropColors.textSecondary,
                                ),
                                SizedBox(width: 3),
                                Text(
                                  '导入滤镜',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: ShutterDropColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Intensity slider (only when a filter is active)
                if (!activeFilter.isIdentity) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Text(
                        '强度',
                        style: TextStyle(
                          fontSize: 12,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            activeTrackColor: ShutterDropColors.ink,
                            inactiveTrackColor:
                                ShutterDropColors.surfaceElevated,
                            thumbColor: ShutterDropColors.ink,
                            overlayColor:
                                ShutterDropColors.ink.withValues(alpha: 0.1),
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 7,
                            ),
                          ),
                          child: Slider(
                            key: const Key('slider_filter_intensity'),
                            value: flt.intensity,
                            min: 0.0,
                            max: 1.0,
                            divisions: 20,
                            onChanged: flt.setIntensity,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 38,
                        child: Text(
                          '${(flt.intensity * 100).round()}%',
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: ShutterDropColors.textPrimary,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],

                // Cross-Brand Color Match banner (soft warm accentSoft tint)
                if (showCrossBrandBanner) ...[
                  const SizedBox(height: 10),
                  Container(
                    key: const Key('cross_brand_banner'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: ShutterDropColors.accentSoft,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: ShutterDropColors.accent.withValues(alpha: 0.22),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.auto_fix_high_rounded,
                          size: 16,
                          color: ShutterDropColors.accent,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '跨品牌校准 · ${cam.activeBrand.englishName} → ${activeFilter.sourceBrand!.englishName}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: ShutterDropColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                flt.crossBrandMatch
                                    ? CrossBrandColorProfile
                                        .describeCompatibility(
                                        sourceBrand: cam.activeBrand,
                                        targetBrand: activeFilter.sourceBrand!,
                                      )
                                    : '已关闭底色校准，直接套用目标品牌曲线',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: ShutterDropColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          key: const Key('switch_cross_brand_match'),
                          value: flt.crossBrandMatch,
                          activeTrackColor: ShutterDropColors.ink,
                          onChanged: flt.setCrossBrandMatch,
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 14),

                // Clean 1-row Watermark Frame selector
                const Text(
                  '画框水印',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: ShutterDropColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: WatermarkStyle.values.map((style) {
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: _PreviewCapsuleChip(
                          key: Key('wm_${style.name}'),
                          label: style.label,
                          selected: _watermarkStyle == style,
                          style: _CapsuleStyle.watermark,
                          onTap: () => setState(() => _watermarkStyle = style),
                        ),
                      );
                    }).toList(growable: false),
                  ),
                ),
                      ],
                    ),
                  ),
                ),

                // (c) Pinned bottom action bar — always visible without scrolling
                Container(
                  key: const Key('preview_pinned_action_bar'),
                  decoration: const BoxDecoration(
                    color: ShutterDropColors.surface,
                    border: Border(
                      top: BorderSide(
                        color: ShutterDropColors.border,
                        width: 1,
                      ),
                    ),
                  ),
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_shareFeedback != null) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: _shareFeedbackIsError
                                ? ShutterDropColors.dangerSoft
                                : ShutterDropColors.successSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: (_shareFeedbackIsError
                                      ? ShutterDropColors.danger
                                      : ShutterDropColors.success)
                                  .withValues(alpha: 0.25),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _shareFeedbackIsError
                                    ? Icons.error_outline_rounded
                                    : Icons.check_circle_outline_rounded,
                                size: 15,
                                color: _shareFeedbackIsError
                                    ? ShutterDropColors.danger
                                    : ShutterDropColors.success,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _shareFeedback!,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: _shareFeedbackIsError
                                        ? ShutterDropColors.danger
                                        : ShutterDropColors.success,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],

                      // Strict bottom button hierarchy:
                      // 1) Secondary outlined '扫码送路人' + ONE solid charcoal primary '导出成片'
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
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
                                        setState(() {
                                          _shareFeedbackIsError = true;
                                          _shareFeedback =
                                              gd.lastError ?? '生成扫码取图失败';
                                        });
                                      }
                                    },
                              icon: const Icon(Icons.qr_code_2_rounded, size: 17),
                              label: Text(gd.isBusy ? '生成中…' : '扫码送路人'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.icon(
                              key: const Key('btn_export_graded'),
                              onPressed: cam.isSharing
                                  ? null
                                  : () async {
                                      try {
                                        final msg = await cam
                                            .saveFilteredExportToGallery(
                                          item: widget.item,
                                          style: _watermarkStyle,
                                          filterPreset: flt.exportPreset,
                                          filterIntensity: flt.intensity,
                                          crossBrandMatch: flt.crossBrandMatch,
                                        );
                                        if (mounted) {
                                          setState(() {
                                            _shareFeedbackIsError = false;
                                            _shareFeedback = msg;
                                          });
                                        }
                                      } catch (e) {
                                        if (mounted) {
                                          setState(() {
                                            _shareFeedbackIsError = true;
                                            _shareFeedback = '导出成片失败: $e';
                                          });
                                        }
                                      }
                                    },
                              icon: const Icon(
                                Icons.auto_awesome_rounded,
                                size: 17,
                              ),
                              label: Text(cam.isSharing ? '导出中…' : '导出成片'),
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 4),

                      // 2) Subtle ghost utility buttons for '分享' and '存原图'
                      Row(
                        children: [
                          Expanded(
                            child: TextButton.icon(
                              key: const Key('btn_share_watermark'),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                minimumSize: const Size(0, 36),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: cam.isSharing
                                  ? null
                                  : () async {
                                      try {
                                        final msg = await cam
                                            .sharePreviewWithWatermark(
                                          item: widget.item,
                                          style: _watermarkStyle,
                                          filterPreset: flt.exportPreset,
                                          filterIntensity: flt.intensity,
                                          crossBrandMatch: flt.crossBrandMatch,
                                        );
                                        if (mounted) {
                                          setState(() {
                                            _shareFeedbackIsError = false;
                                            _shareFeedback = msg;
                                          });
                                        }
                                      } catch (e) {
                                        if (mounted) {
                                          setState(() {
                                            _shareFeedbackIsError = true;
                                            _shareFeedback = '生成分享图失败: $e';
                                          });
                                        }
                                      }
                                    },
                              icon: const Icon(Icons.ios_share_rounded, size: 16),
                              label: Text(cam.isSharing ? '合成中…' : '分享'),
                            ),
                          ),
                          Container(
                            width: 1,
                            height: 16,
                            color: ShutterDropColors.border,
                          ),
                          Expanded(
                            child: TextButton.icon(
                              key: const Key('btn_download_original'),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                minimumSize: const Size(0, 36),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () {
                                cam.enqueueItems([widget.item]);
                                Navigator.of(context).pop();
                                widget.onQueuedDownload();
                              },
                              icon: const Icon(Icons.download_rounded, size: 16),
                              label: Text(
                                widget.item.isRaw
                                    ? '存 RAW 原片 (.${widget.item.formatTag})'
                                    : '存原图',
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
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ExifMetaPill extends StatelessWidget {
  const _ExifMetaPill({
    super.key,
    required this.text,
    this.accentTint = false,
  });

  final String text;
  final bool accentTint;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: accentTint
            ? ShutterDropColors.accentSoft
            : ShutterDropColors.surfaceElevated,
        borderRadius: BorderRadius.circular(9999),
        border: Border.all(
          color: accentTint
              ? ShutterDropColors.accent.withValues(alpha: 0.25)
              : ShutterDropColors.border,
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: accentTint ? FontWeight.w600 : FontWeight.w500,
          color: accentTint
              ? ShutterDropColors.accent
              : ShutterDropColors.textPrimary,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

enum _CapsuleStyle { category, preset, watermark }

class _PreviewCapsuleChip extends StatelessWidget {
  const _PreviewCapsuleChip({
    super.key,
    required this.label,
    required this.selected,
    required this.style,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final _CapsuleStyle style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color bgColor;
    final Color borderColor;
    final Color fgColor;

    switch (style) {
      case _CapsuleStyle.category:
        bgColor = selected
            ? ShutterDropColors.ink
            : ShutterDropColors.surfaceElevated;
        borderColor = selected ? ShutterDropColors.ink : Colors.transparent;
        fgColor = selected ? Colors.white : ShutterDropColors.textSecondary;
      case _CapsuleStyle.preset:
        bgColor = selected
            ? ShutterDropColors.accentSoft
            : ShutterDropColors.surface;
        borderColor =
            selected ? ShutterDropColors.accent : ShutterDropColors.border;
        fgColor = selected
            ? ShutterDropColors.accent
            : ShutterDropColors.textPrimary;
      case _CapsuleStyle.watermark:
        bgColor = selected ? ShutterDropColors.ink : ShutterDropColors.surface;
        borderColor =
            selected ? ShutterDropColors.ink : ShutterDropColors.border;
        fgColor = selected ? Colors.white : ShutterDropColors.textSecondary;
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(9999),
            border: Border.all(color: borderColor),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: fgColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _QuietTogglePill extends StatelessWidget {
  const _QuietTogglePill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: selected
                ? ShutterDropColors.ink
                : ShutterDropColors.surface,
            borderRadius: BorderRadius.circular(9999),
            border: Border.all(
              color: selected
                  ? ShutterDropColors.ink
                  : ShutterDropColors.borderStrong,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.compare_rounded,
                size: 13,
                color: selected
                    ? Colors.white
                    : ShutterDropColors.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? Colors.white
                      : ShutterDropColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
