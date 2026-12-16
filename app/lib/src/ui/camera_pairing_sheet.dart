import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../state/ble_gps_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'widgets/optical_craft_widgets.dart';

/// Guided 2-step camera Bluetooth pairing modal:
/// Step 0 selects the camera brand cleanly inside the sheet (never cluttering
/// the home screen), Step 1 guides the camera menu & auto-scans nearby BLE.
class CameraPairingSheet extends StatefulWidget {
  const CameraPairingSheet({
    super.key,
    required this.bleController,
    this.initialBrand = CameraBrand.nikon,
    this.startOnBrandSelection = true,
  });

  final BleGpsController bleController;
  final CameraBrand initialBrand;
  final bool startOnBrandSelection;

  static Future<CameraBrand?> show(
    BuildContext context, {
    required BleGpsController bleController,
    CameraBrand initialBrand = CameraBrand.nikon,
    bool startOnBrandSelection = true,
  }) {
    return showModalBottomSheet<CameraBrand>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (_) => CameraPairingSheet(
        bleController: bleController,
        initialBrand: initialBrand,
        startOnBrandSelection: startOnBrandSelection,
      ),
    );
  }

  @override
  State<CameraPairingSheet> createState() => _CameraPairingSheetState();
}

class _CameraPairingSheetState extends State<CameraPairingSheet> {
  static const List<CameraBrand> _supportedBrands = [
    CameraBrand.nikon,
    CameraBrand.hasselblad,
    CameraBrand.sony,
    CameraBrand.canon,
    CameraBrand.fujifilm,
  ];

  late CameraBrand _selectedBrand;
  late bool _isSelectingBrand;
  String? _connectingId;

