import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../config/app_build_config.dart';
import '../state/ble_gps_controller.dart';
import '../state/camera_session_controller.dart';
import '../state/diagnostic_log_exporter.dart';
import '../state/guest_drop_controller.dart';
import '../state/saved_camera_store.dart';
import '../state/theme_mode_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'app_update_sheet.dart';
import 'ble_gps_screen.dart';
import 'camera_pairing_sheet.dart';
import 'photographer_card_sheets.dart';
import 'widgets/optical_craft_widgets.dart';

String shortBrandLabel(CameraBrand brand) => switch (brand) {
      CameraBrand.nikon => '尼康',
      CameraBrand.hasselblad => '哈苏',
      CameraBrand.sony => '索尼',
      CameraBrand.canon => '佳能',
      CameraBrand.fujifilm => '富士',
      CameraBrand.generic => '相机',
    };

class ShellSettingsSheet extends StatefulWidget {
  const ShellSettingsSheet({
    super.key,
    required this.cameraController,
    required this.bleController,
    required this.themeModeController,
    required this.activeBrand,
    required this.onSelectBrand,
    required this.onGoGallery,
    this.guestDropController,
    this.enableDeveloperTools = false,
    this.onOpenDebugTools,
  });

  final CameraSessionController cameraController;
  final BleGpsController bleController;
  final ThemeModeController themeModeController;
  final CameraBrand activeBrand;
  final ValueChanged<CameraBrand> onSelectBrand;
  final VoidCallback onGoGallery;
  final GuestDropController? guestDropController;
  final bool enableDeveloperTools;
  final VoidCallback? onOpenDebugTools;

  static Future<void> show(
    BuildContext context, {
    required CameraSessionController cameraController,
    required BleGpsController bleController,
    required ThemeModeController themeModeController,
    required CameraBrand activeBrand,
    required ValueChanged<CameraBrand> onSelectBrand,
    required VoidCallback onGoGallery,
    GuestDropController? guestDropController,
    bool enableDeveloperTools = false,
    VoidCallback? onOpenDebugTools,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (_) => ShellSettingsSheet(
        cameraController: cameraController,
        bleController: bleController,
        themeModeController: themeModeController,
        activeBrand: activeBrand,
        onSelectBrand: onSelectBrand,
        onGoGallery: onGoGallery,
        guestDropController: guestDropController,
        enableDeveloperTools: enableDeveloperTools,
        onOpenDebugTools: onOpenDebugTools,
      ),
    );
  }

  @override
  State<ShellSettingsSheet> createState() => _ShellSettingsSheetState();
}

class _ShellSettingsSheetState extends State<ShellSettingsSheet> {
  static bool _developerUnlockedByTaps = false;
  int _versionTapCount = 0;

