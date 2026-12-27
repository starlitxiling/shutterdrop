import 'dart:async';
import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config/app_build_config.dart';
import '../share/exif_watermark_renderer.dart';
import '../state/ble_gps_controller.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../state/foreground_service_coordinator.dart';
import '../state/guest_drop_controller.dart';
import '../state/theme_mode_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'ble_gps_screen.dart';
import 'camera_pairing_sheet.dart';
import 'connect_screen.dart';
import 'fullscreen_photo_viewer.dart';
import 'gallery_screen.dart';
import 'guest_drop_screen.dart';
import 'live_shoot_review_screen.dart';
import 'media_preview_dialog.dart';
import 'shell_sheets.dart';
import 'transfer_progress_sheet.dart';
import 'widgets/optical_craft_widgets.dart';

class ShutterDropShell extends StatefulWidget {
  const ShutterDropShell({
    super.key,
    required this.cameraController,
    required this.filterController,
    required this.bleController,
    this.guestDropController,
    this.themeModeController,
    this.enableDeveloperTools,
  });

  final CameraSessionController cameraController;
  final FilterLibraryController filterController;
  final BleGpsController bleController;
  final GuestDropController? guestDropController;
  final ThemeModeController? themeModeController;
  final bool? enableDeveloperTools;

  @override
  State<ShutterDropShell> createState() => _ShutterDropShellState();
}

class _ShutterDropShellState extends State<ShutterDropShell> {
  int _tabIndex = 0;
  CameraBrand _activeBrand = CameraBrand.nikon;
  ThemeModeController? _fallbackThemeController;
  GuestDropController? _fallbackGuestDropController;
  late final ForegroundServiceCoordinator _serviceCoordinator;

  bool _transferSheetOpen = false;
  bool _gallerySelectionBarVisible = false;
  int _activeCompletedPillBatchId = -1;
  int _dismissedCompletedPillBatchId = -1;
  Timer? _completedPillTimer;
  Timer? _guestDropPillTimer;

  ThemeModeController get _effectiveThemeController =>
      widget.themeModeController ??
      (_fallbackThemeController ??= ThemeModeController());

  GuestDropController get _effectiveGuestDropController =>
      widget.guestDropController ??
      (_fallbackGuestDropController ??= GuestDropController());

  bool get _showDebugTools =>
      widget.enableDeveloperTools ?? AppBuildConfig.enableDemoSim;

