import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../share/exif_watermark_renderer.dart';
import '../share/guest_drop_types.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../state/guest_drop_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'cube_import_dialog.dart';
import 'photographer_card_sheets.dart';
import 'qr_code_card.dart';
import 'widgets/optical_craft_widgets.dart';
import 'widgets/photographer_signature_strip.dart';

/// Streamlined 4-block Wildlight Guest Drop screen (Opus v0.5.1 §4.3, §5.1, §5.2):
/// 1. AppBar (`✕` + `送给路人` + `tune` -> 「本次送图」Sheet)
/// 2. QR Photo-Paper Card (state machine: preparing / uploading / ready / failed / expired)
/// 3. 35mm Film-Strip Rail (ONLY when >1 photo, with per-frame upload rings & tap-to-retry `!`)
/// 4. Truthful status line + bottom action row (`系统分享` + `完成` / `结束送图`)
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
    this.initialWatermarkStyleOverride,
  });

  final CameraSessionController cameraController;
  final FilterLibraryController filterController;
  final GuestDropController guestDropController;
  final VoidCallback onGoConnect;
  final VoidCallback onGoGallery;
  final List<CameraMediaItem>? initialItems;
  final bool autoStart;
  final WatermarkStyle? initialWatermarkStyleOverride;

  @override
  State<GuestDropScreen> createState() => _GuestDropScreenState();
}

