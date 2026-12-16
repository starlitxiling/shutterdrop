import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../share/exif_watermark_renderer.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'widgets/optical_craft_widgets.dart';

/// Wildlight bottom sheet for batch applying a single film recipe + watermark
/// frame + optional photographer signature across multiple selected photos
/// (ideal for instant 9-grid social exports).
class BatchGradeExportSheet extends StatefulWidget {
  const BatchGradeExportSheet({
    super.key,
    required this.items,
    required this.controller,
    required this.filterController,
    this.photographerCard,
    this.photographerCardEnabled = false,
  });

  final List<CameraMediaItem> items;
  final CameraSessionController controller;
  final FilterLibraryController filterController;
  final PhotographerCard? photographerCard;
  final bool photographerCardEnabled;

  // Remember photographer's last chosen batch preset/frame across openings.
  static String? _lastPresetId;
  static double _lastIntensity = 1.0;
  static WatermarkStyle _lastWatermarkStyle = WatermarkStyle.nikonOfficial;
  static BatchExportQuality _lastQuality = BatchExportQuality.fast2k;

  static Future<BatchGradedExportResult?> show(
    BuildContext context, {
    required List<CameraMediaItem> items,
    required CameraSessionController controller,
    required FilterLibraryController filterController,
    PhotographerCard? photographerCard,
    bool photographerCardEnabled = false,
  }) {
    return showModalBottomSheet<BatchGradedExportResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (_) => BatchGradeExportSheet(
        items: items,
        controller: controller,
        filterController: filterController,
        photographerCard: photographerCard,
        photographerCardEnabled: photographerCardEnabled,
      ),
    );
  }

  @override
  State<BatchGradeExportSheet> createState() => _BatchGradeExportSheetState();
}

class _BatchGradeExportSheetState extends State<BatchGradeExportSheet> {
  late ColorFilterPreset _selectedPreset;
  late double _intensity;
  late WatermarkStyle _watermarkStyle;
  late BatchExportQuality _quality;
  late bool _stampPhotographerCredit;

  bool _isExporting = false;
  int _completed = 0;
  int _total = 0;
  String _currentFilename = '';
  CancelToken? _cancelToken;

  List<CameraMediaItem> get _stillItems => widget.items
      .where((m) => m.mediaKind != MediaKind.video)
      .toList(growable: false);

  int get _videoCount => widget.items.length - _stillItems.length;
  bool get _hasRaw => _stillItems.any((m) => m.mediaKind == MediaKind.raw);

  bool get _canStampCredit =>
      widget.photographerCard != null &&
      widget.photographerCard!.hasVisibleContent &&
      _watermarkStyle != WatermarkStyle.none;

