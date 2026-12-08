import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../share/exif_watermark_renderer.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'cube_import_dialog.dart';
import 'widgets/optical_craft_widgets.dart';

class MediaPreviewDialog extends StatefulWidget {
  const MediaPreviewDialog({
    super.key,
    required this.item,
    required this.controller,
    required this.filterController,
    required this.onQueuedDownload,
    this.onOpenGuestDrop,
  });

  final CameraMediaItem item;
  final CameraSessionController controller;
  final FilterLibraryController filterController;
  final VoidCallback onQueuedDownload;
  final ValueChanged<CameraMediaItem>? onOpenGuestDrop;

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
    final c = context.sdColors;
    final cam = widget.controller;
    final flt = widget.filterController;
    final screenH = MediaQuery.sizeOf(context).height;
    final isCompact = screenH < 680;
    final maxStageHeight = screenH * (isCompact ? 0.33 : 0.37);

    final sizeMb = (widget.item.sizeBytes / (1024 * 1024)).toStringAsFixed(2);
    final sizeLabel = widget.item.sizeBytes < 1024 * 1024
        ? '${(widget.item.sizeBytes / 1024).toStringAsFixed(0)} KB'
        : '$sizeMb MB';
    final picked = cam.isPicked(widget.item);

    return AnimatedBuilder(
      animation: Listenable.merge([cam, flt]),
      builder: (context, _) {
        final activeFilter = flt.activePreset;
        final isTinted = !activeFilter.isIdentity && flt.intensity > 0.001;
        final showCrossBrandBanner = activeFilter.sourceBrand != null &&
            cam.activeBrand != CameraBrand.generic &&
            activeFilter.sourceBrand != cam.activeBrand;
        final hasWatermark = _watermarkStyle != WatermarkStyle.none;

        return Dialog(
          backgroundColor: c.canvas,
          surfaceTintColor: Colors.transparent,
          clipBehavior: Clip.antiAlias,
          insetPadding: EdgeInsets.zero,
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: hasWatermark && !c.isDark
                  ? const RadialGradient(
                      center: Alignment(-0.4, -0.6),
                      radius: 1.2,
                      colors: [
                        Color(0xFFFBF3E2),
                        Color(0xFFEADFCA),
                        Color(0xFFD9CDB4),
                      ],
                    )
                  : (c.isDark
                      ? const RadialGradient(
                          center: Alignment(0.0, -0.65),
                          radius: 1.0,
                          colors: [Color(0xFF1E1712), Color(0xFF0C0E0B)],
                        )
                      : null),
              color: !hasWatermark && !c.isDark ? c.canvas : null,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (hasWatermark && !c.isDark) const SunRaysLeafBackdrop(),
                SafeArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // (a) Compact 52dp Darkroom Studio Header with Compare toggle
                      SizedBox(
                        height: 52,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              IconButton(
                                tooltip: '关闭预览',
                                onPressed: () => Navigator.of(context).pop(),
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: 20,
                                  color: c.textPrimary,
                                ),
                              ),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      widget.item.filename,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15,
                                        fontFamilyFallback:
                                            ShutterDropPalette.serifFontFallback,
                                        color: c.textPrimary,
                                        letterSpacing: -0.2,
                                      ),
                                    ),
                                    Text(
                                      '${widget.item.storageLabel} · $sizeLabel',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: c.textMuted,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              _QuietTogglePill(
                                key: const Key('btn_compare_original'),
                                label: '对比原图',
                                selected: _compareOriginal,
                                onTap: () => setState(
                                  () => _compareOriginal = !_compareOriginal,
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
                                  color: picked ? c.gold : c.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Divider(height: 1, thickness: 1, color: c.border),

                // (b) Scrollable Museum Mat Stage, Single-line Telemetry, 45 Emulsions & Watermarks
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FutureBuilder<InstantPreviewData?>(
                          future: _previewFuture,
                          builder: (context, snap) {
                            if (snap.connectionState ==
                                ConnectionState.waiting) {
                              return Container(
                                height: maxStageHeight.clamp(160.0, 240.0),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: c.surfaceSunken,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(color: c.border),
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: 22,
                                      height: 22,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.2,
                                        color: c.accent,
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      '正在加载高清预览…',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: c.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }
                            final preview = snap.data;
                            if (preview == null) {
                              return Container(
                                height: 170,
                                alignment: Alignment.center,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 20),
                                decoration: BoxDecoration(
                                  color: c.surfaceSunken,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(color: c.border),
                                ),
                                child: Text(
                                  '该文件无内嵌预览，可直接存原图',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: c.textSecondary,
                                  ),
                                ),
                              );
                            }

                            final exif = preview.exif ?? widget.item.exif;
                            final hasWatermarkFrame =
                                _watermarkStyle != WatermarkStyle.none;

                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // Sunken Museum Linen Mat / Darkroom Light-Table
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: c.surfaceSunken,
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(color: c.border),
                                  ),
                                  child: Center(
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxHeight: maxStageHeight,
                                      ),
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          boxShadow: [
                                            BoxShadow(
                                              color: c.isDark
                                                  ? const Color(0x80000000)
                                                  : const Color(0x261C140C),
                                              blurRadius: 18,
                                              offset: const Offset(0, 6),
                                            ),
                                          ],
                                        ),
                                        child: ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          child: GestureDetector(
                                            onLongPressStart: (_) => setState(
                                              () => _compareOriginal = true,
                                            ),
                                            onLongPressEnd: (_) => setState(
                                              () => _compareOriginal = false,
                                            ),
                                            child: Stack(
                                              alignment: Alignment.center,
                                              children: [
                                                FittedBox(
                                                  fit: BoxFit.contain,
                                                  child: SizedBox(
                                                    width: MediaQuery.sizeOf(
                                                            context)
                                                        .width,
                                                    child:
                                                        WatermarkPreviewFrame(
                                                      imageBytes:
                                                          preview.jpegBytes,
                                                      style: _watermarkStyle,
                                                      brand: cam.activeBrand,
                                                      filename:
                                                          widget.item.filename,
                                                      exif: exif,
                                                      filterPreset:
                                                          activeFilter,
                                                      filterIntensity:
                                                          flt.intensity,
                                                      showOriginal:
                                                          _compareOriginal,
                                                      crossBrandMatch:
                                                          flt.crossBrandMatch,
                                                    ),
                                                  ),
                                                ),
                                                if (_compareOriginal)
                                                  Positioned(
                                                    top: 8,
                                                    left: 8,
                                                    child: Container(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 10,
                                                        vertical: 4,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: const Color(
                                                          0xD9141210,
                                                        ),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(9999),
                                                      ),
                                                      child: const Text(
                                                        '原图对比',
                                                        style: TextStyle(
                                                          fontSize: 11,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: Colors.white,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                // Precision single-line instrument telemetry strip (auto-scales slightly so dimensions never clip)
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: c.surface,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: c.border),
                                  ),
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (widget.item.isRaw) ...[
                                          Container(
                                            key: const Key(
                                              'pill_native_raw_format',
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: c.accentSoft,
                                              borderRadius:
                                                  BorderRadius.circular(5),
                                            ),
                                            child: Text(
                                              '${CameraMediaItem.describeRawFormat(widget.item.filename)} 原生 RAW',
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w700,
                                                color: c.accent,
                                              ),
                                            ),
                                          ),
                                          const _TelemetryPipe(),
                                        ],
                                        Text(
                                          preview.sourceLabel,
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                            color: c.textPrimary,
                                          ),
                                        ),
                                        if (isTinted && !_compareOriginal) ...[
                                          const _TelemetryPipe(),
                                          Text(
                                            '${activeFilter.name} ${(flt.intensity * 100).round()}%',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                              color: c.accent,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                          ),
                                        ],
                                        if (!hasWatermarkFrame &&
                                            exif?.exposureSummary.isNotEmpty ==
                                                true) ...[
                                          const _TelemetryPipe(),
                                          Text(
                                            exif!.exposureSummary,
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w500,
                                              color: c.textSecondary,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                          ),
                                        ],
                                          if (widget.item.width > 0 &&
                                              widget.item.height > 0) ...[
                                            const _TelemetryPipe(),
                                            Text(
                                              '${widget.item.width}×${widget.item.height}',
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: c.textMuted,
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                            );
                          },
                        ),
                        const SizedBox(height: 10),

                        // Active film recipe editorial header (Wildlight s07)
                        if (!hasWatermark) ...[
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${activeFilter.category} · ${activeFilter.subtitle}'.toUpperCase(),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 1.3,
                                        color: c.accent,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      activeFilter.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 21,
                                        fontStyle: FontStyle.italic,
                                        fontWeight: FontWeight.w600,
                                        fontFamilyFallback: ShutterDropPalette
                                            .displayFontFallback,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (activeFilter.isIdentity)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: c.surface,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(color: c.border),
                                  ),
                                  child: Text(
                                    '45 款配方可选',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: c.textSecondary,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 6),
                        ],

                        // Underline editorial Category tabs
                        EdgeFadeScrollView(
                          child: Row(
                            children:
                                BuiltInFilterPresets.categories.map((cat) {
                              final selected = flt.selectedCategory == cat;
                              return Padding(
                                padding: const EdgeInsets.only(right: 16),
                                child: InkWell(
                                  key: Key('cat_$cat'),
                                  borderRadius: BorderRadius.circular(6),
                                  onTap: () => flt.setSelectedCategory(cat),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 5,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          cat,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: selected
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color: selected
                                                ? c.textPrimary
                                                : c.textSecondary,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        AnimatedContainer(
                                          duration:
                                              const Duration(milliseconds: 160),
                                          height: 2,
                                          width: selected ? 18 : 0,
                                          decoration: BoxDecoration(
                                            color: c.accent,
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }).toList(growable: false),
                          ),
                        ),
                        const SizedBox(height: 8),

                        // Film Emulsion Chips with 3.5x16 swatch bars + Import button
                        EdgeFadeScrollView(
                          child: Row(
                            children: [
                              ...flt.filteredPresets.map((preset) {
                                final selected = activeFilter.id == preset.id;
                                return Padding(
                                  padding: const EdgeInsets.only(right: 7),
                                  child: _EmulsionPresetChip(
                                    key: Key('flt_${preset.id}'),
                                    preset: preset,
                                    selected: selected,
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
                                      builder: (_) => CubeImportDialog(
                                        filterController: flt,
                                      ),
                                    );
                                  },
                                  borderRadius: BorderRadius.circular(10),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      color: c.surfaceElevated,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: c.borderStrong),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.add_rounded,
                                          size: 14,
                                          color: c.textSecondary,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          '导入滤镜',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: c.textSecondary,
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

                        // Precision Optical Dial Intensity Slider
                        if (!activeFilter.isIdentity) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Text(
                                '浓度',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.textSecondary,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: OpticalDialSlider(
                                  sliderKey: const Key(
                                    'slider_filter_intensity',
                                  ),
                                  value: flt.intensity,
                                  onChanged: flt.setIntensity,
                                ),
                              ),
                              SizedBox(
                                width: 40,
                                child: Text(
                                  '${(flt.intensity * 100).round()}%',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: c.accent,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],

                        // Cross-Brand Color Match banner
                        if (showCrossBrandBanner) ...[
                          const SizedBox(height: 8),
                          Container(
                            key: const Key('cross_brand_banner'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: c.accentSoft,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: c.accent.withValues(alpha: 0.25),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.auto_fix_high_rounded,
                                  size: 16,
                                  color: c.accent,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '跨品牌校准 · ${cam.activeBrand.englishName} → ${activeFilter.sourceBrand!.englishName}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 1),
                                      Text(
                                        flt.crossBrandMatch
                                            ? CrossBrandColorProfile
                                                .describeCompatibility(
                                                sourceBrand: cam.activeBrand,
                                                targetBrand:
                                                    activeFilter.sourceBrand!,
                                              )
                                            : '已关闭底色校准，直接套用目标品牌曲线',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: c.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Switch(
                                  key: const Key('switch_cross_brand_match'),
                                  value: flt.crossBrandMatch,
                                  activeTrackColor: c.accent,
                                  onChanged: flt.setCrossBrandMatch,
                                ),
                              ],
                            ),
                          ),
                        ],

                        const SizedBox(height: 12),

                        // Compact Watermark Frame strip with mini frame glyphs
                        Row(
                          children: [
                            Text(
                              '画框水印',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: EdgeFadeScrollView(
                                child: Row(
                                  children: WatermarkStyle.values.map((style) {
                                    return Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: _WatermarkChoiceChip(
                                        key: Key('wm_${style.name}'),
                                        style: style,
                                        selected: _watermarkStyle == style,
                                        onTap: () => setState(
                                          () => _watermarkStyle = style,
                                        ),
                                      ),
                                    );
                                  }).toList(growable: false),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),

                // (c) Pinned bottom studio dock — burnished copper primary export CTA
                Container(
                  key: const Key('preview_pinned_action_bar'),
                  decoration: BoxDecoration(
                    color: c.surface,
                    border: Border(
                      top: BorderSide(color: c.border, width: 1),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: c.shadowColor,
                        blurRadius: 12,
                        offset: const Offset(0, -3),
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_shareFeedback != null) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: _shareFeedbackIsError
                                ? c.dangerSoft
                                : c.successSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: (_shareFeedbackIsError
                                      ? c.danger
                                      : c.success)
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
                                    ? c.danger
                                    : c.success,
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
                                        ? c.danger
                                        : c.success,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              key: const Key('btn_download_original'),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 44),
                              ),
                              onPressed: () {
                                cam.enqueueItems([widget.item]);
                                Navigator.of(context).pop();
                                widget.onQueuedDownload();
                              },
                              icon:
                                  const Icon(Icons.download_rounded, size: 17),
                              label: Text(
                                widget.item.isRaw
                                    ? '存 RAW (.${widget.item.formatTag})'
                                    : '存原图',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: WildlightGradientButton(
                              key: const Key('btn_export_graded'),
                              label: cam.isSharing ? '导出中…' : '导出成片',
                              icon: const Icon(Icons.auto_awesome_rounded),
                              tone: c.isDark
                                  ? WildlightButtonTone.ember
                                  : WildlightButtonTone.moss,
                              height: 44,
                              borderRadius: 13,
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
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Center(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton.icon(
                              key: const Key('btn_share_watermark'),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                minimumSize: const Size(0, 30),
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
                              icon:
                                  const Icon(Icons.ios_share_rounded, size: 14),
                              label: Text(
                                cam.isSharing ? '合成中…' : '分享成片',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            if (widget.onOpenGuestDrop != null) ...[
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 2),
                                child: Text(
                                  '·',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: c.textMuted,
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                key: const Key('btn_preview_guest_drop'),
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  minimumSize: const Size(0, 30),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  widget.onOpenGuestDrop!(widget.item);
                                },
                                icon: const Icon(
                                  Icons.qr_code_2_rounded,
                                  size: 14,
                                ),
                                label: const Text(
                                  '送给路人',
                                  style: TextStyle(fontSize: 12),
                                ),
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
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _TelemetryPipe extends StatelessWidget {
  const _TelemetryPipe();

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Container(
      width: 1,
      height: 10,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: c.borderStrong,
    );
  }
}

class _EmulsionPresetChip extends StatelessWidget {
  const _EmulsionPresetChip({
    super.key,
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  final ColorFilterPreset preset;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final swatch = Color(preset.accentHex);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 78,
              height: 42,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: selected ? c.accent : c.border,
                  width: selected ? 2.0 : 1.0,
                ),
                boxShadow: selected
                    ? [
                        BoxShadow(
                          color: c.accent.withValues(alpha: 0.32),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color.lerp(swatch, Colors.white, 0.22)!,
                            swatch,
                            Color.lerp(swatch, Colors.black, 0.25)!,
                          ],
                        ),
                      ),
                    ),
                  ),
                  Container(
                    height: 5,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          swatch,
                          c.isDark
                              ? const Color(0xFFE3E3D8)
                              : const Color(0xFF20241D),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: 78,
              height: 15,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  preset.name,
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? c.accent : c.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WatermarkChoiceChip extends StatelessWidget {
  const _WatermarkChoiceChip({
    super.key,
    required this.style,
    required this.selected,
    required this.onTap,
  });

  final WatermarkStyle style;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final Color bg;
    final Color border;
    final Color fg;
    if (c.isDark) {
      bg = selected ? c.accentSoft : c.surface;
      border = selected ? c.accent : c.border;
      fg = selected ? c.accent : c.textSecondary;
    } else {
      bg = selected ? c.ink : c.surface;
      border = selected ? c.ink : c.border;
      fg = selected ? c.onInk : c.textSecondary;
    }

    final iconData = switch (style) {
      WatermarkStyle.none => Icons.crop_free_rounded,
      WatermarkStyle.nikonOfficial => Icons.camera_outlined,
      WatermarkStyle.classicWhite => Icons.crop_portrait_rounded,
      WatermarkStyle.darkFilm => Icons.movie_creation_outlined,
      WatermarkStyle.minimalBadge => Icons.label_outline_rounded,
    };

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: border,
              width: (c.isDark && selected) ? 1.2 : 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                iconData,
                size: 13,
                color: style == WatermarkStyle.nikonOfficial && !selected
                    ? c.gold
                    : fg,
              ),
              const SizedBox(width: 5),
              Text(
                style.label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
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
    final c = context.sdColors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9999),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            color: selected ? c.accentSoft : c.surface,
            borderRadius: BorderRadius.circular(9999),
            border: Border.all(
              color: selected ? c.accent : c.borderStrong,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.compare_rounded,
                size: 13,
                color: selected ? c.accent : c.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: selected ? c.accent : c.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