  @override
  void initState() {
    super.initState();
    _selectedBrand = widget.initialBrand == CameraBrand.generic
        ? CameraBrand.nikon
        : widget.initialBrand;
    _isSelectingBrand = widget.startOnBrandSelection;
    if (!_isSelectingBrand) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _beginScanForBrand();
      });
    }
  }

  void _beginScanForBrand() {
    widget.bleController.clearError();
    if (!widget.bleController.isScanning) {
      widget.bleController.startScan();
    }
  }

  void _pickBrand(CameraBrand brand) {
    setState(() {
      _selectedBrand = brand;
      _isSelectingBrand = false;
    });
    _beginScanForBrand();
  }

  String _brandLabel(CameraBrand brand) => switch (brand) {
        CameraBrand.nikon => '尼康 Nikon',
        CameraBrand.hasselblad => '哈苏 Hasselblad',
        CameraBrand.sony => '索尼 Sony',
        CameraBrand.canon => '佳能 Canon',
        CameraBrand.fujifilm => '富士 Fujifilm',
        CameraBrand.generic => '相机',
      };

  String _shortBrandLabel(CameraBrand brand) => switch (brand) {
        CameraBrand.nikon => '尼康',
        CameraBrand.hasselblad => '哈苏',
        CameraBrand.sony => '索尼',
        CameraBrand.canon => '佳能',
        CameraBrand.fujifilm => '富士',
        CameraBrand.generic => '相机',
      };

  String _englishBrandTag(CameraBrand brand) => switch (brand) {
        CameraBrand.nikon => 'NIKON',
        CameraBrand.hasselblad => 'HASSELBLAD',
        CameraBrand.sony => 'SONY',
        CameraBrand.canon => 'CANON',
        CameraBrand.fujifilm => 'FUJIFILM',
        CameraBrand.generic => 'CAMERA',
      };

  String _brandSubtitle(CameraBrand brand) => switch (brand) {
        CameraBrand.nikon => 'Z 系列无反 · 关机蓝牙唤醒直连',
        CameraBrand.hasselblad => 'X2D / 907X · Wi-Fi + BLE 无线伴侣',
        CameraBrand.sony => 'α 系列微单 · 蓝牙唤醒高速传输',
        CameraBrand.canon => 'EOS R 系列 · 蓝牙配对唤醒热点',
        CameraBrand.fujifilm => 'X / GFX 系列 · 无线配对连接',
        CameraBrand.generic => '标准蓝牙与无线相机',
      };

  String _stepOneText(CameraBrand brand) => switch (brand) {
        CameraBrand.nikon => '相机开机，进入「设定菜单 → 连接到智能设备 → 配对（蓝牙）→ 开始配对」',
        CameraBrand.canon => '相机开机，进入「无线通信设置 → 蓝牙功能 → 配对设备」',
        CameraBrand.sony => '相机开机，进入「网络 → 蓝牙 → 配对」',
        CameraBrand.fujifilm => '相机开机，进入「设置 → 连接设置 → 蓝牙配对注册」',
        CameraBrand.hasselblad => '相机开机，打开机身「无线连接 / 蓝牙配对」画面',
        CameraBrand.generic => '相机开机并进入机身的「蓝牙配对」菜单',
      };

  String _stepTwoText(CameraBrand brand) => switch (brand) {
        CameraBrand.nikon => '点击下方搜索到的相机，并在手机弹窗点「配对」、相机屏幕按「OK」确认',
        _ => '点击下方搜索到的相机，在手机与相机屏幕上点「确认 / OK」完成绑定',
      };

  Future<void> _pairDevice(NativeBleDevice device) async {
    if (_connectingId != null) return;
    setState(() => _connectingId = device.deviceId);
    widget.bleController.clearError();
    final ok = await widget.bleController.connectDevice(
      device,
      freshPairing: true,
    );
    if (!mounted) return;
    setState(() => _connectingId = null);
    if (ok && widget.bleController.isConnected) {
      Navigator.of(context).pop(_selectedBrand);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final shortBrand = _shortBrandLabel(_selectedBrand);
    final brandColor = c.forBrand(_selectedBrand);

    return AnimatedBuilder(
      animation: widget.bleController,
      builder: (context, _) {
        final ble = widget.bleController;
        final candidates = ble.discovered
            .where((d) =>
                d.fromLiveScan && (d.isCamera || d.name.trim().isNotEmpty))
            .toList(growable: false);
        final lastError = ble.lastError;

        return EditorialModalSheetScaffold(
          key: const Key('sheet_camera_pairing'),
          heightFactor: 0.86,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (_isSelectingBrand)
                const TopoContourBackdrop(opacity: 0.22)
              else
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 280,
                  child: Opacity(
                    opacity: c.isDark ? 0.42 : 0.26,
                    child: ShaderMask(
                      shaderCallback: (bounds) => const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.white, Colors.transparent],
                      ).createShader(bounds),
                      blendMode: BlendMode.dstIn,
                      child: Image.asset(
                        WildlightAssets.aurora,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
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
                    padding: const EdgeInsets.fromLTRB(20, 10, 12, 8),
                    child: Row(
                      children: [
                        if (!_isSelectingBrand) ...[
                          IconButton(
                            key: const Key('btn_pairing_back_brand'),
                            tooltip: '切换品牌',
                            visualDensity: VisualDensity.compact,
                            onPressed: _connectingId != null
                                ? null
                                : () =>
                                    setState(() => _isSelectingBrand = true),
                            icon: Icon(
                              Icons.arrow_back_rounded,
                              size: 20,
                              color: c.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _isSelectingBrand
                                    ? 'STEP 01 · BRAND'
                                    : 'STEP 02 · ${_englishBrandTag(_selectedBrand)}',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 1.5,
                                  color: _isSelectingBrand
                                      ? (c.isDark
                                          ? ShutterDropPalette.ember
                                          : const Color(0xFFB0661A))
                                      : brandColor,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _isSelectingBrand
                                    ? '选择你的相机品牌'
                                    : '配对$shortBrand相机',
                                style: TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                  color: c.textPrimary,
                                  fontFamilyFallback:
                                      ShutterDropPalette.serifFontFallback,
                                  letterSpacing: -0.2,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭',
                          onPressed: () => Navigator.of(context).pop(null),
                          icon: Icon(
                            Icons.close_rounded,
                            size: 20,
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Container(
                            height: 4,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: c.isDark
                                    ? const [
                                        Color(0xFFF25A1C),
                                        Color(0xFFFF9A5C),
                                      ]
                                    : const [
                                        Color(0xFFF0982A),
                                        Color(0xFFFFBE5C),
                                      ],
                              ),
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Container(
                            height: 4,
                            decoration: BoxDecoration(
                              gradient: !_isSelectingBrand
                                  ? LinearGradient(
                                      colors: c.isDark
                                          ? const [
                                              Color(0xFFF25A1C),
                                              Color(0xFFFF9A5C),
                                            ]
                                          : const [
                                              Color(0xFFF0982A),
                                              Color(0xFFFFBE5C),
                                            ],
                                    )
                                  : null,
                              color: _isSelectingBrand ? c.border : null,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: _isSelectingBrand
                        ? _buildBrandChooser(c)
                        : _buildScanningStep(
                            c,
                            ble,
                            shortBrand,
                            brandColor,
                            candidates,
                            lastError,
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

  Widget _buildBrandChooser(ShutterDropPalette c) {
    final brands = _supportedBrands;
    final rows = <Widget>[];
    for (var i = 0; i < brands.length; i += 2) {
      final left = brands[i];
      final right = i + 1 < brands.length ? brands[i + 1] : null;
      rows.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            children: [
              Expanded(
                child: _LandscapeBrandCard(
                  key: Key('pairing_brand_${left.name}'),
                  brand: left,
                  title: _brandLabel(left),
                  subtitle: _brandSubtitle(left),
                  onTap: () => _pickBrand(left),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: right != null
                    ? _LandscapeBrandCard(
                        key: Key('pairing_brand_${right.name}'),
                        brand: right,
                        title: _brandLabel(right),
                        subtitle: _brandSubtitle(right),
                        onTap: () => _pickBrand(right),
                      )
                    : _AutoDetectBrandCard(
                        onTap: () => _pickBrand(CameraBrand.generic),
                      ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            '选好你手里的相机品牌，我们会给出对应机身的唤醒路径。',
            style: TextStyle(
              fontSize: 13,
              height: 1.55,
              color: c.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 14),
        ...rows,
        const SizedBox(height: 6),
        Row(
          children: [
            Icon(Icons.lock_outline_rounded, size: 15, color: c.success),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                '仅通过蓝牙与相机 Wi-Fi 直连，照片不经过任何云端',
                style: TextStyle(
                  fontSize: 12,
                  color: c.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildScanningStep(
    ShutterDropPalette c,
    BleGpsController ble,
    String shortBrand,
    Color brandColor,
    List<NativeBleDevice> candidates,
    String? lastError,
  ) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      children: [
        TactileSurfaceCard(
          radius: 16,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _PairingStepRow(
                number: '01',
                brandColor: brandColor,
                text: _stepOneText(_selectedBrand),
              ),
              const SizedBox(height: 12),
              _PairingStepRow(
                number: '02',
                brandColor: brandColor,
                text: _stepTwoText(_selectedBrand),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (lastError != null && lastError.trim().isNotEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: c.dangerSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: c.danger.withValues(alpha: 0.25),
              ),
            ),
            child: Text(
              lastError,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: c.textPrimary,
              ),
            ),
          ),
        Row(
          children: [
            Text(
              '附近的相机',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: c.textSecondary,
              ),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
              decoration: BoxDecoration(
                color: ble.isScanning
                    ? brandColor.withValues(alpha: c.isDark ? 0.18 : 0.12)
                    : c.surfaceElevated,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: ble.isScanning
                      ? brandColor.withValues(alpha: 0.35)
                      : c.border,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: ble.isScanning ? brandColor : c.textMuted,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    ble.isScanning ? '扫描中' : '已停止',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: ble.isScanning ? brandColor : c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (candidates.isEmpty)
          OpticalRadarViewport(
            brandColor: brandColor,
            isScanning: ble.isScanning,
            title: ble.isScanning
                ? '正在等待$shortBrand机身广播…'
                : '暂未发现附近$shortBrand机身',
            subtitle: '请确认相机处于「配对（蓝牙）」菜单，且手机蓝牙与定位已开启。',
          )
        else
          TactileSurfaceCard(
            radius: 16,
            child: Column(
              children: [
                for (var i = 0; i < candidates.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: 16),
                  _CameraCandidateTile(
                    device: candidates[i],
                    brandColor: brandColor,
                    isConnectingThis: _connectingId == candidates[i].deviceId,
                    busy: _connectingId != null,
                    onTap: () => _pairDevice(candidates[i]),
                  ),
                ],
              ],
            ),
          ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            key: const Key('btn_pairing_rescan'),
            onPressed: (ble.isScanning || _connectingId != null)
                ? null
                : _beginScanForBrand,
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('重新搜索附近相机'),
          ),
        ),
      ],
    );
  }
}

class _LandscapeBrandCard extends StatelessWidget {
  const _LandscapeBrandCard({
    super.key,
    required this.brand,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final CameraBrand brand;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final accent = c.forBrand(brand);
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 112,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: c.shadowColor,
                blurRadius: 12,
                offset: const Offset(0, 5),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.asset(
                WildlightAssets.brandCardAsset(brand),
                fit: BoxFit.cover,
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0.15, 0.95],
                    colors: [Color(0x18000000), Color(0xB80A0D0A)],
                  ),
                ),
              ),
              Positioned(
                top: 10,
                right: 10,
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: const Color(0xB8FFFFFF),
                      width: 1.4,
                    ),
                    color: const Color(0x33000000),
                  ),
                  child: Center(
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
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
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        shadows: [
                          Shadow(
                            color: Color(0x66000000),
                            blurRadius: 6,
                          ),
                        ],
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

class _AutoDetectBrandCard extends StatelessWidget {
  const _AutoDetectBrandCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Material(
      color: c.surface.withValues(alpha: 0.72),
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 112,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: c.borderStrong,
              width: 1.2,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.search_rounded,
                size: 22,
                color: c.textSecondary,
              ),
              const SizedBox(height: 6),
              Text(
                '不确定？自动搜索',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: c.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PairingStepRow extends StatelessWidget {
  const _PairingStepRow({
    required this.number,
    required this.brandColor,
    required this.text,
  });

  final String number;
  final Color brandColor;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: brandColor.withValues(alpha: c.isDark ? 0.18 : 0.12),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: brandColor.withValues(alpha: 0.35),
              width: 0.8,
            ),
          ),
          child: Text(
            number,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: brandColor,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 13,
              height: 1.55,
              color: c.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}

class _CameraCandidateTile extends StatelessWidget {
  const _CameraCandidateTile({
    required this.device,
    required this.brandColor,
    required this.isConnectingThis,
    required this.busy,
    required this.onTap,
  });

  final NativeBleDevice device;
  final Color brandColor;
  final bool isConnectingThis;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final label = device.name.trim().isNotEmpty ? device.name.trim() : '未命名相机';
    return InkWell(
      key: Key('btn_pair_device_${device.deviceId}'),
      onTap: busy ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: brandColor.withValues(alpha: c.isDark ? 0.18 : 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: brandColor.withValues(alpha: 0.30)),
              ),
              child: Icon(
                Icons.photo_camera_outlined,
                size: 18,
                color: brandColor,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isConnectingThis
                        ? '正在配对，请留意相机确认弹窗…'
                        : '点击开始配对并自动保存连接',
                    style: TextStyle(
                      fontSize: 12,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (isConnectingThis)
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: brandColor,
                ),
              )
            else
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: c.ctaPrimaryBg,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '配对',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: c.ctaPrimaryFg,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
