import 'dart:async';
import 'dart:math' as math;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config/app_build_config.dart';
import '../share/exif_watermark_renderer.dart';
import '../share/guest_drop_types.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../state/guest_drop_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'cube_import_dialog.dart';
import 'qr_code_card.dart';
import 'widgets/optical_craft_widgets.dart';

/// Full-screen Wildlight Guest Drop ("送给路人") route featuring the QR
/// photo-paper card centerpiece, 35mm film-strip thumbnail rail, 4-column
/// instrument stats bar, and Day/Night adaptive settings.
class GuestDropScreen extends StatefulWidget {
  const GuestDropScreen({
    super.key,
    required this.cameraController,
    required this.filterController,
    required this.guestDropController,
    required this.onGoConnect,
    required this.onGoGallery,
    this.initialItems,
    this.autoStart = false,
  });

  final CameraSessionController cameraController;
  final FilterLibraryController filterController;
  final GuestDropController guestDropController;
  final VoidCallback onGoConnect;
  final VoidCallback onGoGallery;
  final List<CameraMediaItem>? initialItems;
  final bool autoStart;

  @override
  State<GuestDropScreen> createState() => _GuestDropScreenState();
}

class _GuestDropScreenState extends State<GuestDropScreen>
    with SingleTickerProviderStateMixin {
  static const _tabularStyle = [FontFeature.tabularFigures()];

  late final TextEditingController _ssidController;
  late final TextEditingController _passController;
  late final TextEditingController _relayController;
  late final TextEditingController _cardNameController;
  late final TextEditingController _cardHandleController;
  late final TextEditingController _cardBioController;
  late final AnimationController _shimmerController;

  late List<CameraMediaItem> _seededItems;
  int _idleSelectedIndex = 0;
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    final gd = widget.guestDropController;
    _seededItems = List<CameraMediaItem>.from(
      widget.initialItems ?? const <CameraMediaItem>[],
    );
    _ssidController = TextEditingController(text: gd.hotspotSsid);
    _passController = TextEditingController(text: gd.hotspotPassword);
    _relayController = TextEditingController(text: gd.cloudRelayUrl);
    _cardNameController =
        TextEditingController(text: gd.photographerCard.displayName);
    _cardHandleController =
        TextEditingController(text: gd.photographerCard.handle);
    _cardBioController = TextEditingController(text: gd.photographerCard.bio);
    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );

    if (gd.mode == GuestDropMode.lanHotspot) {
      gd.refreshNetworkHealth(
        isOnCameraWifi: widget.cameraController.connectionKind ==
            CameraConnectionKind.wifiPtpIp,
      );
    }

    _syncCountdownTimer();
    gd.addListener(_syncCountdownTimer);

    if (widget.autoStart &&
        _seededItems.isNotEmpty &&
        !gd.hasActiveSession &&
        !gd.isBusy &&
        widget.cameraController.isConnected) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !widget.guestDropController.hasActiveSession &&
            !widget.guestDropController.isBusy) {
          unawaited(_launchFromAlbum());
        }
      });
    }
  }

  void _syncCountdownTimer() {
    final gd = widget.guestDropController;
    if (gd.isBusy && !_shimmerController.isAnimating) {
      _shimmerController.repeat();
    } else if (!gd.isBusy && _shimmerController.isAnimating) {
      _shimmerController.stop();
    }

    final active = gd.hasActiveSession;
    if (active && _countdownTimer == null) {
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        if (!widget.guestDropController.hasActiveSession) {
          _countdownTimer?.cancel();
          _countdownTimer = null;
        }
        setState(() {});
      });
    } else if (!active && _countdownTimer != null) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
    }
  }

  @override
  void dispose() {
    widget.guestDropController.removeListener(_syncCountdownTimer);
    _countdownTimer?.cancel();
    _shimmerController.dispose();
    _ssidController.dispose();
    _passController.dispose();
    _relayController.dispose();
    _cardNameController.dispose();
    _cardHandleController.dispose();
    _cardBioController.dispose();
    super.dispose();
  }

  List<CameraMediaItem> _resolveChosenItems() {
    if (_seededItems.isNotEmpty) {
      return _seededItems;
    }
    final cam = widget.cameraController;
    final selected = cam.filteredMedia
        .where((m) => cam.selectedIds.contains(m.id))
        .toList(growable: false);
    if (selected.isNotEmpty) return selected;
    final picked =
        cam.filteredMedia.where(cam.isPicked).toList(growable: false);
    if (picked.isNotEmpty) return picked;
    return cam.filteredMedia.take(2).toList(growable: false);
  }

  Future<void> _launchFromAlbum() async {
    final chosen = _resolveChosenItems();
    await widget.guestDropController.startDropFromMedia(
      items: chosen,
      cam: widget.cameraController,
      filters: widget.filterController,
    );
  }

  Future<void> _shareViaSystemNearby() async {
    final chosen = _resolveChosenItems();
    await widget.guestDropController.shareViaSystemNearby(
      items: chosen,
      cam: widget.cameraController,
      filters: widget.filterController,
    );
  }

  void _openFilterAndWatermarkSheet(
    FilterLibraryController flt,
    GuestDropController gd,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return AnimatedBuilder(
          animation: Listenable.merge([flt, gd]),
          builder: (ctx, _) {
            final sc = ctx.sdColors;
            final maxHeight = MediaQuery.of(ctx).size.height * 0.82;
            return Container(
              decoration: BoxDecoration(
                color: sc.surface,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
                border: Border(
                  top: BorderSide(
                    color: sc.isDark ? sc.specularHighlight : sc.border,
                    width: 1,
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxHeight),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 36,
                            height: 4,
                            decoration: BoxDecoration(
                              color: sc.borderStrong,
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '滤镜与画框设置',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  fontFamilyFallback:
                                      ShutterDropPalette.serifFontFallback,
                                  color: sc.textPrimary,
                                ),
                              ),
                            ),
                            OutlinedButton.icon(
                              key: const Key('btn_open_cube_import'),
                              onPressed: () {
                                showDialog<String?>(
                                  context: ctx,
                                  builder: (_) =>
                                      CubeImportDialog(filterController: flt),
                                );
                              },
                              icon: const Icon(Icons.add, size: 16),
                              label: const Text('导入预设'),
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '支持五大品牌与大师色彩预设，以及自定义 .NP3 / .xmp / .cube 文件。',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.5,
                            color: sc.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          '色彩分类',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: sc.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: BuiltInFilterPresets.categories.map((cat) {
                            final selected = flt.selectedCategory == cat;
                            return _PaperCapsule(
                              label: cat,
                              selected: selected,
                              onTap: () => flt.setSelectedCategory(cat),
                            );
                          }).toList(growable: false),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          '色彩预设',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: sc.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: flt.filteredPresets.map((preset) {
                            final selected = flt.activePreset.id == preset.id;
                            return _PaperCapsule(
                              label: preset.name,
                              selected: selected,
                              onTap: () => flt.selectPreset(preset.id),
                              onDelete: preset.isCustom
                                  ? () => flt.removeCustomPreset(preset.id)
                                  : null,
                            );
                          }).toList(growable: false),
                        ),
                        if (!flt.activePreset.isIdentity) ...[
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Text(
                                '滤镜强度',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: sc.textPrimary,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '${(flt.intensity * 100).round()}%',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  fontFamily: 'monospace',
                                  color: sc.accent,
                                  fontFeatures: _tabularStyle,
                                ),
                              ),
                            ],
                          ),
                          OpticalDialSlider(
                            sliderKey: const Key('slider_guest_filter_strength'),
                            value: flt.intensity,
                            onChanged: flt.setIntensity,
                          ),
                        ],
                        const SizedBox(height: 16),
                        Divider(height: 1, color: sc.border),
                        const SizedBox(height: 16),
                        Text(
                          '水印画框',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: sc.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: WatermarkStyle.values.map((style) {
                            return _PaperCapsule(
                              label: style.label,
                              selected: gd.watermarkStyle == style,
                              onTap: () => gd.setWatermarkStyle(style),
                            );
                          }).toList(growable: false),
                        ),
                        const SizedBox(height: 20),
                        WildlightGradientButton(
                          label: '完成设置',
                          tone: sc.isDark
                              ? WildlightButtonTone.ember
                              : WildlightButtonTone.moss,
                          onPressed: () => Navigator.of(ctx).pop(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.cameraController,
        widget.filterController,
        widget.guestDropController,
      ]),
      builder: (context, _) {
        final c = context.sdColors;
        final cam = widget.cameraController;
        final flt = widget.filterController;
        final gd = widget.guestDropController;
        final chosenItems = _resolveChosenItems();
        final photoCount = gd.hasActiveSession
            ? gd.activePhotos.length
            : chosenItems.length;
        final isLanActive =
            gd.hasActiveSession && gd.activeSessionMode == GuestDropMode.lanHotspot;
        final filterDesc = flt.activePreset.isIdentity
            ? '原片直出'
            : '${flt.activePreset.name} ${(flt.intensity * 100).round()}%';

        final headerTitle = isLanActive
            ? (gd.showWifiQr ? '第 1 步 · 扫码连热点' : '第 2 步 · 扫码取图')
            : '请对方扫码取图';

        return Scaffold(
          backgroundColor: c.canvas,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            centerTitle: true,
            title: Text(
              '送给路人',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                fontFamilyFallback: ShutterDropPalette.serifFontFallback,
                color: c.textPrimary,
              ),
            ),
            actions: [
              IconButton(
                key: const Key('btn_appbar_filter_tune'),
                tooltip: '滤镜与画框设置',
                onPressed: () => _openFilterAndWatermarkSheet(flt, gd),
                icon: Icon(
                  Icons.tune_rounded,
                  size: 20,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: DecoratedBox(
            decoration: BoxDecoration(
              color: c.canvas,
              gradient: c.isDark
                  ? RadialGradient(
                      center: Alignment.topCenter,
                      radius: 1.0,
                      colors: [const Color(0xFF2A1A10), c.canvas],
                    )
                  : null,
            ),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
              children: [
                // 1. Mode segmented pill
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: c.border),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _ModeSegmentOption(
                          key: const Key('mode_cloud_relay'),
                          title: '5G 扫码快传',
                          caption: '推荐',
                          selected: gd.mode == GuestDropMode.cloudRelay,
                          onTap: () => gd.setMode(GuestDropMode.cloudRelay),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: _ModeSegmentOption(
                          key: const Key('mode_lan_hotspot'),
                          title: '离线热点直传',
                          caption: '无网可用',
                          selected: gd.mode == GuestDropMode.lanHotspot,
                          onTap: () {
                            gd.setMode(GuestDropMode.lanHotspot);
                            gd.refreshNetworkHealth(
                              isOnCameraWifi: cam.connectionKind ==
                                  CameraConnectionKind.wifiPtpIp,
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 18),

                // 2. Guidance eyebrow + serif heading
                Text(
                  'GUEST DROP · 免加微信',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    fontFamily: 'monospace',
                    letterSpacing: 1.6,
                    color: c.accent,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        headerTitle,
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                          fontFamilyFallback:
                              ShutterDropPalette.serifFontFallback,
                          color: c.textPrimary,
                          height: 1.15,
                        ),
                      ),
                    ),
                    if (isLanActive)
                      InkWell(
                        key: const Key('btn_toggle_wifi_qr'),
                        onTap: () => gd.setShowWifiQr(!gd.showWifiQr),
                        borderRadius: BorderRadius.circular(999),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: c.accentSoft,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: c.accent.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                gd.showWifiQr
                                    ? Icons.qr_code_2_rounded
                                    : Icons.wifi_rounded,
                                size: 14,
                                color: c.accent,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                gd.showWifiQr ? '第 2 步取图' : '第 1 步连热点',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: c.accent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),

                if (gd.mode == GuestDropMode.lanHotspot &&
                    gd.localNetworkWarning != null &&
                    !gd.hasActiveSession) ...[
                  const SizedBox(height: 12),
                  _buildLanWarningCard(c, gd),
                ],

                const SizedBox(height: 16),

                // 3. Hero QR Photo-Paper Card
                _buildQrPhotoPaperCard(
                  c: c,
                  gd: gd,
                  filterDesc: filterDesc,
                  photoCount: photoCount,
                ),

                // 4. 35mm Film-Strip Thumbnail Rail
                if (gd.activePhotos.isNotEmpty || chosenItems.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _buildFilmStripRail(c, cam, gd, chosenItems),
                ],

                // 5. 4-Column Instrument Stats Bar
                if (gd.hasActiveSession) ...[
                  const SizedBox(height: 14),
                  _buildInstrumentStatsBar(c, gd),
                ],

                // Status note or error card
                if (gd.lastError != null) ...[
                  const SizedBox(height: 14),
                  _buildErrorCard(c, cam, gd),
                ] else if (gd.statusNote != null && !gd.hasActiveSession) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: c.successSoft,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: c.success.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.check_circle_outline_rounded,
                          size: 16,
                          color: c.success,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            gd.statusNote!,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.45,
                              color: c.success,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 16),

                // 6. Action Area (strictly ONE primary WildlightGradientButton)
                _buildActionArea(c, cam, gd, chosenItems),

                const SizedBox(height: 18),

                // 7. Settings TactileSurfaceCard
                _buildSettingsCard(c, flt, gd, filterDesc),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildLanWarningCard(ShutterDropPalette c, GuestDropController gd) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.accentSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.accent.withValues(alpha: 0.30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.info_outline_rounded,
                  size: 16,
                  color: c.accent,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  gd.localNetworkWarning!,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: c.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: gd.openHotspotSettings,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                child: const Text('打开热点设置'),
              ),
              TextButton(
                onPressed: () => gd.setMode(GuestDropMode.cloudRelay),
                style: TextButton.styleFrom(
                  foregroundColor: c.accent,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: const Text('改用 5G 快传'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQrPhotoPaperCard({
    required ShutterDropPalette c,
    required GuestDropController gd,
    required String filterDesc,
    required int photoCount,
  }) {
    final paperColor =
        c.isDark ? const Color(0xFFF3EDE0) : const Color(0xFFFFFDF8);
    final card = gd.photographerCard;
    final hasCustomCard =
        card.enabled && card.displayName.trim().isNotEmpty;
    final leftTitle =
        hasCustomCard ? card.displayName.trim() : 'ShutterDrop';
    final leftSubtitle = hasCustomCard
        ? '${card.platform} ${card.handle}'.trim()
        : '扫码送图 · 免加微信';
    final rightTop =
        '$photoCount 张 · ${gd.sendOriginalRaw ? "RAW 原片" : "无压缩原图"}';
    final rightBottom = '$filterDesc · ${gd.watermarkStyle.label}';
    final payload = gd.activeQrPayload ?? '';

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Container(
          key: const Key('card_qr_photo_paper'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: paperColor,
            borderRadius: BorderRadius.circular(14),
            border: c.isDark
                ? Border.all(
                    color: ShutterDropPalette.ember.withValues(alpha: 0.30),
                    width: 1,
                  )
                : Border.all(
                    color: const Color(0x1818211A),
                    width: 1,
                  ),
            boxShadow: c.isDark
                ? const [
                    BoxShadow(
                      color: Color(0x99000000),
                      blurRadius: 48,
                      offset: Offset(0, 24),
                    ),
                  ]
                : const [
                    BoxShadow(
                      color: Color(0x4746300E),
                      blurRadius: 50,
                      offset: Offset(0, 26),
                    ),
                  ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final qrSide = math.min(constraints.maxWidth, 240.0);
                  if (gd.isBusy) {
                    return _buildQrLoadingSkeleton(c, gd, qrSide);
                  }
                  if (gd.hasActiveSession && payload.isNotEmpty) {
                    return QrCodeView(
                      key: const Key('guest_drop_qr_view'),
                      payload: payload,
                      size: qrSide,
                      borderRadius: 4,
                      showDecoration: false,
                    );
                  }
                  return _buildQrIdlePlaceholder(qrSide, photoCount);
                },
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 56,
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            leftTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              fontFamilyFallback:
                                  ShutterDropPalette.serifFontFallback,
                              color: Color(0xFF1A1A1A),
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            leftSubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w500,
                              color: Color(0xFF8A8A8A),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      width: 1,
                      height: 30,
                      margin: const EdgeInsets.symmetric(horizontal: 10),
                      color: const Color(0xFFDDDDDD),
                    ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            rightTop,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              fontFamily: 'monospace',
                              color: Color(0xFF1A1A1A),
                              fontFeatures: _tabularStyle,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            rightBottom,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 9,
                              color: Color(0xFF8A8A8A),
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
      ),
    );
  }

  Widget _buildQrLoadingSkeleton(
    ShutterDropPalette c,
    GuestDropController gd,
    double side,
  ) {
    final statusLabel = gd.isPreparing
        ? '正在准备 ${gd.preparingIndex}/${gd.preparingTotal} 张…'
        : '正在生成取图码…';
    return AnimatedBuilder(
      animation: _shimmerController,
      builder: (context, _) {
        final t = _shimmerController.value;
        final alpha = 0.06 + 0.05 * math.sin(t * math.pi * 2);
        return Container(
          width: side,
          height: side,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(4),
          ),
          alignment: Alignment.center,
          child: Container(
            width: side - 24,
            height: side - 24,
            decoration: BoxDecoration(
              color: const Color(0xFF1A1A1A).withValues(alpha: alpha),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 30,
                  height: 30,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.8,
                    backgroundColor: const Color(0x221A1A1A),
                    valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  statusLabel,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF2C2C2C),
                    fontFeatures: _tabularStyle,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildQrIdlePlaceholder(double side, int photoCount) {
    return Container(
      width: side,
      height: side,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: const Color(0xFFEAE3D5), width: 1),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.qr_code_2_rounded,
            size: 62,
            color: const Color(0xFF1A1A1A).withValues(alpha: 0.22),
          ),
          const SizedBox(height: 10),
          Text(
            photoCount > 0 ? '已备好 $photoCount 张照片' : '选择照片后生成专属取图码',
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1A1A1A),
              fontFeatures: _tabularStyle,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '点击下方「生成取图码」即刻出码',
            style: TextStyle(
              fontSize: 11,
              color: Color(0xFF7A7A7A),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilmStripRail(
    ShutterDropPalette c,
    CameraSessionController cam,
    GuestDropController gd,
    List<CameraMediaItem> chosenItems,
  ) {
    final isActive = gd.activePhotos.isNotEmpty;
    final count = isActive ? gd.activePhotos.length : chosenItems.length;
    final maxIndex = math.max(0, count - 1);
    final selectedIdx = (isActive
            ? gd.activePhotoLinkIndex.clamp(0, maxIndex)
            : _idleSelectedIndex.clamp(0, maxIndex))
        .toInt();

    return Container(
      key: const Key('guest_drop_film_strip'),
      height: 64,
      decoration: BoxDecoration(
        color: const Color(0xFF1C140D),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: c.isDark ? const Color(0x28FFB464) : const Color(0x3318211A),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const IgnorePointer(
            child: CustomPaint(
              painter: FilmSprocketRowPainter(inset: 4.0),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 11),
            child: count <= 5
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        for (var index = 0; index < count; index++) ...[
                          if (index > 0) const SizedBox(width: 8),
                          _buildFilmStripThumb(
                            c: c,
                            index: index,
                            selectedIdx: selectedIdx,
                            isActive: isActive,
                            gd: gd,
                            cam: cam,
                            chosenItems: chosenItems,
                          ),
                        ],
                      ],
                    ),
                  )
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: count,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, index) => _buildFilmStripThumb(
                      c: c,
                      index: index,
                      selectedIdx: selectedIdx,
                      isActive: isActive,
                      gd: gd,
                      cam: cam,
                      chosenItems: chosenItems,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilmStripThumb({
    required ShutterDropPalette c,
    required int index,
    required int selectedIdx,
    required bool isActive,
    required GuestDropController gd,
    required CameraSessionController cam,
    required List<CameraMediaItem> chosenItems,
  }) {
    final isSelected = index == selectedIdx;
    final Uint8List? bytes = isActive
        ? gd.activePhotos[index].bytes
        : cam.cachedThumbnail(chosenItems[index].id);

    return GestureDetector(
      key: Key('film_strip_thumb_$index'),
      onTap: () {
        if (isActive && gd.activePhotoLinks.length > index) {
          gd.selectActivePhotoLink(index);
        } else {
          setState(() => _idleSelectedIndex = index);
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        width: 48,
        height: 42,
        decoration: BoxDecoration(
          color: const Color(0xFF2B2219),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
            color: isSelected ? c.accent : const Color(0x33FFF4E0),
            width: isSelected ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: bytes != null
            ? Image.memory(
                bytes,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              )
            : Center(
                child: Text(
                  '${index + 1}',
                  style: const TextStyle(
                    fontSize: 10,
                    fontFamily: 'monospace',
                    color: Color(0xAAEFE2CD),
                    fontFeatures: _tabularStyle,
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildInstrumentStatsBar(
    ShutterDropPalette c,
    GuestDropController gd,
  ) {
    return Container(
      key: const Key('guest_drop_stats_bar'),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.border, width: 1),
      ),
      child: IntrinsicHeight(
        child: Row(
          children: [
            Expanded(
              child: _InstrumentStatCell(
                label: '待取',
                value: '${gd.activePhotos.length}',
              ),
            ),
            VerticalDivider(width: 1, thickness: 1, color: c.border),
            Expanded(
              child: _InstrumentStatCell(
                label: '已访问',
                value: '${gd.visitorCount}',
              ),
            ),
            VerticalDivider(width: 1, thickness: 1, color: c.border),
            Expanded(
              child: _InstrumentStatCell(
                label: '已保存',
                value: '${gd.totalDownloadCount}',
              ),
            ),
            VerticalDivider(width: 1, thickness: 1, color: c.border),
            Expanded(
              child: _InstrumentStatCell(
                label: '失效',
                value: gd.formattedRemainingCountdown,
                highlightAccent: true,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorCard(
    ShutterDropPalette c,
    CameraSessionController cam,
    GuestDropController gd,
  ) {
    final isNoCellular =
        gd.lastFailureReason == CloudDropFailureReason.noCellularOrInternet;
    final isVpnBlocked =
        gd.lastFailureReason == CloudDropFailureReason.tlsOrProxyBlocked &&
            gd.vpnActiveOnFailure;

    return Container(
      key: const Key('card_guest_drop_error'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.dangerSoft,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.danger.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 17, color: c.danger),
              const SizedBox(width: 8),
              Text(
                '取图码生成失败',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: c.danger,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            gd.lastError!,
            style: TextStyle(
              fontSize: 12,
              height: 1.45,
              color: c.danger,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const Key('btn_fallback_hotspot'),
                onPressed: gd.isBusy
                    ? null
                    : () {
                        if (isNoCellular) {
                          unawaited(gd.disconnectCameraWifiAndSwitchToHotspot());
                        } else {
                          gd.setMode(GuestDropMode.lanHotspot);
                        }
                      },
                style: FilledButton.styleFrom(
                  backgroundColor: c.danger,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                icon: const Icon(Icons.wifi_tethering_rounded, size: 14),
                label: const Text('改用离线热点'),
              ),
              if (isNoCellular && cam.isConnected)
                OutlinedButton.icon(
                  key: const Key('btn_fallback_nearby_share'),
                  onPressed: gd.isBusy ? null : _shareViaSystemNearby,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.danger,
                    side: BorderSide(color: c.danger.withValues(alpha: 0.45)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  icon: const Icon(Icons.share_rounded, size: 14),
                  label: const Text('附近互传 / 系统分享'),
                ),
              if (isVpnBlocked)
                FilledButton.icon(
                  key: const Key('btn_guest_open_vpn_settings'),
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.maybeOf(context);
                    final opened = await gd.openVpnSettings();
                    if (!opened && mounted) {
                      messenger?.showSnackBar(
                        const SnackBar(
                          content: Text('请在系统设置 → VPN 中绕过或关闭代理后重试'),
                        ),
                      );
                    }
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: c.ctaPrimaryBg,
                    foregroundColor: c.ctaPrimaryFg,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  icon: const Icon(Icons.vpn_key_outlined, size: 14),
                  label: const Text('打开 VPN 设置'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActionArea(
    ShutterDropPalette c,
    CameraSessionController cam,
    GuestDropController gd,
    List<CameraMediaItem> chosenItems,
  ) {
    final primaryTone =
        c.isDark ? WildlightButtonTone.ember : WildlightButtonTone.moss;

    if (gd.hasActiveSession) {
      final modeMismatch =
          gd.activeSessionMode != null && gd.activeSessionMode != gd.mode;
      final payload = gd.activeQrPayload ?? gd.activeShareUrl ?? '';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (modeMismatch)
            WildlightGradientButton(
              key: const Key('btn_create_guest_drop'),
              label: gd.mode == GuestDropMode.lanHotspot
                  ? '切换为离线热点并重新生成'
                  : '切换为 5G 快传并重新生成',
              icon: const Icon(Icons.qr_code_2_rounded),
              tone: primaryTone,
              onPressed: gd.isBusy ? null : _launchFromAlbum,
            )
          else
            WildlightGradientButton(
              key: const Key('btn_copy_guest_link'),
              label: '复制取图链接',
              icon: const Icon(Icons.link_rounded),
              tone: primaryTone,
              onPressed: payload.isEmpty
                  ? null
                  : () {
                      Clipboard.setData(ClipboardData(text: payload));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('已复制取图链接')),
                      );
                    },
            ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const Key('btn_share_guest_link'),
            onPressed: gd.shareActiveSessionViaSystem,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 44),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(13),
              ),
            ),
            icon: const Icon(Icons.ios_share_rounded, size: 17),
            label: const Text('系统分享'),
          ),
          if (AppBuildConfig.enableDemoSim) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('btn_sim_guest_pickup'),
              onPressed: gd.simulateGuestPickup,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 40),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.touch_app_outlined, size: 16),
              label: const Text('模拟路人扫码取图'),
            ),
          ],
          const SizedBox(height: 6),
          Center(
            child: TextButton.icon(
              key: const Key('btn_destroy_guest_drop'),
              onPressed: gd.destroySession,
              style: TextButton.styleFrom(foregroundColor: c.danger),
              icon: const Icon(Icons.delete_outline_rounded, size: 16),
              label: const Text(
                '结束送图并销毁链接',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      );
    }

    if (!cam.isConnected && chosenItems.isEmpty) {
      return OutlinedButton.icon(
        onPressed: widget.onGoConnect,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 46),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(13),
          ),
        ),
        icon: const Icon(Icons.cable_rounded, size: 18),
        label: Text(
          AppBuildConfig.enableDemoSim
              ? '前往连接相机或虚拟实验室选片'
              : '前往连接相机选片',
        ),
      );
    }

    final createLabel = gd.isPreparing
        ? '正在准备 ${gd.preparingIndex}/${gd.preparingTotal} 张…'
        : (gd.isBusy ? '正在生成取图码…' : '生成取图码');

    final spinnerFg =
        c.isDark ? const Color(0xFF1D0700) : const Color(0xFFFFF8EA);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WildlightGradientButton(
          key: const Key('btn_create_guest_drop'),
          label: createLabel,
          icon: gd.isBusy
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    valueColor: AlwaysStoppedAnimation<Color>(spinnerFg),
                  ),
                )
              : const Icon(Icons.qr_code_2_rounded),
          tone: primaryTone,
          onPressed: gd.isBusy ? null : _launchFromAlbum,
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          key: const Key('btn_guest_native_share'),
          onPressed: gd.isBusy ? null : _shareViaSystemNearby,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 44),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(13),
            ),
          ),
          icon: const Icon(Icons.share_rounded, size: 17),
          label: const Text('系统分享 / 附近互传'),
        ),
      ],
    );
  }

  Widget _buildSettingsCard(
    ShutterDropPalette c,
    FilterLibraryController flt,
    GuestDropController gd,
    String filterDesc,
  ) {
    final card = gd.photographerCard;
    final activeTrack =
        c.isDark ? ShutterDropPalette.ember : ShutterDropPalette.moss;

    return TactileSurfaceCard(
      radius: 18,
      child: Column(
        children: [
          // 1. TTL pills: 15 / 30 / 60 min (built-in 5G public relay enforces 60 min)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            child: Row(
              children: [
                const _SettingsIconBox(icon: Icons.timer_outlined),
                const SizedBox(width: 12),
                Text(
                  '有效期',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: gd.mode == GuestDropMode.cloudRelay &&
                            gd.cloudRelayUrl.trim().isEmpty
                        ? _PaperCapsule(
                            label: '60 分钟 · 自动销毁',
                            selected: true,
                            tabularNumbers: true,
                            onTap: () {},
                          )
                        : Wrap(
                            spacing: 5,
                            runSpacing: 5,
                            alignment: WrapAlignment.end,
                            children: [
                              for (final min in const [15, 30, 60])
                                _PaperCapsule(
                                  label: '$min 分钟',
                                  selected: gd.ttlMinutes == min,
                                  tabularNumbers: true,
                                  onTap: () => gd.setTtlMinutes(min),
                                ),
                            ],
                          ),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, indent: 64, color: c.border),

          // 2. Filter & Watermark row
          InkWell(
            key: const Key('btn_open_filter_sheet'),
            onTap: () => _openFilterAndWatermarkSheet(flt, gd),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(
                children: [
                  const _SettingsIconBox(icon: Icons.auto_fix_high_rounded),
                  const SizedBox(width: 14),
                  Text(
                    '滤镜与画框',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '$filterDesc · ${gd.watermarkStyle.label}',
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: c.textSecondary,
                        fontFeatures: _tabularStyle,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: c.textMuted,
                  ),
                ],
              ),
            ),
          ),
          Divider(height: 1, indent: 64, color: c.border),

          // 3. Send RAW original switch
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                const _SettingsIconBox(icon: Icons.raw_on_rounded),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '发送 RAW 原片',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '开启后直传 .NEF / .ARW / .CR3 原文件',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                Switch(
                  key: const Key('switch_send_original_raw'),
                  value: gd.sendOriginalRaw,
                  activeThumbColor: Colors.white,
                  activeTrackColor: activeTrack,
                  onChanged: gd.setSendOriginalRaw,
                ),
              ],
            ),
          ),
          Divider(height: 1, indent: 64, color: c.border),

          // 4. Photographer card toggle & inline details
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const _SettingsIconBox(icon: Icons.badge_outlined),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '展示摄影师名片',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: c.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '在相纸签名条和取图页附上小红书 / IG 主页',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                TextStyle(fontSize: 12, color: c.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      key: const Key('switch_photographer_card'),
                      value: card.enabled,
                      activeThumbColor: Colors.white,
                      activeTrackColor: activeTrack,
                      onChanged: (enabled) => gd.updatePhotographerCard(
                        card.copyWith(enabled: enabled),
                      ),
                    ),
                  ],
                ),
                if (card.enabled) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: const ['小红书', 'Instagram', '微博', '抖音']
                        .map((platform) {
                      return _PaperCapsule(
                        label: platform,
                        selected: card.platform == platform,
                        onTap: () => gd.updatePhotographerCard(
                          card.copyWith(platform: platform),
                        ),
                      );
                    }).toList(growable: false),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _cardNameController,
                          onChanged: (v) => gd.updatePhotographerCard(
                            card.copyWith(displayName: v),
                          ),
                          decoration: const InputDecoration(
                            labelText: '摄影师署名',
                            hintText: '如：西陵快门',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          key: const Key('input_card_handle'),
                          controller: _cardHandleController,
                          onChanged: (v) => gd.updatePhotographerCard(
                            card.copyWith(handle: v),
                          ),
                          decoration: const InputDecoration(
                            labelText: '主页 ID',
                            hintText: '@shutterdrop',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _cardBioController,
                    onChanged: (v) =>
                        gd.updatePhotographerCard(card.copyWith(bio: v)),
                    decoration: const InputDecoration(
                      labelText: '一句话寄语（可选）',
                      hintText: '扫街人像随拍，喜欢可以小红书艾特返图',
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
              ],
            ),
          ),
          Divider(height: 1, indent: 64, color: c.border),

          // 5. Collapsible Hotspot Info
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 16),
              childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              iconColor: c.textMuted,
              collapsedIconColor: c.textMuted,
              leading: const _SettingsIconBox(icon: Icons.wifi_tethering_rounded),
              title: Text(
                '热点信息（可选）',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: c.textPrimary,
                ),
              ),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _ssidController,
                        onChanged: (v) => gd.updateHotspotConfig(
                          ssid: v,
                          password: _passController.text,
                        ),
                        decoration: const InputDecoration(
                          labelText: '热点名称 (Wi-Fi QR)',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _passController,
                        onChanged: (v) => gd.updateHotspotConfig(
                          ssid: _ssidController.text,
                          password: v,
                        ),
                        decoration: const InputDecoration(
                          labelText: '热点密码（可留空）',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Divider(height: 1, indent: 64, color: c.border),

          // 6. Collapsible Advanced (custom relay URL)
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 16),
              childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              iconColor: c.textMuted,
              collapsedIconColor: c.textMuted,
              leading: const _SettingsIconBox(icon: Icons.dns_outlined),
              title: Text(
                '高级',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: c.textPrimary,
                ),
              ),
              children: [
                TextField(
                  key: const Key('input_cloud_relay_url'),
                  controller: _relayController,
                  onChanged: gd.updateCloudRelayUrl,
                  decoration: const InputDecoration(
                    labelText: '自建中转地址（留空即用内置 5G 快传）',
                    hintText: 'https://drop.yourdomain.workers.dev',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsIconBox extends StatelessWidget {
  const _SettingsIconBox({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: c.surfaceElevated,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Icon(icon, size: 18, color: c.textPrimary),
    );
  }
}

class _InstrumentStatCell extends StatelessWidget {
  const _InstrumentStatCell({
    required this.label,
    required this.value,
    this.highlightAccent = false,
  });

  final String label;
  final String value;
  final bool highlightAccent;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: c.textMuted,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            fontFamily: 'monospace',
            color: highlightAccent ? c.accent : c.textPrimary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _ModeSegmentOption extends StatelessWidget {
  const _ModeSegmentOption({
    super.key,
    required this.title,
    required this.caption,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String caption;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? c.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? c.accent.withValues(alpha: 0.35)
                : Colors.transparent,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? c.accent : c.textSecondary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                color: selected
                    ? c.accent.withValues(alpha: 0.85)
                    : c.textMuted,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PaperCapsule extends StatelessWidget {
  const _PaperCapsule({
    required this.label,
    required this.selected,
    required this.onTap,
    this.onDelete,
    this.tabularNumbers = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onDelete;
  final bool tabularNumbers;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: EdgeInsets.fromLTRB(
          8,
          5,
          onDelete != null ? 6 : 8,
          5,
        ),
        decoration: BoxDecoration(
          color: selected ? c.accentSoft : c.surfaceElevated,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? c.accent.withValues(alpha: 0.38) : c.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? c.accent : c.textPrimary,
                fontFeatures: tabularNumbers
                    ? const [FontFeature.tabularFigures()]
                    : null,
              ),
            ),
            if (onDelete != null) ...[
              const SizedBox(width: 4),
              GestureDetector(
                onTap: onDelete,
                child: Icon(
                  Icons.close_rounded,
                  size: 13,
                  color: selected ? c.accent : c.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
