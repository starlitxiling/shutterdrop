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
  String? _relayUrlError;

  @override
  void initState() {
    super.initState();
    final gd = widget.guestDropController;
    _ssidController = TextEditingController(text: gd.hotspotSsid);
    _passwordController = TextEditingController(text: gd.hotspotPassword);
    _relayUrlController = TextEditingController(text: gd.cloudRelayUrl);
  }

  @override
  void dispose() {
    _persistAll();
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
        final activeTrack =
            c.isDark ? ShutterDropPalette.ember : ShutterDropPalette.moss;

        return EditorialModalSheetScaffold(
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
                  // 1. Default send RAW switch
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
                                '默认发送 RAW 原片',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: c.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '开启后不压缩，出码会明显变慢',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: c.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          key: const Key('switch_default_send_raw'),
                          value: gd.sendOriginalRaw,
                          activeThumbColor: Colors.white,
                          activeTrackColor: activeTrack,
                          onChanged: gd.setSendOriginalRaw,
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
                  // 3. Hotspot SSID & Password
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _ssidController,
                          onEditingComplete: _persistHotspot,
                          onChanged: (_) => _persistHotspot(),
                          decoration: const InputDecoration(
                            labelText: '热点名称',
                            hintText: 'ShutterDrop_AP',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _passwordController,
                          obscureText: _obscurePassword,
                          onEditingComplete: _persistHotspot,
                          onChanged: (_) => _persistHotspot(),
                          decoration: InputDecoration(
                            labelText: '热点密码（可留空）',
                            suffixIcon: IconButton(
                              tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
                              onPressed: () => setState(
                                () => _obscurePassword = !_obscurePassword,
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
                  const SizedBox(height: 14),
                  // 4. Custom relay URL (https:// validated)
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
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
