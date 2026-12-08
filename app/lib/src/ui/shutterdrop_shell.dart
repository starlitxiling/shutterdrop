import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config/app_build_config.dart';
import '../state/ble_gps_controller.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../state/theme_mode_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'ble_gps_screen.dart';
import 'camera_pairing_sheet.dart';
import 'connect_screen.dart';
import 'gallery_screen.dart';
import 'shell_sheets.dart';
import 'transfers_screen.dart';
import 'widgets/optical_craft_widgets.dart';

class ShutterDropShell extends StatefulWidget {
  const ShutterDropShell({
    super.key,
    required this.cameraController,
    required this.filterController,
    required this.bleController,
    this.themeModeController,
    this.enableDeveloperTools,
  });

  final CameraSessionController cameraController;
  final FilterLibraryController filterController;
  final BleGpsController bleController;
  final ThemeModeController? themeModeController;
  final bool? enableDeveloperTools;

  @override
  State<ShutterDropShell> createState() => _ShutterDropShellState();
}

class _ShutterDropShellState extends State<ShutterDropShell> {
  int _tabIndex = 0;
  CameraBrand _activeBrand = CameraBrand.nikon;
  ThemeModeController? _fallbackThemeController;

  ThemeModeController get _effectiveThemeController =>
      widget.themeModeController ??
      (_fallbackThemeController ??= ThemeModeController());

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
  void dispose() {
    _fallbackThemeController?.dispose();
    super.dispose();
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('配对成功，现在可点击连接查看照片')),
      );
    }
  }

  void _openSettingsSheet() {
    ShellSettingsSheet.show(
      context,
      cameraController: widget.cameraController,
      bleController: widget.bleController,
      themeModeController: _effectiveThemeController,
      activeBrand: _resolvedBrand,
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

  void _openTransfersSheet() {
    _openUtilitySheet(
      title: '传输队列',
      body: AnimatedBuilder(
        animation: widget.cameraController,
        builder: (context, _) =>
            TransfersScreen(controller: widget.cameraController),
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
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.cameraController,
        widget.filterController,
        widget.bleController,
      ]),
      builder: (context, _) {
        final c = context.sdColors;
        final cam = widget.cameraController;
        final activeTransfers = cam.activeTransferCount > 0;
        final bleConnected = widget.bleController.isConnected;
        final activeBrand = _resolvedBrand;
        final cleanModel =
            formatCleanCameraModel(cam.cameraModel, cam.activeBrand);
        final isFullBleedHero = _tabIndex == 0 && !cam.isConnected;
        final isImmersiveDarkBar = isFullBleedHero ||
            (_tabIndex == 1 && cam.isConnected && !c.isDark) ||
            c.isDark;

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
              if (widget.themeModeController != null && !cam.isConnected) ...[
                _MoodPillAction(
                  isDark: c.isDark,
                  overPhoto: isFullBleedHero,
                  onTap: () => widget.themeModeController!.setThemeMode(
                    c.isDark ? ThemeMode.light : ThemeMode.dark,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              _TactileSquareAction(
                key: const Key('btn_open_transfers'),
                tooltip: '传输队列',
                icon: Icons.swap_vert_rounded,
                hasStatusDot: activeTransfers,
                dotColor: c.accent,
                overPhoto: isFullBleedHero,
                onPressed: _openTransfersSheet,
              ),
              if (_showDebugTools) ...[
                const SizedBox(width: 6),
                _TactileSquareAction(
                  key: const Key('btn_open_debug_tools'),
                  tooltip: '开发者工具',
                  icon: Icons.bug_report_outlined,
                  hasStatusDot: bleConnected,
                  dotColor: c.success,
                  overPhoto: isFullBleedHero,
                  onPressed: _openDebugToolsSheet,
                ),
              ],
              const SizedBox(width: 6),
              _TactileSquareAction(
                key: const Key('btn_open_settings'),
                tooltip: '设置与更多',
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
          body: IndexedStack(
            index: _tabIndex,
            children: [
              ConnectScreen(
                controller: cam,
                bleController: widget.bleController,
                activeBrand: activeBrand,
                onConnectedGoGallery: () => _switchTab(1),
                onOpenGuidedPairing: _openGuidedPairingSheet,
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
                onGoTransfers: _openTransfersSheet,
                isActive: _tabIndex == 1,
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

class _MoodPillAction extends StatelessWidget {
  const _MoodPillAction({
    required this.isDark,
    required this.overPhoto,
    required this.onTap,
  });

  final bool isDark;
  final bool overPhoto;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final fg = overPhoto ? const Color(0xFFFFF8EA) : c.textPrimary;
    final bg = overPhoto ? const Color(0x6E121A14) : c.surface;
    final border = overPhoto ? const Color(0x2EFFFFFF) : c.border;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: border, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isDark ? Icons.nights_stay_rounded : Icons.wb_sunny_rounded,
                size: 13.5,
                color: isDark
                    ? ShutterDropPalette.ember
                    : ShutterDropPalette.honey,
              ),
              const SizedBox(width: 5),
              Text(
                isDark ? '暗房' : '晨雾',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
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
