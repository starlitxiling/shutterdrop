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
    this.activeBrand,
    this.onBrandRemembered,
  });

  final CameraSessionController controller;
  final BleGpsController? bleController;
  final VoidCallback onConnectedGoGallery;
  final VoidCallback? onConnectedGoTransfers;
  final VoidCallback? onOpenBleCompanion;
  final Future<void> Function({CameraBrand? initialBrand})? onOpenGuidedPairing;
  final CameraBrand? activeBrand;
  final ValueChanged<CameraBrand>? onBrandRemembered;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  BleGpsController? _fallbackBle;

  BleGpsController get _effectiveBle =>
      widget.bleController ?? (_fallbackBle ??= BleGpsController());

  @override
  void initState() {
    super.initState();
    widget.controller.savedCameras.addListener(_onStateChanged);
    widget.bleController?.addListener(_onBleChanged);
  }

  @override
  void didUpdateWidget(covariant ConnectScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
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
    widget.controller.savedCameras.removeListener(_onStateChanged);
    widget.bleController?.removeListener(_onBleChanged);
    _fallbackBle?.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('配对成功，现在可点击连接查看照片')),
      );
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

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final cam = widget.controller;
    final ble = widget.bleController;
    final brand = _resolvedBrand;
    final saved =
        cam.savedCameras.forBrand(brand) ?? cam.savedCameras.mostRecent;

    if (cam.isConnected) {
      return _buildConnectedBody(c, cam, brand);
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
                          if (cam.vpnHijackDetected)
                            _buildVpnHijackCard(c, cam)
                          else if (cam.statusError != null)
                            _buildErrorBanner(c, cam),
                          if (cam.isConnecting)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(999),
                                child: LinearProgressIndicator(
                                  minHeight: 3,
                                  backgroundColor: const Color(0x33FFFFFF),
                                  color: c.isDark
                                      ? ShutterDropPalette.ember
                                      : ShutterDropPalette.amber,
                                ),
                              ),
                            ),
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
        ? '相机哪怕处于关机待机，点一下即刻唤醒直连取景与原片回传。'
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
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _HeroAtmospherePill(
                icon: Icons.auto_awesome_outlined,
                iconColor: ShutterDropPalette.honey,
                label: '45 款胶片配方',
              ),
              const _HeroAtmospherePill(
                icon: Icons.wifi_tethering_rounded,
                iconColor: Color(0xFF8FE0A6),
                label: 'Wi-Fi / 蓝牙直连无云端',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildUnpairedWildlightCard(
    ShutterDropPalette c,
    CameraSessionController cam,
  ) {
    final glassDark = c.isDark;
    final cardTitleColor = glassDark ? const Color(0xFFF2ECDF) : c.textPrimary;
    final cardSubColor = glassDark ? const Color(0xBBA9AB9C) : c.textSecondary;
    final ghostColor =
        glassDark ? ShutterDropPalette.honey : ShutterDropPalette.mossDeep;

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
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: glassDark
                          ? const [Color(0xFFFF8A4C), Color(0xFFF25A1C)]
                          : const [Color(0xFFFFCF7A), Color(0xFFF08A24)],
                    ),
                    borderRadius: BorderRadius.circular(16),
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
                    size: 26,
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
            const SizedBox(height: 14),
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
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: TextButton.icon(
                    key: const Key('btn_smart_download_photos'),
                    style: TextButton.styleFrom(
                      foregroundColor: cardSubColor,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: cam.isConnecting ? null : _smartDownloadNow,
                    icon: const Icon(Icons.wifi_tethering_rounded, size: 15),
                    label: Text(
                      cam.isConnecting ? '正在连接…' : '热点直连',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: ghostColor,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: widget.onConnectedGoGallery,
                    child: const Text(
                      '先逛逛 45 款配方 ›',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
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

  Widget _buildPairedWildlightStack(
    ShutterDropPalette c,
    CameraSessionController cam,
    CameraBrand brand,
    String cameraDisplayName,
  ) {
    final liveProgress = cam.isConnecting ? cam.smartConnectStepMessage : null;
    final glassDark = c.isDark;
    final cardTitleColor = glassDark ? const Color(0xFFF2ECDF) : c.textPrimary;
    final cardSubColor = glassDark ? const Color(0xBBA9AB9C) : c.textSecondary;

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
            backgroundColor:
                glassDark ? const Color(0xC8131712) : const Color(0xE0FFFCF4),
            borderColor:
                glassDark ? const Color(0x2AF2ECDF) : const Color(0x99FFFFFF),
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
                              color: c.success,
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
                      '关机直连就绪',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: cardSubColor,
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
                const SizedBox(height: 5),
                Text(
                  liveProgress ?? '开机或关机状态下，轻点下方即可自动唤醒并加载相册。',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: cardSubColor,
                  ),
                ),
                if (cam.lastSleepNotice != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const Key('banner_sleep_notice'),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: c.accentSoft,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: c.accent.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.bedtime_outlined,
                          size: 16,
                          color: c.accent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            cam.lastSleepNotice!,
                            style: TextStyle(
                              fontSize: 12,
                              color: cardTitleColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                WildlightGradientButton(
                  key: const Key('btn_smart_download_photos'),
                  label: cam.isConnecting ? '正在连接相机…' : '连接并查看照片',
                  icon: const Icon(Icons.photo_library_outlined),
                  tone: glassDark
                      ? WildlightButtonTone.ember
                      : WildlightButtonTone.moss,
                  height: 48,
                  onPressed: cam.isConnecting ? null : _smartDownloadNow,
                ),
                if (cam.isConnecting) ...[
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    key: const Key('btn_cancel_connect'),
                    onPressed: cam.cancelSmartConnect,
                    icon: const Icon(Icons.close_rounded, size: 17),
                    label: const Text('取消连接'),
                  ),
                ],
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
        ],
      ],
    );
  }

  Widget _buildConnectedBody(
    ShutterDropPalette c,
    CameraSessionController cam,
    CameraBrand brand,
  ) {
    final loadedCount = cam.filteredMedia.length;
    final photoCountLabel = '$loadedCount${cam.hasMoreMedia ? '+' : ''} 张';
    final cleanModel = formatCleanCameraModel(cam.cameraModel, brand);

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
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 96),
        children: [
          if (cam.vpnHijackDetected)
            _buildVpnHijackCard(c, cam)
          else if (cam.statusError != null)
            _buildErrorBanner(c, cam),

          // Live Optical Viewfinder Card (Wildlight s02)
          Container(
            key: const Key('card_my_camera_hero'),
            height: 270,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: c.isDark
                      ? const Color(0x88000000)
                      : const Color(0x30142B20),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image.asset(
                  WildlightAssets.alpenglow,
                  fit: BoxFit.cover,
                  alignment: const Alignment(0.24, 0.0),
                ),
                // Rule-of-thirds gridlines & center honey focus bracket
                IgnorePointer(
                  child: CustomPaint(
                    painter: _LiveViewfinderOverlayPainter(
                      reticleColor: ShutterDropPalette.honey,
                    ),
                  ),
                ),
                // Top LIVE / RAW+JPEG pills
                Positioned(
                  top: 12,
                  left: 12,
                  right: 12,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0x73000000),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: const BoxDecoration(
                                color: ShutterDropPalette.ember,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: ShutterDropPalette.ember,
                                    blurRadius: 6,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              cam.isPowerOffSession ? '关机直连 · LIVE' : 'LIVE',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.8,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0x73000000),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${cam.storages.length} 卡槽 · $photoCountLabel',
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // Bottom histogram + model readout
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 24, 14, 12),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Color(0xAA000000)],
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Container(
                          width: 92,
                          height: 36,
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: const Color(0x5E000000),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: CustomPaint(
                            painter: _MiniHistogramPainter(),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                cleanModel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'AF-C · 水平 0.0° · ${_englishBrandTag(cam.activeBrand)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: ShutterDropPalette.honey,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // 4-cell precision camera strip
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: c.border),
            ),
            child: Row(
              children: [
                _EditorialSpecItem(
                  label: '机身型号',
                  value: cleanModel,
                  dotColor: c.success,
                  color: c,
                ),
                _EditorialSpecDivider(color: c.border),
                _EditorialSpecItem(
                  label: '存储介质',
                  value: '${cam.storages.length} 张卡',
                  dotColor: c.accent,
                  color: c,
                ),
                _EditorialSpecDivider(color: c.border),
                _EditorialSpecItem(
                  label: '胶卷照片',
                  value: photoCountLabel,
                  dotColor: c.gold,
                  color: c,
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // Primary CTA + Sleep / Disconnect controls
          WildlightGradientButton(
            label: '去看照片',
            icon: const Icon(Icons.photo_library_rounded),
            tone: c.isDark
                ? WildlightButtonTone.ember
                : WildlightButtonTone.moss,
            height: 50,
            onPressed: widget.onConnectedGoGallery,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              if (cam.isPowerOffSession) ...[
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('btn_remote_sleep'),
                    onPressed: () => cam.sleepBackAndDisconnect(
                      ble: widget.bleController,
                    ),
                    icon: const Icon(Icons.bedtime_outlined, size: 17),
                    label: const Text('远程休眠'),
                  ),
                ),
                const SizedBox(width: 10),
                TextButton(
                  onPressed: cam.disconnect,
                  child: const Text('断开'),
                ),
              ] else
                Expanded(
                  child: OutlinedButton(
                    onPressed: cam.disconnect,
                    child: const Text('断开连接'),
                  ),
                ),
            ],
          ),

          const SizedBox(height: 14),
          _buildConnectedTelemetryCard(c, cam),
        ],
      ),
    );
  }

  Widget _buildConnectedTelemetryCard(
    ShutterDropPalette c,
    CameraSessionController cam,
  ) {
    final storages = cam.storages;
    return TactileSurfaceCard(
      radius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Text(
              'STORAGE & ROLL TELEMETRY',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.5,
                color: c.textMuted,
              ),
            ),
          ),
          if (storages.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                '已就绪，点击上方进入相册浏览原片。',
                style: TextStyle(fontSize: 12.5, color: c.textSecondary),
              ),
            )
          else
            for (var i = 0; i < storages.length; i++)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: c.surfaceElevated,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: c.border, width: 1),
                      ),
                      child: Text(
                        'CARD ${i + 1}',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: c.textSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        storages[i].label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: c.success,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ],
                ),
              ),
          const Divider(height: 1),
          InkWell(
            onTap: widget.onConnectedGoGallery,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '精选 ${cam.pickedCount}  ·  已导入 ${cam.completedTransferCount}',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: c.textSecondary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  Text(
                    '浏览胶卷',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: c.accent,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.arrow_forward_rounded,
                    size: 15,
                    color: c.accent,
                  ),
                ],
              ),
            ),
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
        boxShadow: [
          BoxShadow(
            color: c.shadowColor,
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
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
            '请暂时关闭代理，或在代理（如 FlClash）里打开「绕过局域网」，也可以把 ShutterDrop 加入绕过列表后点重试。',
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
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('请在系统设置 → VPN 中暂时关闭代理或打开绕过局域网'),
                      ),
                    );
                  }
                },
                icon: const Icon(Icons.vpn_key_outlined, size: 16),
                label: const Text('去 VPN 设置'),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: cam.isConnecting ? null : _smartDownloadNow,
                child: const Text('重试连接'),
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