  CameraBrand get _resolvedBrand {
    final cam = widget.cameraController;
    if (cam.isConnected && cam.activeBrand != CameraBrand.generic) {
      return cam.activeBrand;
    }
    return cam.savedCameras.forBrand(_activeBrand)?.brand ??
        cam.savedCameras.mostRecent?.brand ??
        _activeBrand;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_effectiveGuestDropController.init());
    _serviceCoordinator = ForegroundServiceCoordinator(
      cameraController: widget.cameraController,
      bleController: widget.bleController,
      guestDropController: _effectiveGuestDropController,
      onOpenTransferProgress: () => _openTransferSheet(),
      onOpenGallery: () {
        if (mounted) _switchTab(1);
      },
      onOpenGuestDrop: () => _openGuestDropScreen(),
    )..start();
    widget.cameraController.addListener(_onControllersChanged);
    _effectiveGuestDropController.addListener(_onControllersChanged);
  }

  @override
  void dispose() {
    widget.cameraController.removeListener(_onControllersChanged);
    _effectiveGuestDropController.removeListener(_onControllersChanged);
    _completedPillTimer?.cancel();
    _guestDropPillTimer?.cancel();
    _serviceCoordinator.dispose();
    _fallbackThemeController?.dispose();
    _fallbackGuestDropController?.dispose();
    super.dispose();
  }

  void _onControllersChanged() {
    if (!mounted) return;
    final batch = widget.cameraController.transferBatch;
    if (batch.isCompleted &&
        batch.batchId != _activeCompletedPillBatchId &&
        batch.batchId != _dismissedCompletedPillBatchId) {
      _activeCompletedPillBatchId = batch.batchId;
      _completedPillTimer?.cancel();
      _completedPillTimer = Timer(const Duration(milliseconds: 2500), () {
        if (!mounted) return;
        setState(() {
          _dismissedCompletedPillBatchId = batch.batchId;
        });
      });
    }

    final gdActive = _effectiveGuestDropController.hasActiveSession;
    if (gdActive && _guestDropPillTimer == null) {
      _guestDropPillTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        if (!_effectiveGuestDropController.hasActiveSession) {
          _guestDropPillTimer?.cancel();
          _guestDropPillTimer = null;
        }
        setState(() {});
      });
    } else if (!gdActive && _guestDropPillTimer != null) {
      _guestDropPillTimer?.cancel();
      _guestDropPillTimer = null;
    }
  }

  void _switchTab(int index) {
    setState(() => _tabIndex = index);
  }

  Future<void> _openGuidedPairingSheet({CameraBrand? initialBrand}) async {
    final pairedBrand = await CameraPairingSheet.show(
      context,
      bleController: widget.bleController,
      initialBrand: initialBrand ?? _resolvedBrand,
      startOnBrandSelection: initialBrand == null,
    );
    if (pairedBrand != null && mounted) {
      setState(() => _activeBrand = pairedBrand);
      showWildlightSnackBar(context, '配对成功，现在可点击「连接相机」');
    }
  }

  void _openSettingsSheet() {
    ShellSettingsSheet.show(
      context,
      cameraController: widget.cameraController,
      bleController: widget.bleController,
      themeModeController: _effectiveThemeController,
      activeBrand: _resolvedBrand,
      guestDropController: _effectiveGuestDropController,
      enableDeveloperTools: _showDebugTools,
      onOpenDebugTools: _openDebugToolsSheet,
      onSelectBrand: (brand) {
        if (mounted) {
          setState(() => _activeBrand = brand);
        }
      },
      onGoGallery: () => _switchTab(1),
    );
  }

  void _openDebugToolsSheet() {
    ShellDebugToolsSheet.show(
      context,
      cameraController: widget.cameraController,
      bleController: widget.bleController,
      activeBrand: _resolvedBrand,
      onGoGallery: () => _switchTab(1),
      onOpenBleGpsScreen: _openBleGpsSheet,
    );
  }

  void _openTransferSheet({bool? startExpanded}) {
    if (!mounted || _transferSheetOpen) return;
    setState(() => _transferSheetOpen = true);
    TransferSheet.show(
      context,
      controller: widget.cameraController,
      startExpanded: startExpanded,
      onGoDarkroom: _handleGoDarkroom,
      onOpenItemPreview: _openSinglePhotoPreview,
    ).whenComplete(() {
      if (mounted) {
        setState(() => _transferSheetOpen = false);
      }
    });
  }

  void _openSinglePhotoPreview(CameraMediaItem item) {
    if (!mounted) return;
    final gd = _effectiveGuestDropController;
    FullscreenPhotoViewer.show(
      context,
      initialItem: item,
      controller: widget.cameraController,
      filterController: widget.filterController,
      onQueuedDownload: () => _openTransferSheet(startExpanded: false),
      photographerCard: gd.photographerCard,
      photographerCardEnabled:
          gd.photographerCard.enabled && gd.photographerCard.hasVisibleContent,
      onOpenGuestDrop: (mediaItem) =>
          _openGuestDropScreen(initialItems: [mediaItem], autoStart: true),
      onOpenGuestDropWithWatermark: (mediaItem, style) => _openGuestDropScreen(
        initialItems: [mediaItem],
        autoStart: true,
        initialWatermarkStyleOverride: style,
      ),
    );
  }

  void _openDarkroomPreview(CameraMediaItem item) {
    if (!mounted) return;
    final gd = _effectiveGuestDropController;
    showDialog<void>(
      context: context,
      useSafeArea: false,
      builder: (_) => MediaPreviewDialog(
        item: item,
        controller: widget.cameraController,
        filterController: widget.filterController,
        onQueuedDownload: () => _openTransferSheet(startExpanded: false),
        photographerCard: gd.photographerCard,
        photographerCardEnabled:
            gd.photographerCard.enabled && gd.photographerCard.hasVisibleContent,
        onOpenGuestDrop: (mediaItem) =>
            _openGuestDropScreen(initialItems: [mediaItem], autoStart: true),
        onOpenGuestDropWithWatermark: (mediaItem, style) =>
            _openGuestDropScreen(
          initialItems: [mediaItem],
          autoStart: true,
          initialWatermarkStyleOverride: style,
        ),
      ),
    );
  }

  void _handleGoDarkroom() {
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    _switchTab(1);
    final cam = widget.cameraController;
    final latestCompleted = cam.tasks
        .where((t) => t.status == TransferStatus.completed)
        .firstOrNull;
    final targetItem = latestCompleted?.item ?? cam.filteredMedia.firstOrNull;
    if (targetItem == null) return;
    _openDarkroomPreview(targetItem);
  }

  void _goConnectAndAutoStart() {
    _switchTab(0);
    final cam = widget.cameraController;
    final brand = _resolvedBrand;
    final saved = cam.savedCameras.forBrand(brand) ?? cam.savedCameras.mostRecent;
    if (saved != null && !cam.isConnected && !cam.isConnecting) {
      unawaited(
        cam.smartDownloadConnect(
          brand: saved.brand,
          ble: widget.bleController,
        ).then((ok) {
          if (ok && mounted) _switchTab(1);
        }),
      );
    }
  }

  void _openGuestDropScreen({
    List<CameraMediaItem>? initialItems,
    bool autoStart = false,
    WatermarkStyle? initialWatermarkStyleOverride,
  }) {
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (routeContext) => GuestDropScreen(
          cameraController: widget.cameraController,
          filterController: widget.filterController,
          guestDropController: _effectiveGuestDropController,
          initialItems: initialItems,
          autoStart: autoStart,
          initialWatermarkStyleOverride: initialWatermarkStyleOverride,
          onGoConnect: () {
            Navigator.of(routeContext).pop();
            _switchTab(0);
          },
          onGoGallery: () {
            Navigator.of(routeContext).pop();
            _switchTab(1);
          },
        ),
      ),
    );
  }

  void _openBleGpsSheet() {
    _openUtilitySheet(
      title: '蓝牙伴侣',
      body: AnimatedBuilder(
        animation: widget.bleController,
        builder: (context, _) => BleGpsScreen(controller: widget.bleController),
      ),
    );
  }

  void _openUtilitySheet({
    required String title,
    required Widget body,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final sc = sheetContext.sdColors;
        return EditorialModalSheetScaffold(
          heightFactor: 0.88,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: sc.borderStrong,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
                child: Row(
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: sc.textPrimary,
                        letterSpacing: -0.35,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: sc.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(child: body),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final gd = _effectiveGuestDropController;
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.cameraController,
        widget.filterController,
        widget.bleController,
        gd,
      ]),
      builder: (context, _) {
        final c = context.sdColors;
        final cam = widget.cameraController;
        final batch = cam.transferBatch;
        final activeTransfers = cam.activeTransferCount > 0;
        final hasAnyTransferTasks =
            cam.tasks.any((t) => t.status != TransferStatus.cancelled);
        final activeBrand = _resolvedBrand;
        final cleanModel =
            formatCleanCameraModel(cam.cameraModel, cam.activeBrand);
        final isFullBleedHero = _tabIndex == 0 && !cam.isConnected;
        final isImmersiveDarkBar = isFullBleedHero ||
            (_tabIndex == 1 && cam.isConnected && !c.isDark) ||
            c.isDark;
        final hideActivityPill = _transferSheetOpen ||
            (_tabIndex == 1 && _gallerySelectionBarVisible);
        final showCompletedPill = batch.isCompleted &&
            batch.batchId == _activeCompletedPillBatchId &&
            batch.batchId != _dismissedCompletedPillBatchId;
        final bottomNavInset = MediaQuery.paddingOf(context).bottom + 74;

        return Scaffold(
          extendBody: true,
          extendBodyBehindAppBar: isFullBleedHero,
          appBar: AppBar(
            backgroundColor:
                isFullBleedHero ? Colors.transparent : c.canvas,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            systemOverlayStyle: isFullBleedHero
                ? SystemUiOverlayStyle.light
                : (c.isDark
                    ? SystemUiOverlayStyle.light
                    : SystemUiOverlayStyle.dark),
            toolbarHeight: 54,
            titleSpacing: 14,
            title: Row(
              children: [
                Flexible(
                  flex: cam.isConnected ? 3 : 1,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: WildlightSealWordmark(onLightPhoto: isFullBleedHero),
                  ),
                ),
                if (cam.isConnected) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    flex: 2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: c.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: c.success.withValues(alpha: 0.22),
                              shape: BoxShape.circle,
                            ),
                            child: Container(
                              width: 5,
                              height: 5,
                              decoration: BoxDecoration(
                                color: c.success,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              cleanModel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              // Opus §1.1: Strictly max 2 right-hand AppBar actions:
              // 1) `⇅` Transfer button ONLY shown once a transfer task exists this session
              // 2) `⋯` Settings button
              if (hasAnyTransferTasks) ...[
                _TactileSquareAction(
                  key: const Key('btn_open_transfers'),
                  tooltip: '传输',
                  icon: Icons.swap_vert_rounded,
                  hasStatusDot: activeTransfers || batch.hasPartialFailure,
                  dotColor: batch.hasPartialFailure ? c.danger : c.accent,
                  overPhoto: isFullBleedHero,
                  onPressed: () => _openTransferSheet(),
                ),
                const SizedBox(width: 6),
              ],
              _TactileSquareAction(
                key: const Key('btn_open_settings'),
                tooltip: '设置',
                icon: Icons.more_horiz_rounded,
                hasStatusDot: false,
                dotColor: c.ink,
                overPhoto: isFullBleedHero,
                onPressed: _openSettingsSheet,
              ),
              const SizedBox(width: 12),
            ],
            bottom: isFullBleedHero
                ? null
                : const PreferredSize(
                    preferredSize: Size.fromHeight(1),
                    child: Divider(height: 1),
                  ),
          ),
          body: Stack(
            children: [
              IndexedStack(
                index: _tabIndex,
                children: [
                  ConnectScreen(
                    controller: cam,
                    bleController: widget.bleController,
                    activeBrand: activeBrand,
                    onConnectedGoGallery: () => _switchTab(1),
                    onOpenGuidedPairing: _openGuidedPairingSheet,
                    onOpenItemPreview: _openSinglePhotoPreview,
                    onOpenLiveReview: () => LiveShootReviewScreen.show(
                      context,
                      controller: cam,
                      onOpenGuestDrop: (items) => _openGuestDropScreen(
                        initialItems: items,
                        autoStart: true,
                      ),
                    ),
                    onBrandRemembered: (brand) {
                      if (mounted && _activeBrand != brand) {
                        setState(() => _activeBrand = brand);
                      }
                    },
                  ),
                  GalleryScreen(
                    controller: cam,
                    filterController: widget.filterController,
                    onGoConnect: () => _switchTab(0),
                    onGoConnectAndConnect: _goConnectAndAutoStart,
                    onGoTransfers: () => _openTransferSheet(),
                    onStartedTransfer: () =>
                        _openTransferSheet(startExpanded: false),
                    photographerCard: gd.photographerCard,
                    photographerCardEnabled: gd.photographerCard.enabled &&
                        gd.photographerCard.hasVisibleContent,
                    onOpenGuestDrop: (items) => _openGuestDropScreen(
                      initialItems: items,
                      autoStart: true,
                    ),
                    onOpenGuestDropWithWatermark: (items, style) =>
                        _openGuestDropScreen(
                      initialItems: items,
                      autoStart: true,
                      initialWatermarkStyleOverride: style,
                    ),
                    onSelectionBarVisibilityChanged: (visible) {
                      if (mounted && _gallerySelectionBarVisible != visible) {
                        setState(() => _gallerySelectionBarVisible = visible);
                      }
                    },
                    isActive: _tabIndex == 1,
                  ),
                ],
              ),
              if (!hideActivityPill)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: bottomNavInset,
                  child: Center(
                    child: _WildlightActivityPill(
                      batch: batch,
                      showCompleted: showCompletedPill,
                      guestDrop: gd,
                      onOpenTransfer: () => _openTransferSheet(),
                      onOpenGuestDrop: () => _openGuestDropScreen(),
                    ),
                  ),
                ),
            ],
          ),
          bottomNavigationBar: _DualOpticalToggleDock(
            selectedIndex: _tabIndex,
            usePhotoGlass: isFullBleedHero || isImmersiveDarkBar && c.isDark,
            overHeroPhoto: isFullBleedHero,
            onSelected: _switchTab,
          ),
        );
      },
    );
  }
}

