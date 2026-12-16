import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../share/exif_watermark_renderer.dart';
import '../state/guest_drop_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'widgets/optical_craft_widgets.dart';
import 'widgets/photographer_signature_strip.dart';

/// Photographer Card Editor BottomSheet (Opus v0.5.1 §4.2).
/// Height 0.9, live photo-paper preview header, keyboard-aware bottom CTA,
/// undoable clear, and discard-on-dismiss SnackBar (no blocking confirm dialog).
class PhotographerCardEditorSheet extends StatefulWidget {
  const PhotographerCardEditorSheet({
    super.key,
    required this.guestDropController,
  });

  final GuestDropController guestDropController;

  static Future<void> show(
    BuildContext context, {
    required GuestDropController guestDropController,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (_) => PhotographerCardEditorSheet(
        guestDropController: guestDropController,
      ),
    );
  }

  @override
  State<PhotographerCardEditorSheet> createState() =>
      _PhotographerCardEditorSheetState();
}

class _PhotographerCardEditorSheetState
    extends State<PhotographerCardEditorSheet> {
  static const List<String> _platforms = <String>[
    '小红书',
    'Instagram',
    '微博',
    '抖音',
  ];

  late final PhotographerCard _initialCard;
  late final TextEditingController _nameController;
  late final TextEditingController _handleController;
  late final TextEditingController _bioController;
  late String _platform;
  late bool _stampOnWatermarkFrame;
  bool _savedOrCleared = false;

  @override
  void initState() {
    super.initState();
    _initialCard = widget.guestDropController.photographerCard;
    _nameController = TextEditingController(text: _initialCard.displayName);
    _handleController =
        TextEditingController(text: _initialCard.normalizedHandle);
    _bioController = TextEditingController(text: _initialCard.bio);
    _platform = _platforms.contains(_initialCard.platform)
        ? _initialCard.platform
        : _platforms.first;
    _stampOnWatermarkFrame = _initialCard.stampOnWatermarkFrame;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _handleController.dispose();
    _bioController.dispose();
    super.dispose();
  }

  String _cleanHandle(String raw) {
    var trimmed = raw.trim();
    while (trimmed.startsWith('@')) {
      trimmed = trimmed.substring(1).trim();
    }
    return trimmed;
  }

  PhotographerCard get _draftCard => PhotographerCard(
        enabled: true,
        displayName: _nameController.text.trim(),
        platform: _platform,
        handle: _cleanHandle(_handleController.text),
        bio: _bioController.text.trim(),
        stampOnWatermarkFrame: _stampOnWatermarkFrame,
      );

  bool get _hasUnsavedChanges {
    final draft = _draftCard;
    return draft.displayName != _initialCard.displayName.trim() ||
        draft.platform != _initialCard.platform ||
        draft.normalizedHandle != _initialCard.normalizedHandle ||
        draft.bio != _initialCard.bio.trim() ||
        draft.stampOnWatermarkFrame != _initialCard.stampOnWatermarkFrame;
  }

  Future<void> _saveCard() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) return;
    final wasConfigured = _initialCard.isConfigured;
    final nextCard = PhotographerCard(
      enabled: wasConfigured ? _initialCard.enabled : true,
      displayName: name,
      platform: _platform,
      handle: _cleanHandle(_handleController.text),
      bio: _bioController.text.trim(),
      stampOnWatermarkFrame: _stampOnWatermarkFrame,
    );
    _savedOrCleared = true;
    await widget.guestDropController.updatePhotographerCard(nextCard);
    if (!mounted) return;
    Navigator.of(context).pop();
    showWildlightSnackBar(
      context,
      wasConfigured ? '名片已更新' : '名片已保存，送图时会自动附带',
    );
  }

  Future<void> _clearCard() async {
    final previous = _initialCard;
    _savedOrCleared = true;
    await widget.guestDropController
        .updatePhotographerCard(const PhotographerCard());
    if (!mounted) return;
    final rootCtx = Navigator.of(context).context;
    Navigator.of(context).pop();
    if (!rootCtx.mounted) return;
    showWildlightSnackBar(
      rootCtx,
      '名片已清除',
      actionLabel: '撤销',
      onAction: () {
        unawaited(widget.guestDropController.updatePhotographerCard(previous));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final gd = widget.guestDropController;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final canSave = _nameController.text.trim().isNotEmpty;
    final noWatermarkSelected = gd.watermarkStyle == WatermarkStyle.none;
    final stampSubtitle = noWatermarkSelected
        ? '导出或送出带画框的成片时，在角落印上 Photo by 署名 · 平台 @ID（当前未选画框）'
        : '导出或送出带画框的成片时，在角落印上 Photo by 署名 · 平台 @ID';
    final activeTrack =
        c.isDark ? ShutterDropPalette.ember : ShutterDropPalette.moss;

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && !_savedOrCleared && _hasUnsavedChanges) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) {
              showWildlightSnackBar(context, '未保存的修改已丢弃');
            }
          });
        }
      },
      child: EditorialModalSheetScaffold(
        heightFactor: 0.90,
        child: Column(
          key: const Key('sheet_photographer_card_editor'),
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.borderStrong,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
              child: Row(
                children: [
                  Text(
                    '摄影师名片',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                      fontFamilyFallback: ShutterDropPalette.serifFontFallback,
                      color: c.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: c.border),
            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  20,
                  16,
                  20,
                  20 + viewInsets.bottom,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '路人会看到',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    PhotographerSignatureStrip(
                      key: const Key('preview_photographer_signature_strip'),
                      card: _draftCard,
                      rightTop: '3 张 · 高清直出',
                      rightBottom: '5G 快传',
                      showPaperBackground: true,
                    ),
                    const SizedBox(height: 18),
                    TextField(
                      key: const Key('input_card_name'),
                      controller: _nameController,
                      maxLength: 16,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: '署名（必填）',
                        hintText: '如：西陵快门',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '平台',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _platforms.map((platform) {
                        final selected = _platform == platform;
                        return ChoiceChip(
                          label: Text(platform),
                          selected: selected,
                          onSelected: (_) =>
                              setState(() => _platform = platform),
                        );
                      }).toList(growable: false),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      key: const Key('input_card_handle'),
                      controller: _handleController,
                      maxLength: 24,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: '主页 ID',
                        hintText: '平台主页号，不建议填微信号',
                        prefixText: '@',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      key: const Key('input_card_bio'),
                      controller: _bioController,
                      maxLength: 30,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: '一句话（可选）',
                        hintText: '扫街随拍，喜欢可以艾特返图',
                        helperText: '在离线热点和自建中转的取图页上展示',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TactileSurfaceCard(
                      radius: 14,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '在画框上落款',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: c.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  stampSubtitle,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    height: 1.45,
                                    color: c.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Switch(
                            key: const Key('switch_card_watermark_stamp'),
                            value: _stampOnWatermarkFrame,
                            activeThumbColor: Colors.white,
                            activeTrackColor: activeTrack,
                            onChanged: (v) =>
                                setState(() => _stampOnWatermarkFrame = v),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    WildlightGradientButton(
                      key: const Key('btn_save_photographer_card'),
                      label: '保存名片',
                      tone: c.isDark
                          ? WildlightButtonTone.ember
                          : WildlightButtonTone.moss,
                      height: 48,
                      onPressed: canSave ? _saveCard : null,
                    ),
                    if (_initialCard.isConfigured) ...[
                      const SizedBox(height: 8),
                      Center(
                        child: TextButton(
                          key: const Key('btn_clear_photographer_card'),
                          onPressed: _clearCard,
                          style: TextButton.styleFrom(
                            foregroundColor: c.danger,
                          ),
                          child: const Text(
                            '清除名片',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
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

/// Guest Drop Advanced Settings BottomSheet (Opus v0.5.1 §4.1).
/// Auto-saves on blur / dismiss without a Save button; validates `https://` URLs.
class GuestDropAdvancedSettingsSheet extends StatefulWidget {
  const GuestDropAdvancedSettingsSheet({
    super.key,
    required this.guestDropController,
  });

  final GuestDropController guestDropController;

  static Future<void> show(
    BuildContext context, {
    required GuestDropController guestDropController,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (_) => GuestDropAdvancedSettingsSheet(
        guestDropController: guestDropController,
      ),
    );
  }

  @override
  State<GuestDropAdvancedSettingsSheet> createState() =>
      _GuestDropAdvancedSettingsSheetState();
}

class _GuestDropAdvancedSettingsSheetState
    extends State<GuestDropAdvancedSettingsSheet> {
  late final TextEditingController _ssidController;
  late final TextEditingController _passwordController;
  late final TextEditingController _relayUrlController;
  bool _obscurePassword = true;
  bool _manualHotspotExpanded = false;
  String? _relayUrlError;

  @override
  void initState() {
    super.initState();
    final gd = widget.guestDropController;
    _ssidController = TextEditingController(text: gd.hotspotSsid);
    _passwordController = TextEditingController(text: gd.hotspotPassword);
    _relayUrlController = TextEditingController(text: gd.cloudRelayUrl);
    _manualHotspotExpanded = gd.isLohsMarkedUnsupported;
  }

  @override
  void dispose() {
    _ssidController.dispose();
    _passwordController.dispose();
    _relayUrlController.dispose();
    super.dispose();
  }

  void _persistHotspot() {
    unawaited(
      widget.guestDropController.updateHotspotConfig(
        ssid: _ssidController.text.trim(),
        password: _passwordController.text,
      ),
    );
  }

  bool _validateAndPersistRelay() {
    final trimmed = _relayUrlController.text.trim();
    if (trimmed.isNotEmpty && !trimmed.startsWith('https://')) {
      if (mounted) {
        setState(() => _relayUrlError = '需要以 https:// 开头');
      }
      return false;
    }
    if (_relayUrlError != null && mounted) {
      setState(() => _relayUrlError = null);
    }
    unawaited(widget.guestDropController.updateCloudRelayUrl(trimmed));
    return true;
  }

  void _persistAll() {
    _persistHotspot();
    final trimmed = _relayUrlController.text.trim();
    if (trimmed.isEmpty || trimmed.startsWith('https://')) {
      unawaited(widget.guestDropController.updateCloudRelayUrl(trimmed));
    }
  }

  @override
  Widget build(BuildContext context) {
    final gd = widget.guestDropController;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final maxH = MediaQuery.sizeOf(context).height * 0.72;

    return AnimatedBuilder(
      animation: gd,
      builder: (context, _) {
        final c = context.sdColors;
        final qualitySubtitle = switch (gd.defaultQuality) {
          GuestDropQuality.fast2k =>
            '长边 2048 px · 约 0.4 MB/张 · 2–5 秒出码 · 发朋友圈足够',
          GuestDropQuality.hd4k =>
            '长边 4096 px · 约 2–4 MB/张 · 5–15 秒出码 · 可放大裁切',
          GuestDropQuality.original =>
            '相机原文件（NEF / ARW / CR3…）· 5G 单次上限 60 MB · 超限时会提示改用热点',
        };
        final trimmedSsid = _ssidController.text.trim();
        final manualHotspotSubtitle = gd.isLohsMarkedUnsupported
            ? '本机不支持自动开热点，请填写你的个人热点'
            : (trimmedSsid.isEmpty
                ? '自动开热点失败时使用 · 未填写'
                : '自动开热点失败时使用 · $trimmedSsid');

        return PopScope(
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) {
              _persistAll();
            }
          },
          child: EditorialModalSheetScaffold(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH + viewInsets.bottom),
            child: SingleChildScrollView(
              key: const Key('sheet_guest_drop_advanced_settings'),
              padding: EdgeInsets.fromLTRB(
                20,
                10,
                20,
                24 + viewInsets.bottom,
              ),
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
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '送图高级设置',
                          style: TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w900,
                            fontFamilyFallback:
                                ShutterDropPalette.serifFontFallback,
                            color: c.textPrimary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () {
                          _persistAll();
                          Navigator.of(context).pop();
                        },
                        icon: Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: c.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // 1. Default 5G quality tier (Opus v0.5.2 §1 — replaces boolean RAW switch)
                  TactileSurfaceCard(
                    radius: 14,
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '默认画质',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 10),
                        GuestDropQualitySegmentedBar(
                          selected: gd.defaultQuality,
                          isLanMode: false,
                          onSelected: (q) => gd.setDefaultQuality(q),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          qualitySubtitle,
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.4,
                            color: c.textSecondary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  // 2. Hotspot TTL pills
                  Text(
                    '热点模式有效期',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: c.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: const [15, 30, 60].map((minutes) {
                      return ChoiceChip(
                        label: Text('$minutes 分钟'),
                        selected: gd.ttlMinutes == minutes,
                        onSelected: (_) => gd.setTtlMinutes(minutes),
                      );
                    }).toList(growable: false),
                  ),
                  const SizedBox(height: 14),
                  // 3. Custom relay URL (https:// validated)
                  TextField(
                    key: const Key('input_cloud_relay_url'),
                    controller: _relayUrlController,
                    keyboardType: TextInputType.url,
                    onEditingComplete: _validateAndPersistRelay,
                    onChanged: (_) => _validateAndPersistRelay(),
                    decoration: InputDecoration(
                      labelText: '自建中转地址',
                      hintText: '留空即使用内置 5G 线路',
                      errorText: _relayUrlError,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '填写后，对方可看到完整名片取图页',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: c.textMuted,
                    ),
                  ),
                  const SizedBox(height: 14),
                  // 4. Collapsible manual hotspot fallback fields (Opus v0.5.2 §2.3)
                  TactileSurfaceCard(
                    radius: 14,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        InkWell(
                          key: const Key('row_backup_manual_hotspot'),
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => setState(
                            () => _manualHotspotExpanded =
                                !_manualHotspotExpanded,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 11, 12, 11),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '备用：手动热点信息',
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        manualHotspotSubtitle,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: c.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  _manualHotspotExpanded
                                      ? Icons.keyboard_arrow_up_rounded
                                      : Icons.keyboard_arrow_down_rounded,
                                  size: 20,
                                  color: c.textMuted,
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (_manualHotspotExpanded) ...[
                          Divider(height: 1, color: c.border),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                            child: Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    key: const Key('input_manual_hotspot_ssid'),
                                    controller: _ssidController,
                                    onEditingComplete: _persistHotspot,
                                    onChanged: (_) {
                                      _persistHotspot();
                                      setState(() {});
                                    },
                                    decoration: const InputDecoration(
                                      labelText: '热点名称',
                                      hintText: '如：MyPhone',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    key: const Key(
                                      'input_manual_hotspot_password',
                                    ),
                                    controller: _passwordController,
                                    obscureText: _obscurePassword,
                                    onEditingComplete: _persistHotspot,
                                    onChanged: (_) => _persistHotspot(),
                                    decoration: InputDecoration(
                                      labelText: '热点密码（可留空）',
                                      suffixIcon: IconButton(
                                        tooltip: _obscurePassword
                                            ? '显示密码'
                                            : '隐藏密码',
                                        onPressed: () => setState(
                                          () => _obscurePassword =
                                              !_obscurePassword,
                                        ),
                                        icon: Icon(
                                          _obscurePassword
                                              ? Icons.visibility_outlined
                                              : Icons.visibility_off_outlined,
                                          size: 18,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        );
      },
    );
  }
}

/// Reusable 3-tier (5G) / 2-tier (Hotspot) delivery quality segmented control (Opus v0.5.2 §1).
class GuestDropQualitySegmentedBar extends StatelessWidget {
  const GuestDropQualitySegmentedBar({
    super.key,
    required this.selected,
    required this.isLanMode,
    required this.onSelected,
  });

  final GuestDropQuality selected;
  final bool isLanMode;
  final ValueChanged<GuestDropQuality> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final options = isLanMode
        ? const <(GuestDropQuality, String, String)>[
            (GuestDropQuality.hd4k, '高清原图', 'quality_hd_lan'),
            (GuestDropQuality.original, '原片', 'quality_original'),
          ]
        : const <(GuestDropQuality, String, String)>[
            (GuestDropQuality.fast2k, '极速 2K', 'quality_fast2k'),
            (GuestDropQuality.hd4k, '高清 4K', 'quality_hd4k'),
            (GuestDropQuality.original, '原片', 'quality_original'),
          ];
    final effectiveSelected = isLanMode && selected == GuestDropQuality.fast2k
        ? GuestDropQuality.hd4k
        : selected;

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.surfaceElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: 3),
            Expanded(
              child: _QualityPillOption(
                key: Key(options[i].$3),
                label: options[i].$2,
                selected: effectiveSelected == options[i].$1,
                onTap: () => onSelected(options[i].$1),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _QualityPillOption extends StatelessWidget {
  const _QualityPillOption({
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
    final activeBg = c.isDark ? ShutterDropPalette.ember : c.surface;
    final activeFg = c.isDark ? const Color(0xFF1D0700) : c.textPrimary;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? activeBg : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: selected && !c.isDark
              ? Border.all(color: c.borderStrong)
              : null,
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
            color: selected ? activeFg : c.textSecondary,
          ),
        ),
      ),
    );
  }
}