  Future<void> _confirmForgetCamera(
    BuildContext context,
    CameraSessionController cam,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) {
        final dc = dialogCtx.sdColors;
        return AlertDialog(
          backgroundColor: dc.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: dc.border),
          ),
          title: Text(
            '清除已保存相机记录？',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              fontFamilyFallback: ShutterDropPalette.serifFontFallback,
              color: dc.textPrimary,
            ),
          ),
          content: Text(
            '清除后下次需要重新配对 ${shortBrandLabel(widget.activeBrand)} 相机。',
            style: TextStyle(
              fontSize: 13.5,
              height: 1.5,
              color: dc.textSecondary,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              key: const Key('btn_confirm_forget_camera'),
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              style: TextButton.styleFrom(foregroundColor: dc.danger),
              child: const Text(
                '清除记录',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        );
      },
    );
    if (confirmed == true) {
      await cam.savedCameras.removeBrand(widget.activeBrand);
      if (mounted) {
        setState(() {});
        showWildlightSnackBar(this.context, '已清除相机配对记录', bottomMargin: 24);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.cameraController;
    final gd = widget.guestDropController;
    final showDevEntry =
        (widget.enableDeveloperTools || _developerUnlockedByTaps) &&
            widget.onOpenDebugTools != null;

    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.themeModeController,
        cam,
        cam.savedCameras,
        if (gd != null) gd,
      ]),
      builder: (context, _) {
        final c = context.sdColors;
        final savedCameras = cam.savedCameras.all;
        final currentThemeMode = widget.themeModeController.themeMode;
        final card = gd?.photographerCard ?? const PhotographerCard();
        final activeTrack =
            c.isDark ? ShutterDropPalette.ember : ShutterDropPalette.moss;

        return EditorialModalSheetScaffold(
          heightFactor: 0.86,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const TopoContourBackdrop(opacity: 0.16),
              Column(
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
                          '设置',
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w900,
                            fontFamilyFallback:
                                ShutterDropPalette.serifFontFallback,
                            color: c.textPrimary,
                            letterSpacing: -0.2,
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
                  const Divider(height: 1),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                      children: [
                        // Group 1: ATMOSPHERE · 界面氛围
                        const _SectionMicroLabel('ATMOSPHERE · 界面氛围'),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: _ThemePreviewCard(
                                key: const Key('theme_mode_light'),
                                mode: ThemeMode.light,
                                label: '晨雾 · 日间',
                                subtitle: '明亮自然光 · 户外取景',
                                assetPath: WildlightAssets.cloudSea,
                                selected: currentThemeMode == ThemeMode.light,
                                onTap: () => widget.themeModeController
                                    .setThemeMode(ThemeMode.light),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: _ThemePreviewCard(
                                key: const Key('theme_mode_dark'),
                                mode: ThemeMode.dark,
                                label: '暗房 · 夜间',
                                subtitle: '玄武岩黑 · 安全灯橙',
                                assetPath: WildlightAssets.milkyWay,
                                selected: currentThemeMode == ThemeMode.dark,
                                onTap: () => widget.themeModeController
                                    .setThemeMode(ThemeMode.dark),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        _SystemThemeFollowRow(
                          key: const Key('theme_mode_system'),
                          selected: currentThemeMode == ThemeMode.system,
                          onTap: () => widget.themeModeController
                              .setThemeMode(ThemeMode.system),
                        ),
                        const SizedBox(height: 18),

                        // Group 2: CAMERA · 我的相机
                        const _SectionMicroLabel('CAMERA · 我的相机'),
                        const SizedBox(height: 8),
                        TactileSurfaceCard(
                          radius: 18,
                          child: Column(
                            children: [
                              for (var i = 0; i < savedCameras.length; i++) ...[
                                if (i > 0)
                                  const Divider(height: 1, indent: 64),
                                _SavedCameraRow(
                                  profile: savedCameras[i],
                                  isSelected: savedCameras[i].brand ==
                                      widget.activeBrand,
                                  onTap: () {
                                    widget.onSelectBrand(savedCameras[i].brand);
                                    Navigator.of(context).pop();
                                  },
                                ),
                              ],
                              if (savedCameras.isNotEmpty)
                                const Divider(height: 1, indent: 64),
                              _AutoSleepSwitchRow(
                                brand: widget.activeBrand,
                                enabled: cam.autoSleepOnClose,
                                onChanged: (value) => cam.setAutoSleepOnClose(
                                  value,
                                  brand: widget.activeBrand,
                                ),
                              ),
                              const Divider(height: 1, indent: 64),
                              _SheetActionRow(
                                key: const Key('row_settings_ble_gps'),
                                icon: Icons.my_location_rounded,
                                title: '蓝牙位置与时间同步',
                                subtitle: widget.bleController.isGpsSyncEnabled
                                    ? '已开启 · 外出拍摄自动写入 GPS 轨迹'
                                    : '将手机 GPS 与时间通过蓝牙写入相机照片',
                                onTap: () {
                                  final rootContext =
                                      Navigator.of(context).context;
                                  Navigator.of(context).pop();
                                  showModalBottomSheet<void>(
                                    context: rootContext,
                                    isScrollControlled: true,
                                    useSafeArea: true,
                                    backgroundColor: Colors.transparent,
                                    builder: (sheetCtx) {
                                      final sc = sheetCtx.sdColors;
                                      return EditorialModalSheetScaffold(
                                        child: SizedBox(
                                          height: MediaQuery.sizeOf(sheetCtx)
                                                  .height *
                                              0.82,
                                          child: Column(
                                            children: [
                                              Padding(
                                                padding:
                                                    const EdgeInsets.fromLTRB(
                                                  20,
                                                  12,
                                                  12,
                                                  6,
                                                ),
                                                child: Row(
                                                  children: [
                                                    Expanded(
                                                      child: Text(
                                                        '蓝牙位置与时间同步',
                                                        style: TextStyle(
                                                          fontSize: 18,
                                                          fontWeight:
                                                              FontWeight.w900,
                                                          fontFamilyFallback:
                                                              ShutterDropPalette
                                                                  .serifFontFallback,
                                                          color: sc.textPrimary,
                                                        ),
                                                      ),
                                                    ),
                                                    IconButton(
                                                      onPressed: () =>
                                                          Navigator.of(sheetCtx)
                                                              .pop(),
                                                      icon: Icon(
                                                        Icons.close_rounded,
                                                        color: sc.textSecondary,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              Expanded(
                                                child: BleGpsScreen(
                                                  controller:
                                                      widget.bleController,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  );
                                },
                              ),
                              const Divider(height: 1, indent: 64),
                              _SheetActionRow(
                                key: const Key('btn_settings_pair_camera'),
                                icon: Icons.add_rounded,
                                highlightAccent: true,
                                title: '添加或配对新相机',
                                subtitle: '选择品牌并完成蓝牙一次配对',
                                onTap: () async {
                                  final rootContext =
                                      Navigator.of(context).context;
                                  Navigator.of(context).pop();
                                  final pairedBrand =
                                      await CameraPairingSheet.show(
                                    rootContext,
                                    bleController: widget.bleController,
                                    initialBrand: widget.activeBrand,
                                    startOnBrandSelection: true,
                                  );
                                  if (pairedBrand != null) {
                                    widget.onSelectBrand(pairedBrand);
                                  }
                                },
                              ),
                              if (savedCameras.isNotEmpty) ...[
                                const Divider(height: 1, indent: 64),
                                _SheetActionRow(
                                  key: const Key('btn_settings_forget_camera'),
                                  icon: Icons.link_off_rounded,
                                  title: '清除已保存相机记录',
                                  subtitle: '换新手机或重配当前品牌相机时使用',
                                  onTap: () =>
                                      _confirmForgetCamera(context, cam),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 18),

                        // Group 3: GUEST DROP · 送给路人 (Opus §4.1: strictly 2 rows)
                        if (gd != null) ...[
                          const _SectionMicroLabel('GUEST DROP · 送给路人'),
                          const SizedBox(height: 8),
                          TactileSurfaceCard(
                            radius: 18,
                            child: Column(
                              children: [
                                _buildPhotographerCardSettingsRow(
                                  context: context,
                                  c: c,
                                  gd: gd,
                                  card: card,
                                  activeTrack: activeTrack,
                                ),
                                const Divider(height: 1, indent: 64),
                                _SheetActionRow(
                                  key: const Key(
                                      'row_settings_guest_drop_advanced'),
                                  icon: Icons.tune_rounded,
                                  title: '送图高级设置',
                                  subtitle: '默认画质 · 热点有效期 · 自建中转',
                                  onTap: () =>
                                      GuestDropAdvancedSettingsSheet.show(
                                    context,
                                    guestDropController: gd,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 18),
                        ],

                        // Group 4: ABOUT · 关于
                        const _SectionMicroLabel('ABOUT · 关于'),
                        const SizedBox(height: 8),
                        TactileSurfaceCard(
                          radius: 18,
                          child: Column(
                            children: [
                              _SheetActionRow(
                                key: const Key('row_check_update'),
                                icon: Icons.system_update_alt_rounded,
                                title: '检查版本更新',
                                subtitle:
                                    '当前 v${AppBuildConfig.appVersion} · 获取最新正式包',
                                onTap: () {
                                  final rootContext =
                                      Navigator.of(context).context;
                                  Navigator.of(context).pop();
                                  showModalBottomSheet<void>(
                                    context: rootContext,
                                    isScrollControlled: true,
                                    useSafeArea: true,
                                    showDragHandle: false,
                                    backgroundColor: Colors.transparent,
                                    builder: (_) => const AppUpdateSheet(),
                                  );
                                },
                              ),
                              const Divider(height: 1, indent: 64),
                              _SheetActionRow(
                                key: const Key('row_export_diagnostic_log'),
                                icon: Icons.description_outlined,
                                title: '导出连接诊断日志',
                                subtitle: '仅含脱敏状态与错误，隐藏密码与定位',
                                onTap: () async {
                                  final msg =
                                      await DiagnosticLogExporter.exportReport(
                                    cameraController: widget.cameraController,
                                    bleController: widget.bleController,
                                  );
                                  if (context.mounted) {
                                    showWildlightSnackBar(
                                      context,
                                      msg,
                                      bottomMargin: 24,
                                    );
                                  }
                                },
                              ),
                              if (showDevEntry) ...[
                                const Divider(height: 1, indent: 64),
                                _SheetActionRow(
                                  key: const Key('btn_open_debug_tools'),
                                  icon: Icons.bug_report_outlined,
                                  title: '开发者工具',
                                  subtitle: '蓝牙诊断日志与离线虚拟相机',
                                  onTap: () {
                                    Navigator.of(context).pop();
                                    widget.onOpenDebugTools?.call();
                                  },
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        Center(
                          child: GestureDetector(
                            key: const Key('btn_version_unlock_dev'),
                            onTap: () {
                              if (_developerUnlockedByTaps ||
                                  widget.onOpenDebugTools == null) {
                                return;
                              }
                              _versionTapCount++;
                              if (_versionTapCount >= 7) {
                                setState(() => _developerUnlockedByTaps = true);
                                showWildlightSnackBar(
                                  context,
                                  '已开启开发者工具',
                                  bottomMargin: 24,
                                );
                              }
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              child: Text(
                                'SHUTTERDROP · V${AppBuildConfig.appVersion} · OPTICAL COMPANION',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.textMuted,
                                  letterSpacing: 1.4,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPhotographerCardSettingsRow({
    required BuildContext context,
    required ShutterDropPalette c,
    required GuestDropController gd,
    required PhotographerCard card,
    required Color activeTrack,
  }) {
    if (!card.isConfigured) {
      return InkWell(
        key: const Key('row_settings_photographer_card'),
        onTap: () => PhotographerCardEditorSheet.show(
          context,
          guestDropController: gd,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: c.accentSoft,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(
                      Icons.badge_outlined,
                      size: 19,
                      color: c.accent,
                    ),
                  ),
                  Positioned(
                    right: -2,
                    top: -2,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: c.accent,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.surface, width: 1.5),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '设置摄影师名片',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '送图时自动附上署名与主页，路人不用加微信',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.chevron_right_rounded, size: 20, color: c.accent),
            ],
          ),
        ),
      );
    }

    final isOn = card.enabled;
    final socialLine = [
      if (card.platform.trim().isNotEmpty) card.platform.trim(),
      if (card.formattedHandle.isNotEmpty) card.formattedHandle,
    ].join(' ');

    return InkWell(
      key: const Key('row_settings_photographer_card'),
      onTap: () => PhotographerCardEditorSheet.show(
        context,
        guestDropController: gd,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: isOn ? c.accentSoft : c.surfaceElevated,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(
                Icons.badge_outlined,
                size: 19,
                color: isOn ? c.accent : c.textMuted,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    card.displayName.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      fontFamilyFallback: ShutterDropPalette.serifFontFallback,
                      color: isOn ? c.textPrimary : c.textMuted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isOn
                        ? (socialLine.isNotEmpty ? socialLine : '已开启送图附带')
                        : '送图时不附带',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontFamily: isOn ? 'monospace' : null,
                      color: isOn ? c.textSecondary : c.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '送图附带',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    color: isOn ? c.accent : c.textMuted,
                  ),
                ),
                SizedBox(
                  height: 32,
                  child: Switch(
                    key: const Key('switch_settings_photographer_card'),
                    value: isOn,
                    activeThumbColor: Colors.white,
                    activeTrackColor: activeTrack,
                    onChanged: (enabled) => gd.updatePhotographerCard(
                      card.copyWith(enabled: enabled),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class ShellDebugToolsSheet extends StatelessWidget {
  const ShellDebugToolsSheet({
    super.key,
    required this.cameraController,
    required this.bleController,
    required this.activeBrand,
    required this.onGoGallery,
    required this.onOpenBleGpsScreen,
  });

  final CameraSessionController cameraController;
  final BleGpsController bleController;
  final CameraBrand activeBrand;
  final VoidCallback onGoGallery;
  final VoidCallback onOpenBleGpsScreen;

  static Future<void> show(
    BuildContext context, {
    required CameraSessionController cameraController,
    required BleGpsController bleController,
    required CameraBrand activeBrand,
    required VoidCallback onGoGallery,
    required VoidCallback onOpenBleGpsScreen,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (_) => ShellDebugToolsSheet(
        cameraController: cameraController,
        bleController: bleController,
        activeBrand: activeBrand,
        onGoGallery: onGoGallery,
        onOpenBleGpsScreen: onOpenBleGpsScreen,
      ),
    );
  }

  void _openPowerOffGuideDialog(BuildContext rootContext) {
    final cam = cameraController;
    final profile = PowerOffWakeupCatalog.forBrand(activeBrand);
    final brandName = shortBrandLabel(activeBrand);

    showModalBottomSheet<void>(
      context: rootContext,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final sc = sheetContext.sdColors;
        return EditorialModalSheetScaffold(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$brandName关机唤醒设置引导',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: sc.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    profile.cameraMenuPath,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.5,
                      color: sc.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    profile.speedNote,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: sc.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const Key('btn_ble_wake_connect'),
                      onPressed: cam.isConnecting
                          ? null
                          : () async {
                              Navigator.of(sheetContext).pop();
                              final ok = await cam.wakePowerOffCameraAndConnect(
                                brand: activeBrand,
                                ble: bleController,
                                simulated: false,
                              );
                              if (ok) {
                                onGoGallery();
                              }
                            },
                      child: const Text('BLE 唤醒真机'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton(
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      child: const Text('关闭'),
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

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    const simEntries = [
      (
        brand: CameraBrand.hasselblad,
        title: '哈苏 X2D 100C',
        subtitle: '内置 1TB SSD + CFexpress · .3FR / .FFF',
      ),
      (
        brand: CameraBrand.sony,
        title: '索尼 α7R V',
        subtitle: '高速无线 + CFexpress · .ARW / .HIF',
      ),
      (
        brand: CameraBrand.nikon,
        title: '尼康 Z5',
        subtitle: '双 SD 卡槽 + 蓝牙定位 · .NEF / .MOV',
      ),
      (
        brand: CameraBrand.canon,
        title: '佳能 EOS R5',
        subtitle: '双卡槽无线直连 · .CR3 / .MP4',
      ),
      (
        brand: CameraBrand.fujifilm,
        title: '富士 X-T5',
        subtitle: '双卡槽胶片直出 · .RAF / .JPG',
      ),
    ];

    return AnimatedBuilder(
      animation: cameraController,
      builder: (context, _) {
        final cam = cameraController;
        return EditorialModalSheetScaffold(
          heightFactor: 0.85,
          child: Column(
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
                      '开发者调试工具',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                        letterSpacing: -0.35,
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
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
                  children: [
                    const _SectionMicroLabel('BLE DIAGNOSTICS'),
                    const SizedBox(height: 8),
                    TactileSurfaceCard(
                      radius: 18,
                      child: Column(
                        children: [
                          _SheetActionRow(
                            key: const Key('btn_open_ble_gps'),
                            icon: Icons.bluetooth_connected_rounded,
                            title: '蓝牙伴侣 & GATT 诊断日志',
                            subtitle: '查看底层特征值、模拟配对与定位写入测试',
                            onTap: () {
                              Navigator.of(context).pop();
                              onOpenBleGpsScreen();
                            },
                          ),
                          const Divider(height: 1, indent: 64),
                          _SheetActionRow(
                            key: const Key('btn_sim_power_off_wake'),
                            icon: Icons.bolt_rounded,
                            title: '模拟关机唤醒',
                            subtitle: '离线验证关机 BLE 唤醒与「远程休眠」流程',
                            onTap: () async {
                              Navigator.of(context).pop();
                              final ok = await cam.wakePowerOffCameraAndConnect(
                                brand: activeBrand,
                                ble: bleController,
                                simulated: true,
                              );
                              if (ok) {
                                onGoGallery();
                              }
                            },
                          ),
                          const Divider(height: 1, indent: 64),
                          _SheetActionRow(
                            key: const Key('row_power_off_guide'),
                            icon: Icons.tune_rounded,
                            title: '${shortBrandLabel(activeBrand)}关机唤醒设置引导',
                            subtitle: '查看菜单路径与手动 BLE 唤醒真机按钮',
                            onTap: () {
                              final rootContext = Navigator.of(context).context;
                              Navigator.of(context).pop();
                              _openPowerOffGuideDialog(rootContext);
                            },
                          ),
                          if (cam.connectionKind ==
                              CameraConnectionKind.ftpReceiver) ...[
                            const Divider(height: 1, indent: 64),
                            _SheetActionRow(
                              key: const Key('btn_ftp_push_another'),
                              icon: Icons.add_a_photo_outlined,
                              title: '触发相机 FTP 推图（索尼 α7R V）',
                              subtitle: '在 FTP 接收模式下模拟推送一张新照片',
                              onTap: () {
                                Navigator.of(context).pop();
                                cam.simulateFtpPush(
                                  senderBrand: CameraBrand.sony,
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    const _SectionMicroLabel('VIRTUAL CAMERAS'),
                    const SizedBox(height: 8),
                    TactileSurfaceCard(
                      radius: 18,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
                            child: Text(
                              '五品牌离线虚拟相机',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                          const Divider(height: 1),
                          for (var i = 0; i < simEntries.length; i++) ...[
                            if (i > 0) const Divider(height: 1, indent: 64),
                            _SimulatorEntryRow(
                              key: Key('btn_sim_${simEntries[i].brand.name}'),
                              brand: simEntries[i].brand,
                              title: simEntries[i].title,
                              subtitle: simEntries[i].subtitle,
                              enabled: !cam.isConnecting,
                              onTap: () async {
                                Navigator.of(context).pop();
                                final ok = await cam.connectBrandSimulator(
                                  simEntries[i].brand,
                                );
                                if (ok) {
                                  onGoGallery();
                                }
                              },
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
        );
      },
    );
  }
}

class _SectionMicroLabel extends StatelessWidget {
  const _SectionMicroLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.5,
          color: c.textMuted,
        ),
      ),
    );
  }
}

class _ThemePreviewCard extends StatelessWidget {
  const _ThemePreviewCard({
    super.key,
    required this.mode,
    required this.label,
    required this.subtitle,
    required this.assetPath,
    required this.selected,
    required this.onTap,
  });

  final ThemeMode mode;
  final String label;
  final String subtitle;
  final String assetPath;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final isLight = mode == ThemeMode.light;
    final activeColor =
        isLight ? ShutterDropPalette.amber : ShutterDropPalette.ember;
    final checkFg =
        isLight ? const Color(0xFF2A1604) : const Color(0xFF1D0700);

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          height: 136,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? activeColor : c.borderStrong,
              width: selected ? 2.4 : 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: selected
                    ? activeColor.withValues(alpha: 0.25)
                    : c.shadowColor,
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.asset(assetPath, fit: BoxFit.cover),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0.22, 0.96],
                    colors: [Color(0x18000000), Color(0xBF090B09)],
                  ),
                ),
              ),
              Positioned(
                top: 10,
                left: 10,
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: const Color(0x45FFFFFF),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    isLight
                        ? Icons.wb_sunny_rounded
                        : Icons.nights_stay_rounded,
                    size: 16,
                    color: isLight
                        ? ShutterDropPalette.honey
                        : const Color(0xFFFF8A4C),
                  ),
                ),
              ),
              Positioned(
                top: 11,
                right: 11,
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? activeColor : Colors.transparent,
                    border: selected
                        ? null
                        : Border.all(color: Colors.white70, width: 1.5),
                  ),
                  child: selected
                      ? Icon(Icons.check_rounded, size: 14, color: checkFg)
                      : null,
                ),
              ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 10,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        fontFamilyFallback:
                            ShutterDropPalette.serifFontFallback,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10.5,
                        color: Color(0xDCFFF8EA),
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
}

class _SystemThemeFollowRow extends StatelessWidget {
  const _SystemThemeFollowRow({
    super.key,
    required this.selected,
    required this.onTap,
  });

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Material(
      color: selected ? c.accentSoft : c.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? c.accent : c.border,
              width: selected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.brightness_auto_outlined,
                size: 18,
                color: selected ? c.accent : c.textSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '跟随系统外观',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                    Text(
                      '自动随设备浅色 / 深色模式切换氛围',
                      style: TextStyle(
                        fontSize: 11,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                Icon(Icons.check_circle_rounded, size: 18, color: c.accent)
              else
                Icon(Icons.radio_button_unchecked_rounded,
                    size: 18, color: c.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}

class _SavedCameraRow extends StatelessWidget {
  const _SavedCameraRow({
    required this.profile,
    required this.isSelected,
    required this.onTap,
  });

  final SavedCameraProfile profile;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final raw = (profile.bleDeviceName?.isNotEmpty == true)
        ? profile.bleDeviceName!
        : profile.displayName;
    final name = formatCleanCameraModel(raw, profile.brand);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            BrandMonogramBadge(brand: profile.brand, size: 34),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${shortBrandLabel(profile.brand)} · 已配对保存',
                    style: TextStyle(
                      fontSize: 12,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (isSelected)
              Icon(
                Icons.check_rounded,
                size: 18,
                color: c.success,
              ),
          ],
        ),
      ),
    );
  }
}

class _AutoSleepSwitchRow extends StatelessWidget {
  const _AutoSleepSwitchRow({
    required this.brand,
    required this.enabled,
    required this.onChanged,
  });

  final CameraBrand brand;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final supported = CameraSessionController.brandSupportsRemoteSleep(brand);
    final activeTrack =
        c.isDark ? ShutterDropPalette.ember : ShutterDropPalette.moss;

    return Opacity(
      opacity: supported ? 1.0 : 0.52,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: c.surfaceElevated,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: c.border, width: 1),
              ),
              child: Icon(
                Icons.bedtime_rounded,
                size: 18,
                color: c.textPrimary,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '划掉 App 时让相机休眠',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    supported
                        ? '划掉应用后让相机远程待机；半按快门即可唤醒'
                        : '当前机型暂不支持远程休眠',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch(
              key: const Key('switch_auto_sleep_on_close'),
              value: supported && enabled,
              activeThumbColor: Colors.white,
              activeTrackColor: activeTrack,
              onChanged: supported ? onChanged : null,
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetActionRow extends StatelessWidget {
  const _SheetActionRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.highlightAccent = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool highlightAccent;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: highlightAccent ? c.accentSoft : c.surfaceElevated,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: highlightAccent
                      ? c.accent.withValues(alpha: 0.30)
                      : c.border,
                  width: 1,
                ),
              ),
              child: Icon(
                icon,
                size: 18,
                color: highlightAccent ? c.accent : c.textPrimary,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: c.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}

class _SimulatorEntryRow extends StatelessWidget {
  const _SimulatorEntryRow({
    super.key,
    required this.brand,
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.onTap,
  });

  final CameraBrand brand;
  final String title;
  final String subtitle;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return InkWell(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            BrandMonogramBadge(brand: brand, size: 34),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: c.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}