  @override
  void initState() {
    super.initState();
    final presets = widget.filterController.presets;
    _selectedPreset = presets
            .where((p) => p.id == BatchGradeExportSheet._lastPresetId)
            .firstOrNull ??
        presets.first;
    _intensity = BatchGradeExportSheet._lastIntensity;
    _watermarkStyle = BatchGradeExportSheet._lastWatermarkStyle;
    _quality = BatchGradeExportSheet._lastQuality;
    _stampPhotographerCredit = widget.photographerCardEnabled &&
        widget.photographerCard?.stampOnWatermarkFrame == true;
    _total = _stillItems.length;
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _startBatchExport() async {
    if (_isExporting || _stillItems.isEmpty) return;
    BatchGradeExportSheet._lastPresetId = _selectedPreset.id;
    BatchGradeExportSheet._lastIntensity = _intensity;
    BatchGradeExportSheet._lastWatermarkStyle = _watermarkStyle;
    BatchGradeExportSheet._lastQuality = _quality;

    final token = CancelToken();
    _cancelToken = token;
    setState(() {
      _isExporting = true;
      _completed = 0;
      _total = _stillItems.length;
      _currentFilename = _stillItems.first.filename;
    });

    final result = await widget.controller.exportBatchGradedToGallery(
      items: widget.items,
      style: _watermarkStyle,
      filterPreset: _selectedPreset.isIdentity ? null : _selectedPreset,
      filterIntensity: _intensity,
      crossBrandMatch: widget.filterController.crossBrandMatch,
      photographerCard: (_stampPhotographerCredit && _canStampCredit)
          ? widget.photographerCard!.copyWith(
              enabled: true,
              stampOnWatermarkFrame: true,
            )
          : null,
      quality: _quality,
      cancelToken: token,
      onProgress: (done, total, filename) {
        if (!mounted) return;
        setState(() {
          _completed = done;
          _total = total;
          if (filename.isNotEmpty) {
            _currentFilename = filename;
          }
        });
      },
    );

    if (!mounted) return;
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final presets = widget.filterController.presets;
    final stillsCount = _stillItems.length;
    final progress = _total > 0 ? (_completed / _total).clamp(0.0, 1.0) : 0.0;

    return EditorialModalSheetScaffold(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(0, 10, 0, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: c.borderStrong,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '批量套色出图',
                                style: TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w900,
                                  fontFamilyFallback:
                                      ShutterDropPalette.serifFontFallback,
                                  color: c.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                _videoCount > 0
                                    ? '将按统一配方导出 $stillsCount 张成片 · 已自动跳过 $_videoCount 个视频'
                                    : '将按统一配方与画框依次导出 $stillsCount 张成片至相册',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.textSecondary,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!_isExporting)
                          IconButton(
                            onPressed: () => Navigator.of(context).pop(),
                            icon: Icon(
                              Icons.close_rounded,
                              color: c.textSecondary,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),

              if (_isExporting) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TactileSurfaceCard(
                        radius: 16,
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: c.accent,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    '正在渲染 ${_completed + 1 > _total ? _total : _completed + 1}/$_total · $_currentFilename',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      fontFamily: 'monospace',
                                      color: c.textPrimary,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(999),
                              child: LinearProgressIndicator(
                                value: progress,
                                minHeight: 5,
                                backgroundColor: c.surfaceSunken,
                                valueColor:
                                    AlwaysStoppedAnimation<Color>(c.accent),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '单张串行后台渲染并自动释放显存，避免手机发热卡顿',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: c.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      OutlinedButton(
                        key: const Key('btn_batch_grade_cancel'),
                        onPressed: () => _cancelToken?.cancel(),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 44),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(13),
                          ),
                        ),
                        child: const Text('取消剩余导出'),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                // 1. Film recipe picker (full-bleed horizontal scroll)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    '胶片配方',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: c.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    itemCount: presets.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 6),
                    itemBuilder: (context, index) {
                      final p = presets[index];
                      final selected = p.id == _selectedPreset.id;
                      return ChoiceChip(
                        label: Text(
                          p.name,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: selected ? c.onAccent : c.textPrimary,
                          ),
                        ),
                        selected: selected,
                        selectedColor: c.accent,
                        backgroundColor: c.surface,
                        side: BorderSide(
                          color: selected ? c.accent : c.border,
                        ),
                        showCheckmark: false,
                        onSelected: (_) => setState(() => _selectedPreset = p),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!_selectedPreset.isIdentity) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Text(
                              '强度',
                              style: TextStyle(
                                fontSize: 12,
                                color: c.textSecondary,
                              ),
                            ),
                            Expanded(
                              child: Slider(
                                value: _intensity,
                                min: 0.2,
                                max: 1.0,
                                divisions: 8,
                                activeColor: c.accent,
                                onChanged: (v) =>
                                    setState(() => _intensity = v),
                              ),
                            ),
                            Text(
                              '${(_intensity * 100).round()}%',
                              style: TextStyle(
                                fontSize: 12,
                                fontFamily: 'monospace',
                                color: c.textPrimary,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 14),

                      // 2. Watermark frame picker
                      Text(
                        '画框样式',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final style in WatermarkStyle.values)
                            ChoiceChip(
                              key: Key('chip_batch_frame_${style.name}'),
                              label: Text(
                                style.label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: _watermarkStyle == style
                                      ? c.onAccent
                                      : c.textPrimary,
                                ),
                              ),
                              selected: _watermarkStyle == style,
                              selectedColor: c.accent,
                              backgroundColor: c.surface,
                              side: BorderSide(
                                color: _watermarkStyle == style
                                    ? c.accent
                                    : c.border,
                              ),
                              showCheckmark: false,
                              onSelected: (_) =>
                                  setState(() => _watermarkStyle = style),
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // 3. Output quality (2K fast vs honest 4K)
                      Text(
                        '导出画质',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _QualityOptionCard(
                              key: const Key('btn_batch_quality_2k'),
                              title: '极速 2K',
                              subtitle: '约 1620px · 极速出九宫格',
                              selected: _quality == BatchExportQuality.fast2k,
                              onTap: () => setState(
                                () => _quality = BatchExportQuality.fast2k,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _QualityOptionCard(
                              key: const Key('btn_batch_quality_4k'),
                              title: '高清 4K',
                              subtitle: 'JPEG 走原片 4K',
                              selected: _quality == BatchExportQuality.hd4k,
                              onTap: () => setState(
                                () => _quality = BatchExportQuality.hd4k,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_quality == BatchExportQuality.hd4k && _hasRaw) ...[
                        const SizedBox(height: 6),
                        Text(
                          'JPEG 原片输出 4K；RAW 采用机身内嵌高清预览极速成片',
                          style:
                              TextStyle(fontSize: 11.5, color: c.textSecondary),
                        ),
                      ],

                      if (widget.photographerCard != null &&
                          widget.photographerCard!.hasVisibleContent) ...[
                        const SizedBox(height: 12),
                        TactileSurfaceCard(
                          radius: 14,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          child: SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            value: _canStampCredit && _stampPhotographerCredit,
                            onChanged: _canStampCredit
                                ? (v) =>
                                    setState(() => _stampPhotographerCredit = v)
                                : null,
                            title: Text(
                              '在画框角落落款',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: c.textPrimary,
                              ),
                            ),
                            subtitle: Text(
                              _watermarkStyle == WatermarkStyle.none
                                  ? '当前未选画框，选择画框后可印上名片署名'
                                  : '印上 ${widget.photographerCard!.displayName.trim()}',
                              style:
                                  TextStyle(fontSize: 11.5, color: c.textMuted),
                            ),
                          ),
                        ),
                      ],

                      const SizedBox(height: 18),
                      WildlightGradientButton(
                        key: const Key('btn_batch_grade_start'),
                        label: stillsCount > 0
                            ? '一键导出 $stillsCount 张成片'
                            : '所选均为视频，无法套色',
                        icon:
                            const Icon(Icons.auto_fix_high_rounded, size: 18),
                        tone: c.isDark
                            ? WildlightButtonTone.ember
                            : WildlightButtonTone.moss,
                        height: 48,
                        onPressed: stillsCount > 0 ? _startBatchExport : null,
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _QualityOptionCard extends StatelessWidget {
  const _QualityOptionCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(13),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? c.accentSoft : c.surface,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: selected ? c.accent : c.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                if (selected)
                  Icon(
                    Icons.check_circle_rounded,
                    size: 15,
                    color: c.accent,
                  ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: c.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
