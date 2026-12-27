import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../state/ble_gps_controller.dart';
import '../state/camera_session_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'camera_pairing_sheet.dart';
import 'widgets/optical_craft_widgets.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    super.key,
    required this.controller,
    this.bleController,
    required this.onConnectedGoGallery,
    this.onConnectedGoTransfers,
    this.onOpenBleCompanion,
    this.onOpenGuidedPairing,
    this.onOpenItemPreview,
    this.onOpenLiveReview,
    this.activeBrand,
    this.onBrandRemembered,
  });

  final CameraSessionController controller;
  final BleGpsController? bleController;
  final VoidCallback onConnectedGoGallery;
  final VoidCallback? onConnectedGoTransfers;
  final VoidCallback? onOpenBleCompanion;
  final Future<void> Function({CameraBrand? initialBrand})? onOpenGuidedPairing;
  final ValueChanged<CameraMediaItem>? onOpenItemPreview;
  final VoidCallback? onOpenLiveReview;
  final CameraBrand? activeBrand;
  final ValueChanged<CameraBrand>? onBrandRemembered;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

enum _ConnectStepState { pending, active, done, failed }

class _ConnectScreenState extends State<ConnectScreen> {
  BleGpsController? _fallbackBle;

  // 3-step connection tracking (Opus v0.5.1 §2.2)
  Timer? _stepTimer;
  bool _sawBleWakeup = false;
  int _lastActiveStepIndex = -1;
  int _failedStepIndex = -1;
  final List<DateTime?> _stepStartedAt = <DateTime?>[null, null, null];
  final List<int> _stepElapsedSeconds = <int>[0, 0, 0];
  String? _lastRequestedThumbId;