class _TactileSquareAction extends StatelessWidget {
  const _TactileSquareAction({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.hasStatusDot,
    required this.dotColor,
    required this.overPhoto,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final bool hasStatusDot;
  final Color dotColor;
  final bool overPhoto;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final bg = overPhoto ? const Color(0x6E121A14) : c.surface;
    final border = overPhoto ? const Color(0x2EFFFFFF) : c.border;
    final fg = overPhoto ? const Color(0xFFFFF8EA) : c.textPrimary;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(11),
          side: BorderSide(color: border, width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Center(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(icon, size: 18, color: fg),
                  if (hasStatusDot)
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DualOpticalToggleDock extends StatelessWidget {
  const _DualOpticalToggleDock({
    required this.selectedIndex,
    required this.usePhotoGlass,
    required this.overHeroPhoto,
    required this.onSelected,
  });

  final int selectedIndex;
  final bool usePhotoGlass;
  final bool overHeroPhoto;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final Color dockBg;
    final Color dockBorder;
    final Color activePillBg;
    final Color activePillBorder;
    final Color activeFg;
    final Color inactiveFg;
    final Color dotColor;

    if (overHeroPhoto) {
      dockBg = const Color(0x960C120E);
      dockBorder = const Color(0x22FFFFFF);
      activePillBg = const Color(0x22FFD58C);
      activePillBorder = const Color(0x36FFD58C);
      activeFg = ShutterDropPalette.honey;
      inactiveFg = const Color(0xB2FFF8EA);
      dotColor = ShutterDropPalette.honey;
    } else if (c.isDark) {
      dockBg = const Color(0xEA171A15);
      dockBorder = c.borderStrong;
      activePillBg = const Color(0x24FF6A2C);
      activePillBorder = const Color(0x40FF6A2C);
      activeFg = ShutterDropPalette.ember;
      inactiveFg = c.textSecondary;
      dotColor = ShutterDropPalette.ember;
    } else {
      dockBg = const Color(0xF0FFFDF8);
      dockBorder = const Color(0x1618211A);
      activePillBg = const Color(0x3AF4A23A);
      activePillBorder = const Color(0x52F4A23A);
      activeFg = ShutterDropPalette.mossDeep;
      inactiveFg = c.textSecondary;
      dotColor = ShutterDropPalette.mossDeep;
    }

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: Container(
              height: 54,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: dockBg,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: dockBorder, width: 1),
                boxShadow: [
                  BoxShadow(
                    color: overHeroPhoto
                        ? const Color(0x4D000000)
                        : c.shadowColor,
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final segmentWidth = constraints.maxWidth / 2;
                  return Stack(
                    children: [
                      AnimatedAlign(
                        duration: const Duration(milliseconds: 210),
                        curve: Curves.easeOutCubic,
                        alignment: selectedIndex == 0
                            ? Alignment.centerLeft
                            : Alignment.centerRight,
                        child: Container(
                          width: segmentWidth,
                          height: double.infinity,
                          decoration: BoxDecoration(
                            color: activePillBg,
                            borderRadius: BorderRadius.circular(17),
                            border: Border.all(
                              color: activePillBorder,
                              width: 1,
                            ),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          _ToggleSegmentButton(
                            label: '相机',
                            icon: selectedIndex == 0
                                ? Icons.photo_camera_rounded
                                : Icons.photo_camera_outlined,
                            selected: selectedIndex == 0,
                            activeFg: activeFg,
                            inactiveFg: inactiveFg,
                            dotColor: dotColor,
                            onTap: () => onSelected(0),
                          ),
                          _ToggleSegmentButton(
                            label: '照片',
                            icon: selectedIndex == 1
                                ? Icons.photo_library_rounded
                                : Icons.photo_library_outlined,
                            selected: selectedIndex == 1,
                            activeFg: activeFg,
                            inactiveFg: inactiveFg,
                            dotColor: dotColor,
                            onTap: () => onSelected(1),
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToggleSegmentButton extends StatelessWidget {
  const _ToggleSegmentButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.activeFg,
    required this.inactiveFg,
    required this.dotColor,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final Color activeFg;
  final Color inactiveFg;
  final Color dotColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? activeFg : inactiveFg;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          borderRadius: BorderRadius.circular(17),
          onTap: onTap,
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: fg),
                const SizedBox(width: 7),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: fg,
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 5),
                  Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WildlightActivityPill extends StatelessWidget {
  const _WildlightActivityPill({
    required this.batch,
    required this.showCompleted,
    required this.guestDrop,
    required this.onOpenTransfer,
    required this.onOpenGuestDrop,
  });

  final TransferBatchSnapshot batch;
  final bool showCompleted;
  final GuestDropController guestDrop;
  final VoidCallback onOpenTransfer;
  final VoidCallback onOpenGuestDrop;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final bool isActiveTransfer = batch.isActive;
    final bool isFailedTransfer = !isActiveTransfer && batch.hasPartialFailure;
    final bool isCompletedTransfer =
        !isActiveTransfer && !isFailedTransfer && showCompleted;
    final bool isGuestDrop = !isActiveTransfer &&
        !isFailedTransfer &&
        !isCompletedTransfer &&
        guestDrop.hasActiveSession;

    if (!isActiveTransfer &&
        !isFailedTransfer &&
        !isCompletedTransfer &&
        !isGuestDrop) {
      return const SizedBox.shrink();
    }

    final bg = c.isDark ? const Color(0xF0171A15) : const Color(0xEB142B20);
    final borderColor = c.isDark
        ? ShutterDropPalette.ember.withValues(alpha: 0.35)
        : const Color(0x28FFD58C);
    final ringColor =
        c.isDark ? ShutterDropPalette.ember : ShutterDropPalette.amber;
    final defaultFg =
        c.isDark ? c.textPrimary : ShutterDropPalette.honey;

    final Widget leading;
    final String label;
    final Color labelColor;
    final bool showChevron;
    final VoidCallback onTap;

    if (isActiveTransfer) {
      leading = SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(
          value: batch.overallProgress.clamp(0.0, 1.0),
          strokeWidth: 2.3,
          backgroundColor: ringColor.withValues(alpha: 0.22),
          valueColor: AlwaysStoppedAnimation<Color>(ringColor),
        ),
      );
      label =
          '导入 ${batch.currentIndex}/${batch.totalCount} · ${batch.progressPercent}%';
      labelColor = defaultFg;
      showChevron = true;
      onTap = onOpenTransfer;
    } else if (isFailedTransfer) {
      leading = const Icon(
        Icons.error_outline_rounded,
        size: 18,
        color: Color(0xFFFF7A66),
      );
      label = '${batch.failedCount} 张失败 · 重试';
      labelColor = const Color(0xFFFF7A66);
      showChevron = true;
      onTap = onOpenTransfer;
    } else if (isCompletedTransfer) {
      leading = const Icon(
        Icons.check_rounded,
        size: 18,
        color: Color(0xFF8FE0A6),
      );
      label = '${batch.completedCount} 张已导入';
      labelColor = const Color(0xFF8FE0A6);
      showChevron = false;
      onTap = onOpenTransfer;
    } else {
      leading = Icon(
        Icons.qr_code_2_rounded,
        size: 18,
        color: ringColor,
      );
      label = guestDrop.isBuiltInCloudRelay
          ? '送图中 · ${guestDrop.activePhotos.length} 张 · ${guestDrop.formattedRemainingCountdown}'
          : '送图中 · 已存 ${guestDrop.totalDownloadCount} · ${guestDrop.formattedRemainingCountdown}';
      labelColor = defaultFg;
      showChevron = false;
      onTap = onOpenGuestDrop;
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 260),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: const Key('pill_global_activity'),
              onTap: onTap,
              borderRadius: BorderRadius.circular(999),
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: borderColor, width: 1),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x47000000),
                      blurRadius: 16,
                      offset: Offset(0, 6),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    leading,
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'monospace',
                          color: labelColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    if (showChevron) ...[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.keyboard_arrow_up_rounded,
                        size: 16,
                        color: labelColor.withValues(alpha: 0.8),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