class _EditorialSpecItem extends StatelessWidget {
  const _EditorialSpecItem({
    required this.label,
    required this.value,
    required this.dotColor,
    required this.color,
  });

  final String label;
  final String value;
  final Color dotColor;
  final ShutterDropPalette color;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 4,
                height: 4,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: color.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: color.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _EditorialSpecDivider extends StatelessWidget {
  const _EditorialSpecDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 28,
      margin: const EdgeInsets.symmetric(horizontal: 10),
      color: color,
    );
  }
}

class _HeroAtmospherePill extends StatelessWidget {
  const _HeroAtmospherePill({
    required this.icon,
    required this.iconColor,
    required this.label,
  });

  final IconData icon;
  final Color iconColor;
  final String label;

  @override
  Widget build(BuildContext context) {
    return WildlightGlassBox(
      isDarkGlass: true,
      borderRadius: 999,
      backgroundColor: const Color(0x6E121A14),
      borderColor: const Color(0x28FFFFFF),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: iconColor),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Color(0xFFFFF8EA),
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveViewfinderOverlayPainter extends CustomPainter {
  const _LiveViewfinderOverlayPainter({required this.reticleColor});

  final Color reticleColor;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = const Color(0x38FFFFFF)
      ..strokeWidth = 0.8;
    for (final ratio in [1 / 3, 2 / 3]) {
      canvas.drawLine(
        Offset(size.width * ratio, 0),
        Offset(size.width * ratio, size.height),
        gridPaint,
      );
      canvas.drawLine(
        Offset(0, size.height * ratio),
        Offset(size.width, size.height * ratio),
        gridPaint,
      );
    }

    final fx = Rect.fromCenter(
      center: Offset(size.width * 0.56, size.height * 0.44),
      width: 64,
      height: 50,
    );
    final bracket = Paint()
      ..color = reticleColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8;
    const arm = 12.0;
    for (final (origin, sx, sy) in [
      (fx.topLeft, 1.0, 1.0),
      (fx.topRight, -1.0, 1.0),
      (fx.bottomLeft, 1.0, -1.0),
      (fx.bottomRight, -1.0, -1.0),
    ]) {
      canvas.drawLine(origin, origin + Offset(arm * sx, 0), bracket);
      canvas.drawLine(origin, origin + Offset(0, arm * sy), bracket);
    }
  }

  @override
  bool shouldRepaint(covariant _LiveViewfinderOverlayPainter oldDelegate) =>
      oldDelegate.reticleColor != reticleColor;
}

class _MiniHistogramPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final pathA = Path()
      ..moveTo(0, size.height)
      ..lineTo(size.width * 0.14, size.height * 0.78)
      ..lineTo(size.width * 0.28, size.height * 0.62)
      ..lineTo(size.width * 0.44, size.height * 0.34)
      ..lineTo(size.width * 0.60, size.height * 0.20)
      ..lineTo(size.width * 0.78, size.height * 0.46)
      ..lineTo(size.width, size.height * 0.88)
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(
      pathA,
      Paint()..color = const Color(0x8CFFDF9E),
    );
    final pathB = Path()
      ..moveTo(0, size.height)
      ..lineTo(size.width * 0.22, size.height * 0.86)
      ..lineTo(size.width * 0.48, size.height * 0.56)
      ..lineTo(size.width * 0.70, size.height * 0.66)
      ..lineTo(size.width, size.height * 0.94)
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(
      pathB,
      Paint()..color = const Color(0x7DFF6A2C),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