class _GuestDropScreenState extends State<GuestDropScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _tabularStyle = [FontFeature.tabularFigures()];

  late final AnimationController _shimmerController;
  late List<CameraMediaItem> _seededItems;
  int _idleSelectedIndex = 0;
  Timer? _slowUploadTimer;
  bool _showSlowNetworkHint = false;
  bool _wasReady = false;
  bool _qrVisible = false;
  bool _isExiting = false;
  bool _waitingReturnFromHotspotSettings = false;
  bool _pendingFreshSeededLaunch = false;

  bool get _isOnCameraWifi {
    final kind = widget.cameraController.connectionKind;
    return kind == CameraConnectionKind.wifiPtpIp ||
        kind == CameraConnectionKind.wifiHttp;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final gd = widget.guestDropController;
    _seededItems = List<CameraMediaItem>.from(
      widget.initialItems ?? const <CameraMediaItem>[],
    );
    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    final isFreshSeededLaunch = widget.autoStart && _seededItems.isNotEmpty;
    _pendingFreshSeededLaunch = isFreshSeededLaunch;
    if (isFreshSeededLaunch) {
      gd.clearSessionOverrides();
    }
    if (widget.initialWatermarkStyleOverride != null) {
      gd.setSessionWatermarkOverride(
        widget.initialWatermarkStyleOverride,
        notify: false,
      );
    }
    _wasReady = !isFreshSeededLaunch && gd.hasActiveSession;
    _qrVisible = !isFreshSeededLaunch && gd.hasActiveSession;

    if (gd.mode == GuestDropMode.lanHotspot) {
      gd.refreshNetworkHealth(isOnCameraWifi: _isOnCameraWifi);
    }

    _syncEffects();
    gd.addListener(_syncEffects);

    if (isFreshSeededLaunch) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        _pendingFreshSeededLaunch = false;
        if (widget.cameraController.isConnected) {
          unawaited(_launchFromAlbum());
        } else {
          await widget.guestDropController.destroySession();
          if (mounted) {
            setState(() {});
          }
        }
      });
    }
  }

  void _syncEffects() {
    final gd = widget.guestDropController;
    final hasActive = !_pendingFreshSeededLaunch && gd.hasActiveSession;
    final busyBeforeQr =
        (_pendingFreshSeededLaunch || gd.isBusy) && !hasActive;
    if (busyBeforeQr && !_shimmerController.isAnimating) {
      _shimmerController.repeat();
    } else if (!busyBeforeQr && _shimmerController.isAnimating) {
      _shimmerController.stop();
    }

    if (busyBeforeQr && _slowUploadTimer == null) {
      _showSlowNetworkHint = false;
      _slowUploadTimer = Timer(const Duration(seconds: 8), () {
        if (!mounted) return;
        final curHasActive = !_pendingFreshSeededLaunch &&
            widget.guestDropController.hasActiveSession;
        if ((_pendingFreshSeededLaunch || widget.guestDropController.isBusy) &&
            !curHasActive) {
          setState(() => _showSlowNetworkHint = true);
        }
      });
    } else if (!busyBeforeQr && _slowUploadTimer != null) {
      _slowUploadTimer?.cancel();
      _slowUploadTimer = null;
      if (_showSlowNetworkHint && mounted) {
        setState(() => _showSlowNetworkHint = false);
      }
    }

    final isNowReady = hasActive;
    if (isNowReady && !_wasReady) {
      _wasReady = true;
      HapticFeedback.lightImpact();
      if (mounted) {
        setState(() => _qrVisible = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _qrVisible = true);
        });
      }
      _maybeShowOneTimeCardPrompt(gd);
    } else if (!isNowReady && _wasReady) {
      _wasReady = false;
      _qrVisible = false;
    }
  }

  void _maybeShowOneTimeCardPrompt(GuestDropController gd) {
    if (gd.photographerCard.isConfigured || gd.hasShownCardSetupPrompt) return;
    unawaited(gd.markCardSetupPromptShown());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showWildlightSnackBar(
        context,
        '下次想附上你的主页？',
        actionLabel: '设置名片',
        bottomMargin: 24,
        onAction: () {
          if (mounted) {
            PhotographerCardEditorSheet.show(
              context,
              guestDropController: gd,
            );
          }
        },
      );
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _waitingReturnFromHotspotSettings &&
        mounted) {
      _waitingReturnFromHotspotSettings = false;
      final gd = widget.guestDropController;
      if (!gd.hasActiveSession && gd.hasPendingFallbackPhotos) {
        unawaited(gd.resumeManualHotspotFromCachedPhotos());
      } else if (!gd.hasActiveSession && _resolveChosenItems().isNotEmpty) {
        unawaited(_launchFromAlbum());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.guestDropController.removeListener(_syncEffects);
    _slowUploadTimer?.cancel();
    _shimmerController.dispose();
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

  Future<void> _handleExitOrFinish() async {
    if (_isExiting) return;
    _isExiting = true;
    final gd = widget.guestDropController;
    final nav = Navigator.of(context);
    if (gd.isBusy && !gd.hasActiveSession) {
      gd.cancelPendingDrop();
      if (mounted && nav.canPop()) {
        final parentCtx = nav.context;
        nav.pop();
        if (parentCtx.mounted) {
          showWildlightSnackBar(parentCtx, '已取消送图', bottomMargin: 24);
        }
      } else {
        _isExiting = false;
      }
      return;
    }
    final wasActiveLan = gd.hasActiveSession &&
        gd.activeSessionMode == GuestDropMode.lanHotspot;
    final hadCameraBeforeHotspot = gd.wasCameraConnectedBeforeHotspot;
    if (wasActiveLan) {
      await gd.destroySession();
    }
    if (mounted && nav.canPop()) {
      final parentCtx = nav.context;
      nav.pop();
      if (wasActiveLan && parentCtx.mounted) {
        showWildlightSnackBar(
          parentCtx,
          '已结束送图，临时热点已关闭',
          actionLabel: hadCameraBeforeHotspot ? '重新连接相机' : null,
          onAction: hadCameraBeforeHotspot ? widget.onGoConnect : null,
          bottomMargin: 24,
        );
      }
    } else {
      _isExiting = false;
    }
  }

  Future<void> _openThisDropOptionsSheet() async {
    final gd = widget.guestDropController;
    final flt = widget.filterController;
    final cam = widget.cameraController;
    final chosenItems = _resolveChosenItems();

    final startMode = gd.mode;
    final startPresetId = flt.activePreset.id;
    final startIntensity = flt.intensity;
    final startWatermark = gd.effectiveWatermarkStyle;
    final startIncludeCard = gd.effectiveIncludeCard;
    final startQuality = gd.effectiveQuality;
    final startTtl = gd.ttlMinutes;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return AnimatedBuilder(
          animation: Listenable.merge([gd, flt]),
          builder: (ctx, _) {
            final sc = ctx.sdColors;
            final activeTrack =
                sc.isDark ? ShutterDropPalette.ember : ShutterDropPalette.moss;
            final filterDesc = flt.activePreset.isIdentity
                ? '原片直出'
                : '${flt.activePreset.name} ${(flt.intensity * 100).round()}%';

            return EditorialModalSheetScaffold(
              child: Padding(
                key: const Key('sheet_this_drop_options'),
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
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Text(
                          '本次送图',
                          style: TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w900,
                            fontFamilyFallback:
                                ShutterDropPalette.serifFontFallback,
                            color: sc.textPrimary,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          tooltip: '关闭',
                          onPressed: () => Navigator.of(ctx).pop(),
                          icon: Icon(
                            Icons.close_rounded,
                            size: 20,
                            color: sc.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    // Mode segmented toggle: `5G 快传` / `离线热点`
                    Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: sc.surfaceElevated,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: sc.border),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _OptionModePill(
                              key: const Key('mode_cloud_relay'),
                              label: '5G 快传',
                              selected: gd.mode == GuestDropMode.cloudRelay,
                              onTap: () => gd.setMode(GuestDropMode.cloudRelay),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: _OptionModePill(
                              key: const Key('mode_lan_hotspot'),
                              label: '离线热点',
                              selected: gd.mode == GuestDropMode.lanHotspot,
                              onTap: () {
                                gd.setMode(GuestDropMode.lanHotspot);
                                gd.refreshNetworkHealth(
                                  isOnCameraWifi: _isOnCameraWifi,
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    TactileSurfaceCard(
                      radius: 16,
                      child: Column(
                        children: [
                          Builder(
                            builder: (tileCtx) {
                              final isOriginalQuality = gd.effectiveQuality ==
                                  GuestDropQuality.original;
                              return ListTile(
                                key: const Key('btn_open_filter_sheet'),
                                leading: Icon(
                                  Icons.auto_fix_high_rounded,
                                  color: isOriginalQuality
                                      ? sc.textMuted
                                      : sc.accent,
                                  size: 20,
                                ),
                                title: Text(
                                  '滤镜与画框',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: sc.textPrimary,
                                  ),
                                ),
                                subtitle: isOriginalQuality
                                    ? Text(
                                        '原片直传（不套滤镜与画框）',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: sc.textSecondary,
                                        ),
                                      )
                                    : null,
                                trailing: ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 160),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          isOriginalQuality
                                              ? '原片直传'
                                              : '$filterDesc · ${gd.effectiveWatermarkStyle.label}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          textAlign: TextAlign.right,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: sc.textSecondary,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Icon(
                                        Icons.chevron_right_rounded,
                                        size: 18,
                                        color: sc.textMuted,
                                      ),
                                    ],
                                  ),
                                ),
                                onTap: () =>
                                    _openFilterAndWatermarkSheet(flt, gd),
                              );
                            },
                          ),
                          Divider(height: 1, indent: 56, color: sc.border),
                          SwitchListTile(
                            key: const Key('switch_session_photographer_card'),
                            secondary: Icon(
                              Icons.badge_outlined,
                              color: sc.accent,
                              size: 20,
                            ),
                            title: Text(
                              '本次附带名片',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: sc.textPrimary,
                              ),
                            ),
                            subtitle: Text(
                              gd.photographerCard.isConfigured
                                  ? '仅影响这一次，不改设置里的默认值'
                                  : '请先在设置中配置摄影师名片',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: sc.textSecondary,
                              ),
                            ),
                            value: gd.effectiveIncludeCard,
                            activeThumbColor: Colors.white,
                            activeTrackColor: activeTrack,
                            onChanged: gd.photographerCard.isConfigured
                                ? (v) => gd.setSessionOverrides(
                                      includeCard: v,
                                    )
                                : null,
                          ),
                          Divider(height: 1, indent: 56, color: sc.border),
                          Builder(
                            builder: (qCtx) {
                              final isLan =
                                  gd.mode == GuestDropMode.lanHotspot;
                              final q = gd.effectiveQuality;
                              final over5gLimit = !isLan &&
                                  q == GuestDropQuality.original &&
                                  GuestDropController.exceeds5gOriginalLimit(
                                    chosenItems,
                                  );
                              final subtitleText = over5gLimit
                                  ? GuestDropController.format5gOverLimitMessage(
                                      chosenItems,
                                    )
                                  : (isLan
                                      ? (q == GuestDropQuality.original
                                          ? '相机原文件 · 无大小限制'
                                          : '原尺寸 JPEG · 局域网直传不压缩 · 速度取决于距离')
                                      : switch (q) {
                                          GuestDropQuality.fast2k =>
                                            '长边 2048 px · 约 0.4 MB/张 · 2–5 秒出码 · 发朋友圈足够',
                                          GuestDropQuality.hd4k =>
                                            '长边 4096 px · 约 2–4 MB/张 · 5–15 秒出码 · 可放大裁切',
                                          GuestDropQuality.original =>
                                            '相机原文件（NEF / ARW / CR3…）· 5G 单次上限 60 MB',
                                        });
                              return Padding(
                                key: const Key('row_session_quality'),
                                padding:
                                    const EdgeInsets.fromLTRB(16, 12, 16, 12),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Text(
                                      '本次画质',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: sc.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    GuestDropQualitySegmentedBar(
                                      selected: q,
                                      isLanMode: isLan,
                                      onSelected: (nextQ) =>
                                          gd.setSessionOverrides(
                                        quality: nextQ,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (over5gLimit) ...[
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 1),
                                            child: Icon(
                                              Icons.warning_amber_rounded,
                                              size: 14,
                                              color: sc.accent,
                                            ),
                                          ),
                                          const SizedBox(width: 5),
                                        ],
                                        Expanded(
                                          child: Text(
                                            subtitleText,
                                            style: TextStyle(
                                              fontSize: 11,
                                              height: 1.4,
                                              color: over5gLimit
                                                  ? sc.accent
                                                  : sc.textSecondary,
                                              fontWeight: over5gLimit
                                                  ? FontWeight.w600
                                                  : FontWeight.w400,
                                              fontFeatures: _tabularStyle,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (over5gLimit) ...[
                                      const SizedBox(height: 6),
                                      Row(
                                        children: [
                                          TextButton(
                                            key: const Key(
                                              'btn_over_limit_use_hotspot',
                                            ),
                                            onPressed: () {
                                              gd.setMode(
                                                GuestDropMode.lanHotspot,
                                              );
                                            },
                                            style: TextButton.styleFrom(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 2,
                                              ),
                                              minimumSize: Size.zero,
                                              tapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                            ),
                                            child: const Text('改用离线热点'),
                                          ),
                                          Text(
                                            '·',
                                            style:
                                                TextStyle(color: sc.textMuted),
                                          ),
                                          TextButton(
                                            key: const Key(
                                              'btn_over_limit_use_hd4k',
                                            ),
                                            onPressed: () {
                                              gd.setSessionOverrides(
                                                quality: GuestDropQuality.hd4k,
                                              );
                                            },
                                            style: TextButton.styleFrom(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 2,
                                              ),
                                              minimumSize: Size.zero,
                                              tapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                            ),
                                            child: const Text('改为高清 4K'),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            },
                          ),
                          if (gd.mode == GuestDropMode.lanHotspot) ...[
                            Divider(height: 1, indent: 56, color: sc.border),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Text(
                                    '有效期',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: sc.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Wrap(
                                      alignment: WrapAlignment.end,
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        for (final min in const [15, 30, 60])
                                          ChoiceChip(
                                            label: Text('$min 分钟'),
                                            showCheckmark: false,
                                            visualDensity:
                                                VisualDensity.compact,
                                            materialTapTargetSize:
                                                MaterialTapTargetSize
                                                    .shrinkWrap,
                                            selected: gd.ttlMinutes == min,
                                            onSelected: (_) => gd.setTtlMinutes(
                                              min,
                                              persist: false,
                                            ),
                                          ),
                                      ],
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
            );
          },
        );
      },
    );

    if (!mounted) return;
    final changed = gd.mode != startMode ||
        flt.activePreset.id != startPresetId ||
        (flt.intensity - startIntensity).abs() > 0.01 ||
        gd.effectiveWatermarkStyle != startWatermark ||
        gd.effectiveIncludeCard != startIncludeCard ||
        gd.effectiveQuality != startQuality ||
        (gd.mode == GuestDropMode.lanHotspot && gd.ttlMinutes != startTtl);

    if (changed) {
      if (_resolveChosenItems().isNotEmpty && cam.isConnected) {
        unawaited(_launchFromAlbum());
      } else {
        final needsCameraSource = flt.activePreset.id != startPresetId ||
            (flt.intensity - startIntensity).abs() > 0.01 ||
            gd.effectiveWatermarkStyle != startWatermark ||
            (gd.effectiveQuality == GuestDropQuality.original &&
                startQuality != GuestDropQuality.original);
        if (needsCameraSource) {
          flt.selectPreset(startPresetId);
          flt.setIntensity(startIntensity);
          if (gd.hasSessionWatermarkOverride) {
            gd.setSessionWatermarkOverride(startWatermark);
          } else {
            gd.setWatermarkStyle(startWatermark);
          }
          if (gd.effectiveQuality == GuestDropQuality.original &&
              startQuality != GuestDropQuality.original) {
            gd.setSessionOverrides(quality: startQuality);
          }
          if (mounted) {
            showWildlightSnackBar(
              context,
              '相机已断开，重连相机后可修改滤镜、画框或原片',
              bottomMargin: 24,
            );
          }
          final sessionMetaChanged = gd.mode != startMode ||
              gd.effectiveIncludeCard != startIncludeCard ||
              (gd.mode == GuestDropMode.lanHotspot &&
                  gd.ttlMinutes != startTtl);
          if (sessionMetaChanged && gd.activePhotos.isNotEmpty) {
            unawaited(gd.restartWithActivePhotos());
          }
        } else if (gd.activePhotos.isNotEmpty) {
          unawaited(gd.restartWithActivePhotos());
        }
      }
    }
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
            final maxHeight = MediaQuery.of(ctx).size.height * 0.80;
            return EditorialModalSheetScaffold(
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
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '滤镜与画框',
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
                                horizontal: 10,
                                vertical: 6,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (gd.effectiveQuality == GuestDropQuality.original) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: sc.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: sc.border),
                          ),
                          child: Text(
                            '原片直传（不套滤镜与画框）：切回 2K / 4K 画质后生效',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: sc.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: BuiltInFilterPresets.categories.map((cat) {
                          return ChoiceChip(
                            label: Text(cat),
                            selected: flt.selectedCategory == cat,
                            onSelected: (_) => flt.setSelectedCategory(cat),
                          );
                        }).toList(growable: false),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: flt.filteredPresets.map((preset) {
                          return ChoiceChip(
                            label: Text(preset.name),
                            selected: flt.activePreset.id == preset.id,
                            onSelected: (_) => flt.selectPreset(preset.id),
                          );
                        }).toList(growable: false),
                      ),
                      if (!flt.activePreset.isIdentity) ...[
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Text(
                              '配方强度',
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
                      const SizedBox(height: 14),
                      Divider(height: 1, color: sc.border),
                      const SizedBox(height: 14),
                      Text(
                        '水印画框',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: sc.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: WatermarkStyle.values.map((style) {
                          return ChoiceChip(
                            label: Text(style.label),
                            selected: gd.effectiveWatermarkStyle == style,
                            onSelected: (_) {
                              if (gd.hasSessionWatermarkOverride) {
                                gd.setSessionWatermarkOverride(style);
                              } else {
                                gd.setWatermarkStyle(style);
                              }
                            },
                          );
                        }).toList(growable: false),
                      ),
                      const SizedBox(height: 18),
                      WildlightGradientButton(
                        label: '完成',
                        tone: sc.isDark
                            ? WildlightButtonTone.ember
                            : WildlightButtonTone.moss,
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  String _formatExpiryClock(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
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
        final hasActive = !_pendingFreshSeededLaunch && gd.hasActiveSession;
        final photoCount = _pendingFreshSeededLaunch
            ? chosenItems.length
            : (gd.photoSlots.isNotEmpty
                ? gd.photoSlots.length
                : (gd.activePhotos.isNotEmpty
                    ? gd.activePhotos.length
                    : chosenItems.length));
        final isLanMode = (_pendingFreshSeededLaunch
                ? gd.mode
                : (gd.activeSessionMode ?? gd.mode)) ==
            GuestDropMode.lanHotspot;
        final filterDesc = flt.activePreset.isIdentity
            ? '原片直出'
            : '${flt.activePreset.name} ${(flt.intensity * 100).round()}%';

        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              unawaited(_handleExitOrFinish());
            }
          },
          child: Scaffold(
            backgroundColor: c.canvas,
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
              centerTitle: true,
              leading: IconButton(
                key: const Key('btn_guest_drop_close'),
                tooltip: (_pendingFreshSeededLaunch || gd.isBusy) && !hasActive
                    ? '取消送图'
                    : '关闭',
                onPressed: _handleExitOrFinish,
                icon: Icon(Icons.close_rounded, size: 22, color: c.textPrimary),
              ),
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
                  tooltip: '本次送图选项',
                  onPressed: _openThisDropOptionsSheet,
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
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Block 2: Hero QR Photo-Paper Card
                      _buildQrPhotoPaperCard(
                        c: c,
                        gd: gd,
                        chosenItems: chosenItems,
                        filterDesc: filterDesc,
                        photoCount: photoCount,
                        isLanMode: isLanMode,
                        hasActive: hasActive,
                      ),

                      // VPN proxy fallback non-blocking amber warning (Carbon §1.2)
                      if (hasActive &&
                          !isLanMode &&
                          gd.viaProxyFallbackWarning) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: c.accentSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: c.accent.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Text(
                            '当前通过代理线路生成，未开启代理的路人可能无法打开，建议切离线热点',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: c.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],

                      // Honest 5G card visibility / original EXIF caption (Opus §4.3 + Carbon §2.2)
                      if (gd.isBuiltInCloudRelay &&
                          gd.effectivePhotographerCard.hasVisibleContent) ...[
                        const SizedBox(height: 10),
                        Text(
                          gd.effectiveQuality == GuestDropQuality.original
                              ? '5G 快传原片不合成画框；名片显示在你的屏幕上'
                              : ((gd.effectivePhotographerCard
                                          .stampOnWatermarkFrame &&
                                      gd.effectiveWatermarkStyle !=
                                          WatermarkStyle.none)
                                  ? '名片已印在画框上，对方保存的图里可见'
                                  : '5G 快传只发送照片；名片显示在你的屏幕上'),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11,
                            color: c.isDark ? c.textSecondary : c.textMuted,
                          ),
                        ),
                      ],
                      if (gd.effectiveQuality == GuestDropQuality.original) ...[
                        const SizedBox(height: 6),
                        Text(
                          '原片按原始字节直传，包含机身记录的完整 EXIF / GPS 信息',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11,
                            color: c.isDark ? c.textSecondary : c.textMuted,
                          ),
                        ),
                      ],

                      // Hotspot Step 1 -> Step 2 prominent button (Opus §2.1 + Carbon §5.2)
                      if (hasActive && isLanMode && gd.showWifiQr) ...[
                        const SizedBox(height: 12),
                        WildlightGradientButton(
                          key: const Key('btn_toggle_wifi_qr'),
                          label: '对方已连上热点 → 显示取图码',
                          tone: c.isDark
                              ? WildlightButtonTone.ember
                              : WildlightButtonTone.moss,
                          height: 46,
                          onPressed: () => gd.setShowWifiQr(false),
                        ),
                      ],

                      // Block 3: 35mm Film-Strip Thumbnail Rail (ONLY when >1 photo!)
                      if (photoCount > 1) ...[
                        const SizedBox(height: 16),
                        _buildFilmStripRail(c, cam, gd, chosenItems, hasActive),
                      ],

                      const SizedBox(height: 16),

                      // Block 4a: Truthful single-line status readout (Opus §5.1)
                      if (hasActive) ...[
                        _buildTruthfulStatusLine(c, gd, photoCount, isLanMode),
                        const SizedBox(height: 14),
                      ],

                      // Block 4b: Bottom Actions
                      _buildBottomActions(
                        c,
                        cam,
                        gd,
                        chosenItems,
                        isLanMode,
                        hasActive,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildQrPhotoPaperCard({
    required ShutterDropPalette c,
    required GuestDropController gd,
    required List<CameraMediaItem> chosenItems,
    required String filterDesc,
    required int photoCount,
    required bool isLanMode,
    required bool hasActive,
  }) {
    final paperColor =
        c.isDark ? const Color(0xFFF3EDE0) : const Color(0xFFFFFDF8);
    final payload = hasActive ? (gd.activeQrPayload ?? '') : '';
    final isReady = hasActive && payload.isNotEmpty;
    final GuestDropPhotoSlot? selectedSlot = (hasActive &&
            gd.photoSlots.isNotEmpty &&
            gd.activePhotoLinkIndex >= 0 &&
            gd.activePhotoLinkIndex < gd.photoSlots.length)
        ? gd.photoSlots[gd.activePhotoLinkIndex]
        : null;
    final selectedSlotFailed =
        selectedSlot?.status == GuestDropPhotoUploadStatus.failed;
    final selectedSlotUploading =
        selectedSlot?.status == GuestDropPhotoUploadStatus.uploading ||
            selectedSlot?.status == GuestDropPhotoUploadStatus.pending;
    final needsHotspotPermission = !_pendingFreshSeededLaunch &&
        gd.stage == GuestDropStage.needsHotspotPermission;
    final isOpeningHotspot = !_pendingFreshSeededLaunch &&
        gd.stage == GuestDropStage.openingHotspot;
    final isBusyBeforeReady = (_pendingFreshSeededLaunch ||
            gd.isBusy ||
            isOpeningHotspot ||
            selectedSlotUploading) &&
        !isReady &&
        !selectedSlotFailed;
    final isExpired = !_pendingFreshSeededLaunch && gd.isSessionExpired;
    final hasError = ((!_pendingFreshSeededLaunch && gd.lastError != null) ||
            selectedSlotFailed) &&
        !isReady &&
        !isBusyBeforeReady &&
        !needsHotspotPermission;
    final isLanManualNoSsid = isReady &&
        isLanMode &&
        gd.showWifiQr &&
        gd.displayHotspotSsid.isEmpty;

    final String topHeadline;
    if (needsHotspotPermission) {
      topHeadline = '需要授权开启临时热点';
    } else if (isOpeningHotspot) {
      topHeadline = '正在开启临时热点…';
    } else if (isBusyBeforeReady) {
      if (_pendingFreshSeededLaunch || gd.stage == GuestDropStage.preparing) {
        topHeadline = !_pendingFreshSeededLaunch && gd.preparingTotal > 0
            ? (isLanMode
                ? '正在准备照片 ${gd.preparingIndex}/${gd.preparingTotal}'
                : '正在优化图片 ${gd.preparingIndex}/${gd.preparingTotal}')
            : '正在准备照片…';
      } else if (gd.stage == GuestDropStage.switchingNetwork) {
        topHeadline = '正在借用 5G 网络…';
      } else {
        final pct = (gd.totalUploadBytes > 0
                ? (gd.uploadedBytes * 100 / gd.totalUploadBytes).round()
                : 0)
            .clamp(0, 99);
        final sz = gd.totalUploadBytes > 0
            ? ' ${(gd.totalUploadBytes / 1024).round()} KB'
            : '';
        topHeadline = '正在上传$sz · $pct%';
      }
    } else if (isReady) {
      if (isLanMode && gd.showWifiQr) {
        topHeadline = isLanManualNoSsid
            ? '第 1 步 · 请对方连接你的热点'
            : '第 1 步 · 请对方扫码连热点';
      } else if (isLanMode) {
        topHeadline = '第 2 步 · 扫码取图';
      } else {
        topHeadline = '请对方扫码保存';
      }
    } else if (isExpired) {
      topHeadline = '链接已失效';
    } else if (selectedSlotFailed) {
      topHeadline = '该张上传失败';
    } else if (hasError) {
      if (gd.isOver5gOriginalLimitError) {
        topHeadline = '原片超过 5G 上限';
      } else if (gd.hotspotFallbackReason != null) {
        topHeadline = '系统未允许自动开热点';
      } else {
        topHeadline = '出码失败';
      }
    } else {
      topHeadline = photoCount > 0 ? '已备好 $photoCount 张照片' : '请先在相册选片';
    }

    String? singleExt;
    if (photoCount == 1) {
      final fname = (!_pendingFreshSeededLaunch && gd.activePhotos.isNotEmpty)
          ? gd.activePhotos.first.filename
          : (chosenItems.isNotEmpty ? chosenItems.first.filename : '');
      final dot = fname.lastIndexOf('.');
      if (dot >= 0 && dot + 1 < fname.length) {
        singleExt = fname.substring(dot + 1);
      }
    }
    final rightTop = gd.formatQualityBadge(
      photoCount,
      singleFileExt: singleExt,
    );
    final rightBottom = gd.effectiveQuality == GuestDropQuality.original
        ? '原片直传（不套滤镜与画框）'
        : '$filterDesc · ${gd.effectiveWatermarkStyle.label}';

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 326),
        child: Container(
          key: const Key('card_qr_photo_paper'),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          decoration: BoxDecoration(
            color: paperColor,
            borderRadius: BorderRadius.circular(16),
            border: c.isDark
                ? Border.all(
                    color: ShutterDropPalette.ember.withValues(alpha: 0.30),
                  )
                : Border.all(color: const Color(0x1818211A)),
            boxShadow: c.isDark
                ? const [
                    BoxShadow(
                      color: Color(0x99000000),
                      blurRadius: 44,
                      offset: Offset(0, 22),
                    ),
                  ]
                : const [
                    BoxShadow(
                      color: Color(0x3D46300E),
                      blurRadius: 44,
                      offset: Offset(0, 22),
                    ),
                  ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Card Top Row: 13sp dynamic state headline + 9sp mono mode pill
              Row(
                children: [
                  Expanded(
                    child: Text(
                      topHeadline,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: hasError ? c.danger : const Color(0xFF1F1E1C),
                        fontFeatures: _tabularStyle,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x121A1A1A),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      isLanMode ? '离线热点' : '5G 快传',
                      style: const TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        fontFamily: 'monospace',
                        color: Color(0xFF555555),
                      ),
                    ),
                  ),
                ],
              ),
              if (isBusyBeforeReady && _showSlowNetworkHint) ...[
                const SizedBox(height: 4),
                Text(
                  '网络较慢，正在切换更快的线路…',
                  style: TextStyle(
                    fontSize: 11,
                    color: c.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 12),

              // Center QR Area (always crisp white background + black QR)
              Center(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final qrSide = math.min(constraints.maxWidth, 240.0);
                    if (needsHotspotPermission) {
                      return Container(
                        key: const Key('card_hotspot_permission_prompt'),
                        width: qrSide,
                        height: qrSide,
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFFEAE3D5)),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.wifi_tethering_rounded,
                              size: 36,
                              color: c.accent,
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              '需要授权「附近设备」\n以开启临时热点',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.45,
                                color: Color(0xFF1F1E1C),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 14),
                            WildlightGradientButton(
                              key: const Key('btn_grant_hotspot_permission'),
                              label: '去授权',
                              tone: c.isDark
                                  ? WildlightButtonTone.ember
                                  : WildlightButtonTone.moss,
                              height: 40,
                              onPressed: () =>
                                  gd.requestHotspotPermissionAndResume(),
                            ),
                          ],
                        ),
                      );
                    }
                    if (isOpeningHotspot) {
                      return Container(
                        key: const Key('card_hotspot_opening'),
                        width: qrSide,
                        height: qrSide,
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFFEAE3D5)),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.wifi_tethering_rounded,
                              size: 38,
                              color: c.accent,
                            ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.4,
                                valueColor:
                                    AlwaysStoppedAnimation<Color>(c.accent),
                              ),
                            ),
                            if (gd.wasCameraConnectedBeforeHotspot) ...[
                              const SizedBox(height: 12),
                              const Text(
                                '会暂时断开相机 Wi-Fi，照片已在手机上',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Color(0xFF6B655D),
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    }
                    if (isBusyBeforeReady) {
                      return _buildQrLoadingSkeleton(c, gd, qrSide);
                    }
                    if (isLanManualNoSsid) {
                      return Container(
                        key: const Key('card_hotspot_manual_no_ssid'),
                        width: qrSide,
                        height: qrSide,
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFFEAE3D5)),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.wifi_rounded,
                              size: 36,
                              color: c.accent,
                            ),
                            const SizedBox(height: 10),
                            const Text(
                              '请对方在 Wi-Fi 列表连接你的个人热点，再点击下方按钮显示取图码',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.45,
                                color: Color(0xFF1F1E1C),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextButton(
                              onPressed: () {
                                GuestDropAdvancedSettingsSheet.show(
                                  context,
                                  guestDropController: gd,
                                );
                              },
                              child: const Text('填写热点名称以生成连接码 ›'),
                            ),
                          ],
                        ),
                      );
                    }
                    if (isReady) {
                      return GestureDetector(
                        onLongPress: () {
                          Clipboard.setData(ClipboardData(text: payload));
                          showWildlightSnackBar(
                            context,
                            '已复制取图链接',
                            bottomMargin: 24,
                          );
                        },
                        child: AnimatedOpacity(
                          opacity: _qrVisible ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 200),
                          child: QrCodeView(
                            key: const Key('guest_drop_qr_view'),
                            payload: payload,
                            size: qrSide,
                            borderRadius: 4,
                            showDecoration: false,
                          ),
                        ),
                      );
                    }
                    if (isExpired && (gd.activeShareUrl ?? '').isNotEmpty) {
                      return SizedBox(
                        width: qrSide,
                        height: qrSide,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: ImageFiltered(
                                imageFilter:
                                    ui.ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                                child: QrCodeView(
                                  payload: gd.activeShareUrl!,
                                  size: qrSide,
                                  borderRadius: 4,
                                  showDecoration: false,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xCC1A1A1A),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: const Text(
                                '已失效',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }
                    if (hasError) {
                      return Container(
                        key: const Key('card_guest_drop_error'),
                        width: qrSide,
                        height: qrSide,
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: c.dangerSoft,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: c.danger.withValues(alpha: 0.25),
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.cloud_off_rounded,
                              size: 38,
                              color: c.danger,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              selectedSlotFailed
                                  ? (selectedSlot?.errorMessage ??
                                      '该张上传失败，点击下方红色胶片重试')
                                  : (gd.hotspotFallbackReason != null
                                      ? (gd.lohsNeedsLocationService
                                          ? '请开启定位并手动打开个人热点后返回，或改用 5G'
                                          : '请手动开启个人热点后返回\n或改用 5G 快传')
                                      : (gd.lastError ?? '出码失败')),
                              textAlign: TextAlign.center,
                              maxLines: 5,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.45,
                                color: c.danger,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      );
                    }
                    return _buildQrIdlePlaceholder(qrSide, photoCount);
                  },
                ),
              ),

              // Hotspot Step 1 plain-text credentials & System Camera guidance (Opus §2.1 + Carbon §5.2)
              if (isReady && isLanMode && gd.showWifiQr && !isLanManualNoSsid) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0x0D1A1A1A),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '网络  ${gd.displayHotspotSsid}',
                        style: const TextStyle(
                          fontSize: 11,
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1F1E1C),
                          fontFeatures: _tabularStyle,
                        ),
                      ),
                      if (gd.displayHotspotPassword.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          '密码  ${gd.displayHotspotPassword}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1F1E1C),
                            fontFeatures: _tabularStyle,
                          ),
                        ),
                      ],
                      const SizedBox(height: 5),
                      const Text(
                        '请用手机自带【相机】扫码（勿用微信）；提示无互联网请点【继续使用无线局域网】',
                        style: TextStyle(
                          fontSize: 10.5,
                          height: 1.35,
                          color: Color(0xFF5A554E),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      const Text(
                        '不联网的临时热点，只用来取图，不消耗你的流量',
                        style: TextStyle(
                          fontSize: 10,
                          color: Color(0xFF7B746B),
                        ),
                      ),
                    ],
                  ),
                ),
              ] else if (isReady && isLanMode && !gd.showWifiQr) ...[
                const SizedBox(height: 8),
                const Text(
                  '请让对方用手机自带【相机】扫码（勿用微信扫一扫）',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: Color(0xFF5A554E),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],

              const SizedBox(height: 10),
              // Reusable 56dp Photographer Signature Strip
              PhotographerSignatureStrip(
                card: gd.effectivePhotographerCard,
                rightTop: rightTop,
                rightBottom: rightBottom,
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
    return AnimatedBuilder(
      animation: _shimmerController,
      builder: (context, _) {
        final t = _shimmerController.value;
        final alpha = 0.05 + 0.04 * math.sin(t * math.pi * 2);
        return Container(
          width: side,
          height: side,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: const Color(0xFFEAE3D5)),
          ),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF1A1A1A).withValues(alpha: alpha),
              borderRadius: BorderRadius.circular(8),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 30,
                  height: 30,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.6,
                    backgroundColor: const Color(0x221A1A1A),
                    valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                  ),
                ),
                const SizedBox(height: 18),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: gd.progressFraction.clamp(0.05, 0.98),
                    minHeight: 3,
                    backgroundColor: const Color(0x221A1A1A),
                    valueColor: AlwaysStoppedAnimation<Color>(c.accent),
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
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: const Color(0xFFEAE3D5)),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.qr_code_2_rounded,
            size: 58,
            color: const Color(0xFF1A1A1A).withValues(alpha: 0.20),
          ),
          const SizedBox(height: 8),
          Text(
            photoCount > 0 ? '已备好 $photoCount 张照片' : '先在相册勾选照片',
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1A1A1A),
              fontFeatures: _tabularStyle,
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
    bool hasActive,
  ) {
    final slots = _pendingFreshSeededLaunch
        ? const <GuestDropPhotoSlot>[]
        : gd.photoSlots;
    final activePhotos = _pendingFreshSeededLaunch
        ? const <GuestDropPhoto>[]
        : gd.activePhotos;
    final count = slots.isNotEmpty
        ? slots.length
        : (activePhotos.isNotEmpty ? activePhotos.length : chosenItems.length);
    final maxIndex = math.max(0, count - 1);
    final selectedIdx = (hasActive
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
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: count,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final slot = index < slots.length ? slots[index] : null;
                final isSelected = index == selectedIdx;
                Uint8List? bytes = slot?.photo?.bytes;
                if (bytes == null || bytes.isEmpty) {
                  bytes = index < activePhotos.length
                      ? activePhotos[index].bytes
                      : null;
                }
                if (bytes == null || bytes.isEmpty) {
                  bytes = index < chosenItems.length
                      ? cam.cachedThumbnail(chosenItems[index].id)
                      : null;
                }
                final isUploadingSlot =
                    slot?.status == GuestDropPhotoUploadStatus.uploading ||
                        slot?.status == GuestDropPhotoUploadStatus.pending;
                final isFailedSlot =
                    slot?.status == GuestDropPhotoUploadStatus.failed;

                return GestureDetector(
                  key: Key('film_strip_thumb_$index'),
                  onTap: () {
                    if (isFailedSlot) {
                      unawaited(gd.retryPhotoSlot(index));
                      return;
                    }
                    if (hasActive) {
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
                        color: isFailedSlot
                            ? c.danger
                            : (isSelected
                                ? c.accent
                                : const Color(0x33FFF4E0)),
                        width: isSelected || isFailedSlot ? 2 : 1,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (bytes != null && bytes.isNotEmpty)
                          Image.memory(
                            bytes,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                          )
                        else
                          Center(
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
                        if (isUploadingSlot && gd.isBusy)
                          ColoredBox(
                            color: const Color(0x88000000),
                            child: Center(
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  value: (slot?.progress ?? 0.1).clamp(0.1, 0.95),
                                  strokeWidth: 2,
                                  color: ShutterDropPalette.honey,
                                  backgroundColor: Colors.white24,
                                ),
                              ),
                            ),
                          ),
                        if (isFailedSlot)
                          ColoredBox(
                            color: const Color(0xAA8A1C1C),
                            child: const Center(
                              child: Icon(
                                Icons.priority_high_rounded,
                                size: 18,
                                color: Colors.white,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTruthfulStatusLine(
    ShutterDropPalette c,
    GuestDropController gd,
    int photoCount,
    bool isLanMode,
  ) {
    final expiresClock =
        gd.expiresAt != null ? _formatExpiryClock(gd.expiresAt!) : '--:--';
    final String line;
    if (gd.isUploadingRemaining) {
      line = '已就绪 ${gd.readyPhotoCount}/$photoCount · 其余上传中';
    } else if (isLanMode) {
      line =
          '已访问 ${gd.visitorCount} · 已保存 ${gd.totalDownloadCount} · $expiresClock 后失效';
    } else {
      line = '$photoCount 张 · $expiresClock 前有效';
    }

    return Text(
      line,
      key: const Key('txt_guest_drop_status_line'),
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        fontFamily: 'monospace',
        color: c.textSecondary,
        fontFeatures: _tabularStyle,
      ),
    );
  }

  Widget _buildBottomActions(
    ShutterDropPalette c,
    CameraSessionController cam,
    GuestDropController gd,
    List<CameraMediaItem> chosenItems,
    bool isLanMode,
    bool hasActive,
  ) {
    final primaryTone =
        c.isDark ? WildlightButtonTone.ember : WildlightButtonTone.moss;

    if ((_pendingFreshSeededLaunch || gd.isBusy) && !hasActive) {
      return WildlightGradientButton(
        key: const Key('btn_create_guest_drop'),
        label: '生成中…',
        tone: primaryTone,
        height: 48,
        onPressed: null,
      );
    }

    if (gd.stage == GuestDropStage.needsHotspotPermission) {
      return OutlinedButton(
        key: const Key('btn_fallback_5g'),
        onPressed: () {
          gd.setMode(GuestDropMode.cloudRelay);
          unawaited(_launchFromAlbum());
        },
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 46),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(13),
          ),
        ),
        child: const Text('暂不授权，改用 5G 快传'),
      );
    }

    if (hasActive) {
      final isLanStep1 = isLanMode && gd.showWifiQr;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              OutlinedButton.icon(
                key: const Key('btn_share_guest_link'),
                onPressed: gd.shareActiveSessionViaSystem,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(112, 46),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                icon: const Icon(Icons.ios_share_rounded, size: 17),
                label: const Text('系统分享'),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: isLanStep1
                    ? OutlinedButton(
                        key: const Key('btn_finish_guest_drop'),
                        onPressed: _handleExitOrFinish,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 46),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(13),
                          ),
                        ),
                        child: const Text('结束送图'),
                      )
                    : WildlightGradientButton(
                        key: const Key('btn_finish_guest_drop'),
                        label: isLanMode ? '结束送图' : '完成',
                        tone: primaryTone,
                        height: 46,
                        onPressed: _handleExitOrFinish,
                      ),
              ),
            ],
          ),
          if (!isLanMode) ...[
            const SizedBox(height: 8),
            Text(
              '链接将在 60 分钟后自动失效',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                color: c.isDark ? c.textSecondary : c.textMuted,
              ),
            ),
          ],
        ],
      );
    }

    if (gd.isSessionExpired) {
      return WildlightGradientButton(
        key: const Key('btn_create_guest_drop'),
        label: '重新生成',
        icon: const Icon(Icons.refresh_rounded, size: 18),
        tone: primaryTone,
        height: 48,
        onPressed: _launchFromAlbum,
      );
    }

    if (gd.lastError != null) {
      // 1. 5G original over 60 MB limit -> Opus §1 (`改用离线热点` + `改为高清 4K`)
      if (gd.isOver5gOriginalLimitError) {
        return Row(
          children: [
            Expanded(
              child: WildlightGradientButton(
                key: const Key('btn_fallback_hotspot'),
                label: '改用离线热点',
                tone: primaryTone,
                height: 46,
                onPressed: () {
                  gd.setMode(GuestDropMode.lanHotspot);
                  unawaited(_launchFromAlbum());
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton(
                key: const Key('btn_error_switch_hd4k'),
                onPressed: () {
                  gd.setSessionOverrides(quality: GuestDropQuality.hd4k);
                  unawaited(_launchFromAlbum());
                },
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 46),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                child: const Text('改为高清 4K'),
              ),
            ),
          ],
        );
      }

      // 2. LocalOnlyHotspot rejected / timed out -> Opus §2.2 (`打开热点设置` + `改用 5G 快传`)
      if (gd.hotspotFallbackReason != null) {
        return Row(
          children: [
            Expanded(
              child: WildlightGradientButton(
                key: const Key('btn_open_hotspot_settings'),
                label: '打开热点设置',
                tone: primaryTone,
                height: 46,
                onPressed: () {
                  _waitingReturnFromHotspotSettings = true;
                  unawaited(gd.openHotspotSettings());
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton(
                key: const Key('btn_fallback_5g'),
                onPressed: () {
                  gd.setMode(GuestDropMode.cloudRelay);
                  unawaited(_launchFromAlbum());
                },
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 46),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                child: const Text('改用 5G 快传'),
              ),
            ),
          ],
        );
      }

      final isNoCellular =
          gd.lastFailureReason == CloudDropFailureReason.noCellularOrInternet;
      final isVpnBlocked =
          gd.lastFailureReason == CloudDropFailureReason.tlsOrProxyBlocked &&
              gd.vpnActiveOnFailure;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: WildlightGradientButton(
                  key: const Key('btn_create_guest_drop'),
                  label: '重试',
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  tone: primaryTone,
                  height: 46,
                  onPressed: _launchFromAlbum,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: isLanMode
                    ? OutlinedButton(
                        key: const Key('btn_open_hotspot_settings'),
                        onPressed: () {
                          _waitingReturnFromHotspotSettings = true;
                          unawaited(gd.openHotspotSettings());
                        },
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 46),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(13),
                          ),
                        ),
                        child: const Text('打开热点设置'),
                      )
                    : OutlinedButton(
                        key: const Key('btn_fallback_hotspot'),
                        onPressed: () {
                          if (isNoCellular) {
                            unawaited(
                              gd.disconnectCameraWifiAndSwitchToHotspot(
                                cam: cam,
                              ),
                            );
                          } else {
                            gd.setMode(GuestDropMode.lanHotspot);
                            unawaited(_launchFromAlbum());
                          }
                        },
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 46),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(13),
                          ),
                        ),
                        child: const Text('改用离线热点'),
                      ),
              ),
            ],
          ),
          if (isLanMode || isVpnBlocked || (isNoCellular && cam.isConnected)) ...[
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                if (isLanMode)
                  TextButton(
                    onPressed: () {
                      gd.setMode(GuestDropMode.cloudRelay);
                      unawaited(_launchFromAlbum());
                    },
                    child: const Text('改用 5G 快传'),
                  ),
                if (isVpnBlocked)
                  TextButton.icon(
                    key: const Key('btn_guest_open_vpn_settings'),
                    onPressed: () async {
                      final opened = await gd.openVpnSettings();
                      if (!opened && mounted) {
                        showWildlightSnackBar(
                          context,
                          '请在系统设置 → VPN 中绕过代理后重试',
                          bottomMargin: 24,
                        );
                      }
                    },
                    icon: const Icon(Icons.vpn_key_outlined, size: 15),
                    label: const Text('打开 VPN 设置'),
                  ),
                if (isNoCellular && cam.isConnected)
                  TextButton.icon(
                    key: const Key('btn_fallback_nearby_share'),
                    onPressed: _shareViaSystemNearby,
                    icon: const Icon(Icons.share_rounded, size: 15),
                    label: const Text('附近互传 / 系统分享'),
                  ),
              ],
            ),
          ],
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
        icon: const Icon(Icons.photo_camera_outlined, size: 18),
        label: const Text('连接相机'),
      );
    }

    // Idle state (only reachable when mounted with autoStart: false)
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WildlightGradientButton(
          key: const Key('btn_create_guest_drop'),
          label: '生成取图码',
          icon: const Icon(Icons.qr_code_2_rounded),
          tone: primaryTone,
          height: 48,
          onPressed: _launchFromAlbum,
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          key: const Key('btn_guest_native_share'),
          onPressed: _shareViaSystemNearby,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 44),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(13),
            ),
          ),
          icon: const Icon(Icons.share_rounded, size: 17),
          label: const Text('系统分享'),
        ),
      ],
    );
  }
}

class _OptionModePill extends StatelessWidget {
  const _OptionModePill({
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
    final activeFg =
        c.isDark ? const Color(0xFF1D0700) : c.textPrimary;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? activeBg : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: selected && !c.isDark
              ? Border.all(color: c.borderStrong)
              : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
            color: selected ? activeFg : c.textSecondary,
          ),
        ),
      ),
    );
  }
}