  BleGpsController get _effectiveBle =>
      widget.bleController ?? (_fallbackBle ??= BleGpsController());

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    widget.controller.savedCameras.addListener(_onStateChanged);
    widget.bleController?.addListener(_onBleChanged);
    _syncConnectionStepTracking();
  }

  @override
  void didUpdateWidget(covariant ConnectScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    if (oldWidget.controller.savedCameras != widget.controller.savedCameras) {
      oldWidget.controller.savedCameras.removeListener(_onStateChanged);
      widget.controller.savedCameras.addListener(_onStateChanged);
    }
    if (oldWidget.bleController != widget.bleController) {
      oldWidget.bleController?.removeListener(_onBleChanged);
      widget.bleController?.addListener(_onBleChanged);
    }
  }

  @override
  void dispose() {
    _stepTimer?.cancel();
    widget.controller.removeListener(_onControllerChanged);
    widget.controller.savedCameras.removeListener(_onStateChanged);
    widget.bleController?.removeListener(_onBleChanged);
    _fallbackBle?.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  void _onControllerChanged() {
    _syncConnectionStepTracking();
    final cam = widget.controller;
    if (cam.isConnected && cam.allMedia.isNotEmpty) {
      final latestId = cam.allMedia.first.id;
      if (_lastRequestedThumbId != latestId) {
        _lastRequestedThumbId = latestId;
        cam.ensureThumbnail(latestId);
      }
    }
    if (mounted) setState(() {});
  }

  int _resolveCurrentStepIndex(CameraSessionController cam) {
    if (cam.isLoadingMedia) return 2;
    return switch (cam.wakeupPhase) {
      WakeupPhase.bleWaking => 0,
      WakeupPhase.bindingWifi => 1,
      WakeupPhase.connectingHighSpeed => 2,
      WakeupPhase.ready => 2,
      WakeupPhase.idle => _lastActiveStepIndex >= 0 ? _lastActiveStepIndex : 1,
    };
  }

  void _syncConnectionStepTracking() {
    final cam = widget.controller;
    final active = cam.isConnecting;
    if (active) {
      if (_stepTimer == null) {
        _sawBleWakeup = cam.wakeupPhase == WakeupPhase.bleWaking;
        _failedStepIndex = -1;
        _lastActiveStepIndex = -1;
        for (var i = 0; i < 3; i++) {
          _stepStartedAt[i] = null;
          _stepElapsedSeconds[i] = 0;
        }
        _stepTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (!mounted || !widget.controller.isConnecting) {
            _stepTimer?.cancel();
            _stepTimer = null;
            return;
          }
          final idx = _resolveCurrentStepIndex(widget.controller);
          final started = _stepStartedAt[idx];
          if (started != null) {
            setState(() {
              _stepElapsedSeconds[idx] =
                  DateTime.now().difference(started).inSeconds;
            });
          }
        });
      }
      if (cam.wakeupPhase == WakeupPhase.bleWaking) {
        _sawBleWakeup = true;
      }
      final idx = _resolveCurrentStepIndex(cam);
      if (idx != _lastActiveStepIndex) {
        if (_lastActiveStepIndex >= 0 &&
            _stepStartedAt[_lastActiveStepIndex] != null) {
          _stepElapsedSeconds[_lastActiveStepIndex] = DateTime.now()
              .difference(_stepStartedAt[_lastActiveStepIndex]!)
              .inSeconds;
        }
        _lastActiveStepIndex = idx;
        _stepStartedAt[idx] ??= DateTime.now();
      }
    } else {
      if (_stepTimer != null) {
        _stepTimer?.cancel();
        _stepTimer = null;
      }
      if (cam.isConnected) {
        _failedStepIndex = -1;
        _lastActiveStepIndex = -1;
      } else if ((cam.statusError != null || cam.vpnHijackDetected) &&
          _lastActiveStepIndex >= 0 &&
          _failedStepIndex < 0) {
        _failedStepIndex = _lastActiveStepIndex;
      }
    }
  }

  void _onBleChanged() {
    final ble = widget.bleController;
    if (ble == null || !ble.isConnected || ble.isSimulatedBle) return;
    final deviceId = ble.connectedDeviceId;
    if (deviceId == null || deviceId.trim().isEmpty) return;
    final deviceName = ble.connectedDeviceName ?? deviceId;
    final inferredBrand =
        CameraWifiQrParser.inferBrandFromSsid(deviceName) ??
            widget.activeBrand ??
            CameraBrand.nikon;
    widget.onBrandRemembered?.call(inferredBrand);
    unawaited(
      widget.controller.rememberBleCompanion(
        brand: inferredBrand,
        deviceId: deviceId,
        deviceName: deviceName,
      ),
    );
  }

  CameraBrand get _resolvedBrand {
    final cam = widget.controller;
    if (cam.isConnected && cam.activeBrand != CameraBrand.generic) {
      return cam.activeBrand;
    }
    final requested = widget.activeBrand;
    if (requested != null && cam.savedCameras.forBrand(requested) != null) {
      return requested;
    }
    return cam.savedCameras.mostRecent?.brand ??
        requested ??
        CameraBrand.nikon;
  }

  String _englishBrandTag(CameraBrand brand) => switch (brand) {
        CameraBrand.nikon => 'NIKON',
        CameraBrand.hasselblad => 'HASSELBLAD',
        CameraBrand.sony => 'SONY',
        CameraBrand.canon => 'CANON',
        CameraBrand.fujifilm => 'FUJIFILM',
        CameraBrand.generic => 'CAMERA',
      };

  Future<void> _smartDownloadNow() async {
    _failedStepIndex = -1;
    final ok = await widget.controller.smartDownloadConnect(
      brand: _resolvedBrand,
      ble: _effectiveBle,
    );
    if (ok && mounted) {
      widget.onConnectedGoGallery();
    }
  }

  Future<void> _openGuidedPairing({CameraBrand? initialBrand}) async {
    final custom = widget.onOpenGuidedPairing;
    if (custom != null) {
      await custom(initialBrand: initialBrand);
      return;
    }
    final customBle = widget.onOpenBleCompanion;
    if (customBle != null) {
      customBle();
      return;
    }
    final pairedBrand = await CameraPairingSheet.show(
      context,
      bleController: _effectiveBle,
      initialBrand: initialBrand ?? _resolvedBrand,
      startOnBrandSelection: initialBrand == null,
    );
    if (pairedBrand != null && mounted) {
      widget.onBrandRemembered?.call(pairedBrand);
      showWildlightSnackBar(context, '配对成功，现在可点击「连接相机」');
    }
  }

  Future<void> _openBleCompanionOrPairing() async {
    final customBle = widget.onOpenBleCompanion;
    if (customBle != null) {
      customBle();
      return;
    }
    await _openGuidedPairing();
  }

  Future<bool> _confirmIfTransferring(CameraSessionController cam) async {
    final activeCount = cam.activeTransferCount;
    if (activeCount <= 0) return true;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final dc = dialogContext.sdColors;
        return AlertDialog(
          backgroundColor: dc.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: dc.border),
          ),
          title: Text(
            '正在导入 $activeCount 张，确定断开？',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              fontFamilyFallback: ShutterDropPalette.serifFontFallback,
              color: dc.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          content: Text(
            '断开后剩余原片会暂停导入，已导入的照片会保留在相册。',
            style: TextStyle(
              fontSize: 13.5,
              height: 1.5,
              color: dc.textSecondary,
            ),
          ),
          actions: [
            TextButton(
              key: const Key('btn_confirm_force_disconnect'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: TextButton.styleFrom(foregroundColor: dc.danger),
              child: const Text(
                '仍要断开',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            WildlightGradientButton(
              label: '继续导入',
              height: 40,
              borderRadius: 11,
              tone: dc.isDark
                  ? WildlightButtonTone.ember
                  : WildlightButtonTone.moss,
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
          ],
        );
      },
    );
    return confirmed == true;
  }

  Future<void> _handleSleepCamera(CameraSessionController cam) async {
    if (!await _confirmIfTransferring(cam)) return;
    await cam.sleepBackAndDisconnect(ble: _effectiveBle);
    if (!mounted) return;
    showWildlightSnackBar(
      context,
      '相机已休眠，下次点「连接相机」即可唤醒',
    );
  }

  Future<void> _handleDisconnectCamera(CameraSessionController cam) async {
    if (!await _confirmIfTransferring(cam)) return;
    await cam.disconnect();
    if (!mounted) return;
    showWildlightSnackBar(context, '已断开，手机 Wi-Fi 已恢复');
  }

  void _openConnectHelpSheet(CameraSessionController cam) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final sc = sheetCtx.sdColors;
        return EditorialModalSheetScaffold(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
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
                Text(
                  '连接排查建议',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    fontFamilyFallback: ShutterDropPalette.serifFontFallback,
                    color: sc.textPrimary,
                  ),
                ),
                const SizedBox(height: 10),
                _HelpBulletRow(
                  index: '1',
                  text: '若开启了代理 / VPN，请在代理里打开「绕过局域网」或暂时关闭后重试。',
                ),
                const SizedBox(height: 8),
                _HelpBulletRow(
                  index: '2',
                  text: '确认相机未同时连接另一台手机（相机热点一次仅允许 1 台设备接入）。',
                ),
                const SizedBox(height: 8),
                _HelpBulletRow(
                  index: '3',
                  text: '系统弹出「连接到相机网络」提示框时请点允许。',
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('btn_open_vpn_settings'),
                        onPressed: () async {
                          final opened = await cam.openVpnSettings();
                          if (!opened && sheetCtx.mounted) {
                            showWildlightSnackBar(
                              sheetCtx,
                              '请在系统设置 → VPN 中绕过局域网后重试',
                              bottomMargin: 24,
                            );
                          }
                        },
                        icon: const Icon(Icons.vpn_key_outlined, size: 16),
                        label: const Text('去 VPN 设置'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: WildlightGradientButton(
                        label: '重新连接',
                        height: 44,
                        borderRadius: 13,
                        tone: sc.isDark
                            ? WildlightButtonTone.ember
                            : WildlightButtonTone.moss,
                        onPressed: () {
                          Navigator.of(sheetCtx).pop();
                          unawaited(_smartDownloadNow());
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _formatRelativeTime(DateTime? capturedAt) {
    if (capturedAt == null) return '';
    final diff = DateTime.now().difference(capturedAt);
    if (diff.isNegative || diff.inMinutes < 1) return ' · 刚刚';
    if (diff.inMinutes < 60) return ' · ${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return ' · ${diff.inHours} 小时前';
    if (diff.inDays < 7) return ' · ${diff.inDays} 天前';
    return ' · ${capturedAt.month}/${capturedAt.day}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final cam = widget.controller;
    final ble = widget.bleController;
    final brand = _resolvedBrand;
    final saved =
        cam.savedCameras.forBrand(brand) ?? cam.savedCameras.mostRecent;

    if (cam.isConnected) {
      return _buildConnectedBody(c, cam);
    }

    final hasBleSaved = saved != null && saved.hasBleDevice;
    final hasWifiSaved = saved != null && saved.hasWifiCredentials;
    final isBleActive = ble?.isConnected == true;
    final isPaired = hasBleSaved || hasWifiSaved || isBleActive;

    final rawName = (ble?.connectedDeviceName?.isNotEmpty == true)
        ? ble!.connectedDeviceName!
        : (saved?.bleDeviceName?.isNotEmpty == true)
            ? saved!.bleDeviceName!
            : (saved?.wifiSsid.isNotEmpty == true)
                ? saved!.wifiSsid
                : _englishBrandTag(brand);
    final cameraDisplayName = formatCleanCameraModel(rawName, brand);

    final heroAsset = isPaired
        ? WildlightAssets.alpenglow
        : (c.isDark ? WildlightAssets.aurora : WildlightAssets.cloudSea);

    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset(
          heroAsset,
          fit: BoxFit.cover,
          alignment: const Alignment(0.15, 0.0),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0.0, 0.34, 0.56, 0.80, 1.0],
              colors: [
                const Color(0x960A141E),
                const Color(0x160A141E),
                Colors.transparent,
                const Color(0x66161108),
                c.isDark
                    ? const Color(0xEB0C0E0B)
                    : const Color(0xAA0E0C06),
              ],
            ),
          ),
        ),
        SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 92),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: constraints.maxHeight - 102 > 0
                        ? constraints.maxHeight - 102
                        : 0,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (cam.vpnHijackDetected && !isPaired)
                            _buildVpnHijackCard(c, cam)
                          else if (cam.statusError != null && !isPaired)
                            _buildErrorBanner(c, cam),
                          _buildWildlightAtmosphericHero(
                            c: c,
                            isPaired: isPaired,
                            cameraDisplayName: cameraDisplayName,
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      if (!isPaired)
                        _buildUnpairedWildlightCard(c, cam)
                      else
                        _buildPairedWildlightStack(
                          c,
                          cam,
                          brand,
                          cameraDisplayName,
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildWildlightAtmosphericHero({
    required ShutterDropPalette c,
    required bool isPaired,
    required String cameraDisplayName,
  }) {
    final eyebrowText = c.isDark
        ? (isPaired ? 'VOLCANIC DARKROOM · 待机唤醒' : 'WILDLIGHT · 极光与火山暗房')
        : (isPaired ? 'GOLDEN HOUR · 云海待命' : 'WILDLIGHT · 晨雾自然光');
    final headline = isPaired
        ? '$cameraDisplayName\n已进入野外待命'
        : '云海之上，\n等你按下快门';
    final subcopy = isPaired
        ? '相机哪怕处于关机待机，轻点即可唤醒并浏览原片。'
        : '连上你的相机，每一张风光与故事拍完即刻回到手机。';

    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 12, 6, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 18,
                height: 1.2,
                color: ShutterDropPalette.honey,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  eyebrowText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.5,
                    color: ShutterDropPalette.honey,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            headline,
            style: const TextStyle(
              fontSize: 31,
              height: 1.22,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.4,
              color: Color(0xFFFFFDF8),
              fontFamilyFallback: ShutterDropPalette.serifFontFallback,
              shadows: [
                Shadow(
                  color: Color(0x66000000),
                  blurRadius: 16,
                  offset: Offset(0, 2),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            subcopy,
            style: const TextStyle(
              fontSize: 13.5,
              height: 1.55,
              color: Color(0xE8FFF9EF),
              shadows: [
                Shadow(
                  color: Color(0x66000000),
                  blurRadius: 10,
                  offset: Offset(0, 1),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Opus §2.1: Unpaired card keeps ONLY brand strip + primary CTA (`添加相机`).
  /// Removes redundant "热点直连" and "先逛逛 45 款配方".
  Widget _buildUnpairedWildlightCard(
    ShutterDropPalette c,
    CameraSessionController cam,
  ) {
    final glassDark = c.isDark;
    final cardTitleColor = glassDark ? const Color(0xFFF2ECDF) : c.textPrimary;
    final cardSubColor = glassDark ? const Color(0xBBA9AB9C) : c.textSecondary;

    return Container(
      key: const Key('card_my_camera_hero'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        boxShadow: const [
          BoxShadow(
            color: Color(0x4D140E04),
            blurRadius: 28,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: WildlightGlassBox(
        isDarkGlass: glassDark,
        borderRadius: 24,
        backgroundColor:
            glassDark ? const Color(0xC2131712) : const Color(0xDEFFFCF4),
        borderColor:
            glassDark ? const Color(0x28F2ECDF) : const Color(0x99FFFFFF),
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: glassDark
                          ? const [Color(0xFFFF8A4C), Color(0xFFF25A1C)]
                          : const [Color(0xFFFFCF7A), Color(0xFFF08A24)],
                    ),
                    borderRadius: BorderRadius.circular(15),
                    boxShadow: [
                      BoxShadow(
                        color: glassDark
                            ? const Color(0x4DFF6A2C)
                            : const Color(0x55F08A24),
                        blurRadius: 14,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: Icon(
                    Icons.photo_camera_outlined,
                    size: 25,
                    color: glassDark
                        ? const Color(0xFF1D0700)
                        : const Color(0xFF2A1604),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '连接你的相机',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: cardTitleColor,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '首次配对约 30 秒，之后开机自动连上',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: cardSubColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  children: [
                    for (var i = 0; i < 5; i++) ...[
                      if (i > 0) const SizedBox(width: 12),
                      Text(
                        const [
                          'NIKON',
                          'SONY',
                          'CANON',
                          'FUJIFILM',
                          'HASSELBLAD',
                        ][i],
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.0,
                          color: cardSubColor.withValues(alpha: 0.85),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            WildlightGradientButton(
              key: const Key('btn_guided_pair_camera'),
              label: '添加相机',
              icon: const Icon(Icons.add_rounded),
              tone: glassDark
                  ? WildlightButtonTone.ember
                  : WildlightButtonTone.amber,
              height: 48,
              onPressed: cam.isConnecting ? null : () => _openGuidedPairing(),
            ),
          ],
        ),
      ),
    );
  }

  /// Opus §2.1 & §2.2: Paired camera card with inline 3-step live progress
  /// (`唤醒相机` -> `连接相机 Wi-Fi` -> `读取照片`) and clean error recovery.
  Widget _buildPairedWildlightStack(
    ShutterDropPalette c,
    CameraSessionController cam,
    CameraBrand brand,
    String cameraDisplayName,
  ) {
    final glassDark = c.isDark;
    final hasError = !cam.isConnecting &&
        (cam.statusError != null || cam.vpnHijackDetected);
    final showSteps = cam.isConnecting || hasError;
    final cardTitleColor = glassDark ? const Color(0xFFF2ECDF) : c.textPrimary;
    final cardSubColor = glassDark ? const Color(0xBBA9AB9C) : c.textSecondary;

    final cardBg = hasError
        ? c.dangerSoft.withValues(alpha: glassDark ? 0.92 : 0.96)
        : (glassDark ? const Color(0xC8131712) : const Color(0xE0FFFCF4));
    final cardBorder = hasError
        ? c.danger.withValues(alpha: 0.38)
        : (glassDark ? const Color(0x2AF2ECDF) : const Color(0x99FFFFFF));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const Key('card_my_camera_hero'),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            boxShadow: const [
              BoxShadow(
                color: Color(0x4D140E04),
                blurRadius: 28,
                offset: Offset(0, 12),
              ),
            ],
          ),
          child: WildlightGlassBox(
            isDarkGlass: glassDark,
            borderRadius: 24,
            backgroundColor: cardBg,
            borderColor: cardBorder,
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: glassDark
                            ? const Color(0x24FF6A2C)
                            : const Color(0x2AF4A23A),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: hasError ? c.danger : c.success,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '${_englishBrandTag(brand)} · BLE READY',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.1,
                              color: cardTitleColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    Text(
                      cam.isConnecting ? '连接中' : (hasError ? '连接中断' : '待机就绪'),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: hasError ? c.danger : cardSubColor,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  cameraDisplayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                    color: cardTitleColor,
                  ),
                ),
                const SizedBox(height: 8),

                if (showSteps) ...[
                  _buildThreeStepProgress(c, cam, hasError, cardTitleColor, cardSubColor),
                  if (hasError) ...[
                    const SizedBox(height: 10),
                    Text(
                      cam.vpnHijackDetected
                          ? '检测到代理 / VPN 拦截了相机局域网连接，请开启「绕过局域网」或暂时关闭后重试。'
                          : (cam.statusError ?? '连接相机失败，请确认相机电量与蓝牙后重试。'),
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.5,
                        color: c.danger,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ] else
                  Text(
                    '开机或关机状态下，轻点下方即可自动唤醒并读取照片。',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: cardSubColor,
                    ),
                  ),

                const SizedBox(height: 16),

                if (cam.isConnecting)
                  OutlinedButton(
                    key: const Key('btn_cancel_connect'),
                    onPressed: cam.cancelSmartConnect,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 46),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text('取消连接'),
                  )
                else if (hasError)
                  Row(
                    children: [
                      Expanded(
                        child: WildlightGradientButton(
                          key: const Key('btn_smart_download_photos'),
                          label: '重试',
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          tone: glassDark
                              ? WildlightButtonTone.ember
                              : WildlightButtonTone.moss,
                          height: 46,
                          onPressed: _smartDownloadNow,
                        ),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton(
                        key: const Key('btn_connect_help'),
                        onPressed: () => _openConnectHelpSheet(cam),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(92, 46),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: const Text('连接帮助'),
                      ),
                    ],
                  )
                else
                  WildlightGradientButton(
                    key: const Key('btn_smart_download_photos'),
                    label: '连接相机',
                    icon: const Icon(Icons.photo_camera_outlined),
                    tone: glassDark
                        ? WildlightButtonTone.ember
                        : WildlightButtonTone.moss,
                    height: 48,
                    onPressed: _smartDownloadNow,
                  ),
              ],
            ),
          ),
        ),
        if (!cam.isConnecting) ...[
          const SizedBox(height: 10),
          WildlightGlassBox(
            isDarkGlass: glassDark,
            borderRadius: 16,
            backgroundColor:
                glassDark ? const Color(0x9E131712) : const Color(0xCCFFFCF4),
            borderColor:
                glassDark ? const Color(0x22F2ECDF) : const Color(0x88FFFFFF),
            child: InkWell(
              key: const Key('row_hero_ble_pairing'),
              onTap: _openBleCompanionOrPairing,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.swap_horiz_rounded,
                      size: 18,
                      color: cardSubColor,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '添加或更换相机',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: cardTitleColor,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: cardSubColor,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (cam.needsOtgToggleHint) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '使用 USB-C 数据线直连时，vivo / OPPO 手机请先在系统设置中搜索开启「OTG」开关',
                key: const Key('txt_vivo_otg_hint'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.4,
                  color: glassDark
                      ? const Color(0xAAEDE6D8)
                      : const Color(0xCC24342B),
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildThreeStepProgress(
    ShutterDropPalette c,
    CameraSessionController cam,
    bool hasError,
    Color titleColor,
    Color subColor,
  ) {
    final activeIdx = cam.isConnecting
        ? _resolveCurrentStepIndex(cam)
        : (_failedStepIndex >= 0 ? _failedStepIndex : 1);

    final skippedBle = !_sawBleWakeup && activeIdx >= 1;

    final slowHints = [
      '相机从关机状态启动热点通常需要 8–20 秒，请确认电量充足并稍候',
      _sawBleWakeup
          ? '相机刚从关机唤醒，热点启动与分配地址可能需要 10–25 秒；若弹出系统提示请点允许'
          : '系统弹出「连接到相机网络」时请点允许；若热点刚启动会自动重试',
      '照片较多，首次读取目录稍慢',
    ];
    final stepTitles = [
      skippedBle ? '已开机' : '唤醒相机',
      '连接相机 Wi-Fi',
      '读取照片',
    ];
    final liveDetail =
        (cam.smartConnectStepMessage ?? cam.wakeupStatusMessage)?.trim();

    _ConnectStepState stateFor(int index) {
      if (hasError) {
        if (index < activeIdx) return _ConnectStepState.done;
        if (index == activeIdx) return _ConnectStepState.failed;
        return _ConnectStepState.pending;
      }
      if (index < activeIdx) return _ConnectStepState.done;
      if (index == activeIdx) return _ConnectStepState.active;
      return _ConnectStepState.pending;
    }

    return Container(
      key: const Key('connect_three_step_progress'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.isDark
            ? const Color(0x44000000)
            : const Color(0x66FFFFFF),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: c.isDark ? const Color(0x22FFFFFF) : c.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _buildStepRow(
              c: c,
              state: stateFor(i),
              title: stepTitles[i],
              elapsedSec: _stepElapsedSeconds[i],
              liveDetail: (stateFor(i) == _ConnectStepState.active &&
                      liveDetail != null &&
                      liveDetail.isNotEmpty)
                  ? liveDetail
                  : null,
              slowHint: (stateFor(i) == _ConnectStepState.active &&
                      _stepElapsedSeconds[i] >= (i == 0 ? 10 : 15))
                  ? slowHints[i]
                  : null,
              titleColor: titleColor,
              subColor: subColor,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStepRow({
    required ShutterDropPalette c,
    required _ConnectStepState state,
    required String title,
    required int elapsedSec,
    String? liveDetail,
    required String? slowHint,
    required Color titleColor,
    required Color subColor,
  }) {
    final Widget leading = switch (state) {
      _ConnectStepState.pending => Icon(
          Icons.radio_button_unchecked_rounded,
          size: 18,
          color: subColor.withValues(alpha: 0.55),
        ),
      _ConnectStepState.active => SizedBox(
          width: 18,
          height: 18,
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(c.accent),
            ),
          ),
        ),
      _ConnectStepState.done => Icon(
          Icons.check_circle_rounded,
          size: 18,
          color: c.success,
        ),
      _ConnectStepState.failed => Icon(
          Icons.cancel_rounded,
          size: 18,
          color: c.danger,
        ),
    };

    final textColor = switch (state) {
      _ConnectStepState.failed => c.danger,
      _ConnectStepState.pending => subColor,
      _ => titleColor,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            leading,
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: state == _ConnectStepState.active ||
                          state == _ConnectStepState.failed
                      ? FontWeight.w700
                      : FontWeight.w600,
                  color: textColor,
                ),
              ),
            ),
            if (elapsedSec > 0 && state != _ConnectStepState.pending)
              Text(
                '${elapsedSec}s',
                style: TextStyle(
                  fontSize: 11.5,
                  fontFamily: 'monospace',
                  color: subColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        if (liveDetail != null) ...[
          const SizedBox(height: 3),
          Padding(
            padding: const EdgeInsets.only(left: 28),
            child: Text(
              liveDetail,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: subColor,
                height: 1.35,
              ),
            ),
          ),
        ],
        if (slowHint != null) ...[
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 28),
            child: Text(
              slowHint,
              style: TextStyle(
                fontSize: 11.5,
                color: c.accent,
                height: 1.4,
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// Opus §2.3: Truthful, de-duplicated Connected State.
  /// 1. Real 4:3 latest photo thumbnail card (or clean poster with ZERO fake text).
  /// 2. Single TactileSurfaceCard (`相机已就绪` + session badge + single fact line).
  /// 3. Action area (`浏览照片` primary + `休眠相机` / `断开连接` ghost buttons).
  Widget _buildConnectedBody(
    ShutterDropPalette c,
    CameraSessionController cam,
  ) {
    final allItems = cam.allMedia;
    final visibleItems = cam.filteredMedia;
    final latestItem = visibleItems.isNotEmpty
        ? visibleItems.first
        : (allItems.isNotEmpty ? allItems.first : null);
    final latestThumb =
        latestItem != null ? cam.cachedThumbnail(latestItem.id) : null;
    if (latestItem != null && latestThumb == null && _lastRequestedThumbId != latestItem.id) {
      _lastRequestedThumbId = latestItem.id;
      cam.ensureThumbnail(latestItem.id);
    }

    final totalCount = allItems.length;
    final untransferredCount =
        allItems.where((m) => !cam.isTransferred(m)).length;
    final storagePrefix = cam.storages.length > 1
        ? '${cam.storages.length} 张卡'
        : (cam.storages.isNotEmpty ? cam.storages.first.label : '存储卡');
    final factLine =
        '$storagePrefix · $totalCount${cam.hasMoreMedia ? '+' : ''} 张 · 未导入 $untransferredCount';

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: c.isDark
            ? const RadialGradient(
                center: Alignment(0.0, -0.7),
                radius: 1.0,
                colors: [Color(0xFF2A1A10), Color(0xFF0C0E0B)],
              )
            : const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFFF6E4C3), Color(0xFFEFE9DC)],
              ),
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 100),
        children: [
          if (cam.vpnHijackDetected)
            _buildVpnHijackCard(c, cam)
          else if (cam.statusError != null)
            _buildErrorBanner(c, cam),

          // 1. Latest real photo 4:3 card (zero fake HUD/histogram)
          GestureDetector(
            key: const Key('card_my_camera_hero'),
            onTap: latestItem != null && widget.onOpenItemPreview != null
                ? () => widget.onOpenItemPreview!(latestItem)
                : widget.onConnectedGoGallery,
            child: AspectRatio(
              aspectRatio: 4 / 3,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  color: c.surfaceSunken,
                  boxShadow: [
                    BoxShadow(
                      color: c.isDark
                          ? const Color(0x88000000)
                          : const Color(0x28142B20),
                      blurRadius: 22,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (latestThumb != null)
                      Image.memory(
                        latestThumb,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                      )
                    else
                      Image.asset(
                        WildlightAssets.alpenglow,
                        fit: BoxFit.cover,
                        alignment: const Alignment(0.24, 0.0),
                      ),
                    if (latestThumb != null && latestItem != null)
                      Positioned(
                        left: 12,
                        right: 12,
                        bottom: 12,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0x99000000),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '最新一张 · ${latestItem.filename}${_formatRelativeTime(latestItem.captureDate ?? latestItem.exif?.dateTaken)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                fontFamily: 'monospace',
                                color: Color(0xFFFFF8EA),
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),

          const SizedBox(height: 14),

          // 2. Single truthful status card
          TactileSurfaceCard(
            radius: 20,
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '相机已就绪',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                          fontFamilyFallback:
                              ShutterDropPalette.serifFontFallback,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: cam.isPowerOffSession
                            ? ShutterDropPalette.honey.withValues(alpha: 0.16)
                            : c.successSoft,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: (cam.isPowerOffSession
                                  ? ShutterDropPalette.honey
                                  : c.success)
                              .withValues(alpha: 0.32),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            cam.isPowerOffSession ? '☾' : '●',
                            style: TextStyle(
                              fontSize: 10,
                              color: cam.isPowerOffSession
                                  ? (c.isDark
                                      ? ShutterDropPalette.honey
                                      : ShutterDropPalette.amber)
                                  : c.success,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            cam.isPowerOffSession ? '关机唤醒' : '开机直连',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: cam.isPowerOffSession
                                  ? (c.isDark
                                      ? ShutterDropPalette.honey
                                      : const Color(0xFF9A5B06))
                                  : c.success,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  factLine,
                  key: const Key('txt_connected_fact_line'),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    fontFamily: 'monospace',
                    color: c.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (cam.isPowerOffSession) ...[
                  const SizedBox(height: 6),
                  Text(
                    '相机处于关机唤醒状态，可浏览和导入照片',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: c.textSecondary,
                      height: 1.45,
                    ),
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 16),

          // 3. Action Area: primary `浏览照片` + 2 ghost buttons `休眠相机` · `断开连接`
          WildlightGradientButton(
            key: const Key('btn_browse_photos'),
            label: '浏览照片',
            icon: const Icon(Icons.photo_library_rounded),
            tone: c.isDark
                ? WildlightButtonTone.ember
                : WildlightButtonTone.moss,
            height: 50,
            onPressed: widget.onConnectedGoGallery,
          ),
          if (!cam.isPowerOffSession &&
              !cam.isLocalFileSession &&
              widget.onOpenLiveReview != null) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const Key('btn_open_live_shoot_review'),
                onPressed: widget.onOpenLiveReview,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                icon: const Icon(Icons.center_focus_strong_outlined, size: 17),
                label: const Text('边拍边看 · 拍完即弹大图'),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('btn_remote_sleep'),
                  onPressed: () => _handleSleepCamera(cam),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                    ),
                  ),
                  icon: const Icon(Icons.bedtime_outlined, size: 17),
                  label: const Text('休眠相机'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('btn_disconnect_camera'),
                  onPressed: () => _handleDisconnectCamera(cam),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                    ),
                  ),
                  icon: const Icon(Icons.link_off_rounded, size: 17),
                  label: const Text('断开连接'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildVpnHijackCard(
    ShutterDropPalette c,
    CameraSessionController cam,
  ) {
    return Container(
      key: const Key('card_vpn_hijack_diagnostic'),
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: c.danger.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: c.danger,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '代理 / VPN 拦截了相机连接',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                  ),
                ),
              ),
              IconButton(
                tooltip: '收起提示',
                visualDensity: VisualDensity.compact,
                onPressed: cam.clearStatusError,
                icon: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: c.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '请暂时关闭代理，或在代理里打开「绕过局域网」后点重试。',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.55,
              color: c.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton.icon(
                key: const Key('btn_open_vpn_settings'),
                onPressed: () async {
                  final opened = await cam.openVpnSettings();
                  if (!opened && mounted) {
                    showWildlightSnackBar(
                      context,
                      '请在系统设置 → VPN 中绕过局域网后重试',
                    );
                  }
                },
                icon: const Icon(Icons.vpn_key_outlined, size: 16),
                label: const Text('去 VPN 设置'),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: cam.isConnecting ? null : _smartDownloadNow,
                child: const Text('重试'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(
    ShutterDropPalette c,
    CameraSessionController cam,
  ) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: c.dangerSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: c.danger.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.error_outline_rounded,
              size: 18,
              color: c.danger,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              cam.statusError!,
              style: TextStyle(
                fontSize: 13,
                height: 1.45,
                color: c.textPrimary,
              ),
            ),
          ),
          IconButton(
            tooltip: '收起提示',
            visualDensity: VisualDensity.compact,
            onPressed: cam.clearStatusError,
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: c.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _HelpBulletRow extends StatelessWidget {
  const _HelpBulletRow({required this.index, required this.text});

  final String index;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 20,
          height: 20,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c.accentSoft,
            shape: BoxShape.circle,
          ),
          child: Text(
            index,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: c.accent,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: c.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}
