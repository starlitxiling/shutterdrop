import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../config/app_build_config.dart';
import '../state/ble_gps_controller.dart';
import '../state/camera_session_controller.dart';
import '../state/platform_bridge.dart';
import '../state/saved_camera_store.dart';
import '../theme/shutterdrop_theme.dart';
import 'app_update_sheet.dart';
import 'ble_gps_screen.dart';
import 'camera_qr_scan_sheet.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    super.key,
    required this.controller,
    this.bleController,
    required this.onConnectedGoGallery,
    required this.onConnectedGoTransfers,
    this.onOpenBleCompanion,
  });

  final CameraSessionController controller;
  final BleGpsController? bleController;
  final VoidCallback onConnectedGoGallery;
  final VoidCallback onConnectedGoTransfers;
  final VoidCallback? onOpenBleCompanion;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  static const List<CameraBrand> _brandOrder = [
    CameraBrand.nikon,
    CameraBrand.hasselblad,
    CameraBrand.sony,
    CameraBrand.canon,
    CameraBrand.fujifilm,
  ];

  CameraBrand _selectedBrand = CameraBrand.nikon;
  WifiProtocol _wifiProtocol = WifiProtocol.nikonPtpIp;
  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  final _ssidController = TextEditingController();
  final _passController = TextEditingController();
  bool _bindOsWifi = false;
  bool _userCustomizedManualNetwork = false;
  BleGpsController? _fallbackBle;

  BleGpsController get _effectiveBle =>
      widget.bleController ?? (_fallbackBle ??= BleGpsController());

  @override
  void initState() {
    super.initState();
    _hostController = TextEditingController(text: _wifiProtocol.defaultHost);
    _portController = TextEditingController(
      text: _wifiProtocol.defaultPort.toString(),
    );
    _syncFieldsFromSaved(_selectedBrand);
    widget.controller.savedCameras.addListener(_onSavedCamerasChanged);
    widget.bleController?.addListener(_onBleChanged);
  }

  @override
  void didUpdateWidget(covariant ConnectScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller.savedCameras != widget.controller.savedCameras) {
      oldWidget.controller.savedCameras.removeListener(_onSavedCamerasChanged);
      widget.controller.savedCameras.addListener(_onSavedCamerasChanged);
      if (!_userCustomizedManualNetwork) {
        _syncFieldsFromSaved(_selectedBrand);
      }
    }
    if (oldWidget.bleController != widget.bleController) {
      oldWidget.bleController?.removeListener(_onBleChanged);
      widget.bleController?.addListener(_onBleChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.savedCameras.removeListener(_onSavedCamerasChanged);
    widget.bleController?.removeListener(_onBleChanged);
    _hostController.dispose();
    _portController.dispose();
    _ssidController.dispose();
    _passController.dispose();
    _fallbackBle?.dispose();
    super.dispose();
  }

  void _onBleChanged() {
    final ble = widget.bleController;
    if (ble == null || !ble.isConnected || ble.isSimulatedBle) return;
    final deviceId = ble.connectedDeviceId;
    if (deviceId == null || deviceId.trim().isEmpty) return;
    final deviceName = ble.connectedDeviceName ?? deviceId;
    final inferredBrand =
        CameraWifiQrParser.inferBrandFromSsid(deviceName) ?? _selectedBrand;
    unawaited(
      widget.controller.rememberBleCompanion(
        brand: inferredBrand,
        deviceId: deviceId,
        deviceName: deviceName,
      ),
    );
  }

  void _onSavedCamerasChanged() {
    if (!mounted || _userCustomizedManualNetwork) return;
    setState(() {
      _syncFieldsFromSaved(_selectedBrand);
    });
  }

  String _shortBrandName(CameraBrand brand) {
    return switch (brand) {
      CameraBrand.nikon => '尼康',
      CameraBrand.hasselblad => '哈苏',
      CameraBrand.sony => '索尼',
      CameraBrand.canon => '佳能',
      CameraBrand.fujifilm => '富士',
      CameraBrand.generic => '相机',
    };
  }

  WifiProtocol _defaultProtocolForBrand(CameraBrand brand) {
    return switch (brand) {
      CameraBrand.nikon => WifiProtocol.nikonPtpIp,
      CameraBrand.sony => WifiProtocol.sonyHttp,
      CameraBrand.canon => WifiProtocol.canonCcapi,
      CameraBrand.fujifilm => WifiProtocol.fujifilmPtpIp,
      CameraBrand.hasselblad || CameraBrand.generic => WifiProtocol.nikonPtpIp,
    };
  }

  void _syncFieldsFromSaved(CameraBrand brand) {
    final protocol = _defaultProtocolForBrand(brand);
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    final saved = widget.controller.savedCameras.forBrand(brand);
    _wifiProtocol = protocol;
    _hostController.text =
        (saved != null && saved.lastGatewayHost.trim().isNotEmpty)
            ? saved.lastGatewayHost.trim()
            : profile.defaultGatewayHost;
    _portController.text = protocol.defaultPort.toString();
    _ssidController.text = saved?.wifiSsid ?? '';
    _passController.text = saved?.wifiPassphrase ?? '';
    _bindOsWifi = saved?.hasWifiCredentials ?? false;
    _userCustomizedManualNetwork = false;
  }

  void _selectBrand(CameraBrand brand) {
    widget.controller.clearStatusError();
    setState(() {
      _selectedBrand = brand;
      _syncFieldsFromSaved(brand);
    });
  }

  void _selectProtocol(WifiProtocol protocol) {
    setState(() {
      _wifiProtocol = protocol;
      _hostController.text = protocol.defaultHost;
      _portController.text = protocol.defaultPort.toString();
      _userCustomizedManualNetwork = true;
    });
  }

  Future<void> _smartDownloadNow() async {
    final cam = widget.controller;
    final ok = await cam.smartDownloadConnect(
      brand: _selectedBrand,
      ble: _effectiveBle,
      overrideHost:
          _userCustomizedManualNetwork ? _hostController.text.trim() : null,
      overridePort: _userCustomizedManualNetwork
          ? int.tryParse(_portController.text.trim())
          : null,
      overrideSsid: _ssidController.text.trim().isNotEmpty
          ? _ssidController.text.trim()
          : null,
      overridePassphrase:
          _passController.text.isNotEmpty ? _passController.text : null,
    );
    if (ok && mounted) {
      widget.onConnectedGoGallery();
    }
  }

  Future<void> _connectWifiNow() async {
    final cam = widget.controller;
    final port =
        int.tryParse(_portController.text) ?? _wifiProtocol.defaultPort;
    final ok = await cam.connectWifi(
      protocol: _wifiProtocol,
      host: _hostController.text,
      port: port,
      ssid: _ssidController.text,
      passphrase: _passController.text,
      bindOsWifi: _bindOsWifi,
    );
    if (ok && mounted) {
      widget.onConnectedGoGallery();
    }
  }

  Future<void> _openWifiPanel() async {
    final opened = await ShutterDropNative.instance.openWifiSettingsPanel();
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('当前环境无法拉起系统 Wi-Fi 面板，请在系统设置中连接相机热点。'),
        ),
      );
    }
  }

  Future<void> _openLocalRawFile({bool preferGallery = true}) async {
    widget.controller.clearStatusError();
    final item = await widget.controller.openLocalMediaFile(
      preferGallery: preferGallery,
    );
    if (item != null && mounted) {
      widget.onConnectedGoGallery();
    }
  }

  Future<void> _openCameraQrSheet() async {
    widget.controller.clearStatusError();
    await CameraQrScanSheet.show(
      context,
      controller: widget.controller,
      initialBrand: _selectedBrand,
      onConnectedGoGallery: widget.onConnectedGoGallery,
    );
  }

  void _openBleCompanionSheet() {
    final onOpen = widget.onOpenBleCompanion;
    if (onOpen != null) {
      onOpen();
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: ShutterDropColors.canvas,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return SizedBox(
          height: MediaQuery.of(sheetContext).size.height * 0.85,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: ShutterDropColors.borderStrong,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
                child: Row(
                  children: [
                    const Text(
                      '蓝牙伴侣',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: ShutterDropColors.textPrimary,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      icon: const Icon(Icons.close_rounded),
                      tooltip: '关闭',
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(child: BleGpsScreen(controller: _effectiveBle)),
            ],
          ),
        );
      },
    );
  }

  void _openPowerOffGuideSheet() {
    final cam = widget.controller;
    final brand = _selectedBrand;
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    final brandName = _shortBrandName(brand);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: ShutterDropColors.surface,
      builder: (sheetContext) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$brandName关机唤醒设置引导',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: ShutterDropColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  profile.featureName,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: ShutterDropColors.cyan,
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: ShutterDropColors.canvas,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: ShutterDropColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '第一步 · 在相机菜单中开启',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        profile.cameraMenuPath,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          height: 1.5,
                          color: ShutterDropColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  profile.speedNote,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: ShutterDropColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: ShutterDropColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 5),
                            child: Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: profile.isVerifiedHardwareProtocol
                                    ? ShutterDropColors.success
                                    : ShutterDropColors.gold,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              profile.isVerifiedHardwareProtocol
                                  ? 'BLE 协议参考：已收录公开 GATT UUID（部分机身鉴权握手需真机实测校准）'
                                  : 'BLE 协议参考：待真机抓包校准（可先用系统 Wi-Fi / 热点配网兜底）',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                height: 1.45,
                                color: ShutterDropColors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (profile.protocolEvidenceNote.trim().isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          profile.protocolEvidenceNote,
                          style: const TextStyle(
                            fontSize: 12,
                            height: 1.5,
                            color: ShutterDropColors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: ShutterDropColors.accentSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '电量提示：${profile.batteryNote}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: ShutterDropColors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    key: const Key('btn_guide_open_ble_pairing'),
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      _openBleCompanionSheet();
                    },
                    icon: const Icon(Icons.bluetooth_searching_rounded, size: 18),
                    label: const Text('打开蓝牙配对'),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const Key('btn_ble_wake_connect'),
                    onPressed: cam.isConnecting
                        ? null
                        : () async {
                            Navigator.of(sheetContext).pop();
                            final ok = await cam.wakePowerOffCameraAndConnect(
                              brand: brand,
                              ble: _effectiveBle,
                              host: _userCustomizedManualNetwork
                                  ? _hostController.text
                                  : '',
                              port: _userCustomizedManualNetwork
                                  ? int.tryParse(_portController.text)
                                  : null,
                              ssid: _ssidController.text,
                              passphrase: _passController.text,
                              simulated: false,
                            );
                            if (ok && mounted) {
                              widget.onConnectedGoGallery();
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
        );
      },
    );
  }

  void _openMoreConnectOptionsSheet() {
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

    unawaited(widget.controller.refreshLocalIpAddress());

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: ShutterDropColors.canvas,
      builder: (sheetContext) {
        return AnimatedBuilder(
          animation: widget.controller,
          builder: (context, _) {
            return StatefulBuilder(
              builder: (context, setSheetState) {
            final cam = widget.controller;
            final ip = cam.localIpAddress ?? '本机局域网 IP';
            final saved = cam.savedCameras.forBrand(_selectedBrand);

            return Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                4,
                16,
                MediaQuery.of(sheetContext).viewInsets.bottom + 24,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text(
                              '高级设置与更多方式',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: ShutterDropColors.textPrimary,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '关闭',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => Navigator.of(sheetContext).pop(),
                            icon: const Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: ShutterDropColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Section A: Manual IP / Protocol / Wi-Fi Hotspot
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '手动 Wi-Fi / 协议配置',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: ShutterDropColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              '一般无需修改；仅在自定义局域网、静态 IP 或手动指定热点密码时使用。',
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.5,
                                color: ShutterDropColors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: WifiProtocol.values.map((p) {
                                return ChoiceChip(
                                  label: Text(p.label),
                                  selected: _wifiProtocol == p,
                                  onSelected: (_) {
                                    _selectProtocol(p);
                                    setSheetState(() {});
                                  },
                                );
                              }).toList(growable: false),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _hostController,
                                    onChanged: (_) =>
                                        _userCustomizedManualNetwork = true,
                                    decoration: const InputDecoration(
                                      labelText: '相机 IP 地址',
                                    ),
                                    style: const TextStyle(
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                SizedBox(
                                  width: 104,
                                  child: TextField(
                                    controller: _portController,
                                    keyboardType: TextInputType.number,
                                    onChanged: (_) =>
                                        _userCustomizedManualNetwork = true,
                                    decoration: const InputDecoration(
                                      labelText: '端口',
                                    ),
                                    style: const TextStyle(
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              value: _bindOsWifi,
                              onChanged: (v) {
                                setState(() => _bindOsWifi = v);
                                setSheetState(() {});
                              },
                              title: const Text(
                                '连接时自动绑定相机热点',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: const Text(
                                '指定 SSID 与密码，避免系统切回蜂窝网络',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: ShutterDropColors.textSecondary,
                                ),
                              ),
                            ),
                            if (_bindOsWifi) ...[
                              const SizedBox(height: 6),
                              TextField(
                                controller: _ssidController,
                                onChanged: (_) =>
                                    _userCustomizedManualNetwork = true,
                                decoration: const InputDecoration(
                                  labelText: '相机 Wi-Fi 名称 (SSID)',
                                ),
                              ),
                              const SizedBox(height: 10),
                              TextField(
                                controller: _passController,
                                obscureText: true,
                                onChanged: (_) =>
                                    _userCustomizedManualNetwork = true,
                                decoration: const InputDecoration(
                                  labelText: 'Wi-Fi 密码',
                                ),
                              ),
                            ],
                            const SizedBox(height: 14),
                            SizedBox(
                              width: double.infinity,
                              child: FilledButton(
                                key: const Key('btn_manual_wifi_connect'),
                                onPressed: cam.isConnecting
                                    ? null
                                    : () {
                                        Navigator.of(sheetContext).pop();
                                        _connectWifiNow();
                                      },
                                child: const Text('使用此配置连接'),
                              ),
                            ),
                            if (saved != null) ...[
                              const SizedBox(height: 6),
                              Center(
                                child: TextButton(
                                  onPressed: () async {
                                    await cam.savedCameras
                                        .removeBrand(_selectedBrand);
                                    if (!mounted) return;
                                    setState(
                                      () => _syncFieldsFromSaved(_selectedBrand),
                                    );
                                    setSheetState(() {});
                                  },
                                  child: Text(
                                    '清除已记住的${_shortBrandName(_selectedBrand)}热点',
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Section B: FTP Push Receiver
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'FTP 拍完自动传图',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: ShutterDropColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              '适合棚拍与活动现场：相机填好接收地址后，每按一次快门自动入库。',
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.5,
                                color: ShutterDropColors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: ShutterDropColors.canvas,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: ShutterDropColors.border,
                                ),
                              ),
                              child: Column(
                                children: [
                                  _KeyValueLine(
                                    label: '接收地址',
                                    value: '$ip:2121',
                                  ),
                                  const SizedBox(height: 5),
                                  const _KeyValueLine(
                                    label: '账号',
                                    value: 'shutter',
                                  ),
                                  const SizedBox(height: 5),
                                  const _KeyValueLine(
                                    label: '密码',
                                    value: 'drop',
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                key: const Key('btn_start_ftp_receiver'),
                                onPressed: cam.isConnecting
                                    ? null
                                    : () async {
                                        Navigator.of(sheetContext).pop();
                                        final ok = await cam.startFtpReceiver();
                                        if (ok && mounted) {
                                          widget.onConnectedGoTransfers();
                                        }
                                      },
                                icon: const Icon(
                                  Icons.wifi_tethering_rounded,
                                  size: 18,
                                ),
                                label: const Text('开启 FTP 接收'),
                              ),
                            ),
                            if (AppBuildConfig.enableDemoSim) ...[
                              const SizedBox(height: 8),
                              SizedBox(
                                width: double.infinity,
                                child: OutlinedButton.icon(
                                  key: const Key('btn_sim_sony_ftp_push'),
                                  onPressed: cam.isConnecting
                                      ? null
                                      : () async {
                                          Navigator.of(sheetContext).pop();
                                          await cam.simulateFtpPush(
                                            senderBrand: CameraBrand.sony,
                                          );
                                          if (mounted) {
                                            widget.onConnectedGoTransfers();
                                          }
                                        },
                                  icon: const Icon(
                                    Icons.upload_file_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('模拟索尼推图'),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),

                    // Section C: 5-Brand Offline Virtual Cameras (Demo builds only)
                    if (AppBuildConfig.enableDemoSim) ...[
                      const SizedBox(height: 12),
                      Card(
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Padding(
                              padding: EdgeInsets.fromLTRB(18, 16, 18, 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '五品牌离线虚拟相机',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: ShutterDropColors.textPrimary,
                                    ),
                                  ),
                                  SizedBox(height: 3),
                                  Text(
                                    '身边没带相机也能完整体验选片、滤镜调色、水印导出与面对面送图。',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      height: 1.5,
                                      color: ShutterDropColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Divider(height: 1),
                            for (var i = 0; i < simEntries.length; i++) ...[
                              if (i > 0) const Divider(height: 1, indent: 36),
                              _SimulatorRow(
                                key: Key('btn_sim_${simEntries[i].brand.name}'),
                                dotColor: ShutterDropColors.forBrand(
                                  simEntries[i].brand,
                                ),
                                title: simEntries[i].title,
                                subtitle: simEntries[i].subtitle,
                                enabled: !cam.isConnecting,
                                onTap: () async {
                                  Navigator.of(sheetContext).pop();
                                  final ok = await cam.connectBrandSimulator(
                                    simEntries[i].brand,
                                  );
                                  if (ok && mounted) {
                                    widget.onConnectedGoGallery();
                                  }
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
              },
            );
          },
        );
      },
    );
  }

  void _openUpdateSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (_) => const AppUpdateSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.controller;
    final ble = widget.bleController;
    final saved = cam.savedCameras.forBrand(_selectedBrand);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
      children: [
        if (cam.vpnHijackDetected)
          _buildVpnHijackCard(cam)
        else if (cam.statusError != null)
          _buildErrorBanner(cam),

        if (cam.isConnecting)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: ClipRRect(
              borderRadius: BorderRadius.all(Radius.circular(999)),
              child: LinearProgressIndicator(
                minHeight: 3,
                backgroundColor: ShutterDropColors.surfaceElevated,
                color: ShutterDropColors.ink,
              ),
            ),
          ),

        // 1. Top Connected Card (only when connected)
        if (cam.isConnected) ...[
          _buildConnectedCard(cam),
          const SizedBox(height: 16),
        ],

        // 2. Hero Card ("我的相机" + ONE primary "下载照片" CTA)
        _buildHeroCameraCard(cam, ble, saved),
        const SizedBox(height: 20),

        // 3. Quiet Utility List Card ("连接助手")
        const _SectionLabel(title: '连接助手'),
        const SizedBox(height: 10),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              _HelperActionRow(
                key: const Key('row_camera_qr_connect'),
                icon: Icons.qr_code_2_rounded,
                title: '相机二维码 / 热点配网',
                subtitle: '用系统相机扫码连热点，或粘贴/输入相机 Wi-Fi 信息',
                onTap: _openCameraQrSheet,
              ),
              const Divider(height: 1, indent: 56),
              _HelperActionRow(
                key: const Key('row_open_local_raw'),
                icon: Icons.photo_library_outlined,
                title: '打开系统相册选原片',
                subtitle: '从系统相册挑选原图 / RAW（支持 EXIF 与定位元数据）',
                onTap: () => _openLocalRawFile(preferGallery: true),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(54, 0, 16, 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const Key('btn_connect_open_local_raw_files'),
                    onPressed: cam.isConnecting
                        ? null
                        : () => _openLocalRawFile(preferGallery: false),
                    style: TextButton.styleFrom(
                      foregroundColor: ShutterDropColors.textSecondary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    icon: const Icon(Icons.folder_open_rounded, size: 14),
                    label: const Text('从文件管理选 RAW（浏览 Download/ 等目录）'),
                  ),
                ),
              ),
              const Divider(height: 1, indent: 56),
              _HelperActionRow(
                key: const Key('row_open_wifi_panel'),
                icon: Icons.wifi_rounded,
                title: '打开系统 Wi-Fi 面板',
                subtitle: '快速切换至相机热点，无需离开应用',
                onTap: _openWifiPanel,
              ),
              const Divider(height: 1, indent: 56),
              _HelperActionRow(
                key: const Key('row_power_off_guide'),
                icon: Icons.bluetooth_searching_rounded,
                title: '关机唤醒设置引导',
                subtitle: '${_shortBrandName(_selectedBrand)}包内蓝牙唤醒步骤与真机唤醒',
                onTap: _openPowerOffGuideSheet,
              ),
              const Divider(height: 1, indent: 56),
              _HelperActionRow(
                key: const Key('row_more_connect_options'),
                icon: Icons.tune_rounded,
                title: '高级设置与更多方式',
                subtitle: AppBuildConfig.enableDemoSim
                    ? '手动 IP 协议、FTP 拍完即传与虚拟相机'
                    : '手动 IP 协议配置与 FTP 拍完即传',
                onTap: _openMoreConnectOptionsSheet,
              ),
              const Divider(height: 1, indent: 56),
              _HelperActionRow(
                key: const Key('row_check_update'),
                icon: Icons.system_update_alt_rounded,
                title: '检查版本更新',
                subtitle: '当前 v${AppBuildConfig.appVersion} · 检测 GitHub 新安装包',
                onTap: _openUpdateSheet,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildVpnHijackCard(CameraSessionController cam) {
    return Container(
      key: const Key('card_vpn_hijack_diagnostic'),
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: ShutterDropColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: ShutterDropColors.danger.withValues(alpha: 0.30),
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A1E1D1B),
            blurRadius: 12,
            offset: Offset(0, 3),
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
                decoration: const BoxDecoration(
                  color: ShutterDropColors.danger,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'VPN / 代理正在拦截相机内网连接',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: ShutterDropColors.textPrimary,
                  ),
                ),
              ),
              IconButton(
                tooltip: '收起提示',
                visualDensity: VisualDensity.compact,
                onPressed: cam.clearStatusError,
                icon: const Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: ShutterDropColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            '检测到手机 VPN（如 FlClash）开启了全局路由，相机 192.168.x.x 内网握手在 500ms 内被立即重置。请在 FlClash「访问控制 / 分应用代理」中排除 ShutterDrop，或暂时关闭 VPN 后重试。',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.55,
              color: ShutterDropColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '备选方案：也可直接用 USB-C 数据线直连相机，不受 VPN 路由影响。',
            style: TextStyle(
              fontSize: 12,
              height: 1.45,
              color: ShutterDropColors.textMuted,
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
                        content: Text('请在系统设置 → VPN 中暂时关闭代理或排除 ShutterDrop'),
                      ),
                    );
                  }
                },
                icon: const Icon(Icons.vpn_key_outlined, size: 16),
                label: const Text('打开 VPN 设置'),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: cam.clearStatusError,
                child: const Text('我知道了'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(CameraSessionController cam) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: ShutterDropColors.dangerSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: ShutterDropColors.danger.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.error_outline_rounded,
              size: 18,
              color: ShutterDropColors.danger,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              cam.statusError!,
              style: const TextStyle(
                fontSize: 13,
                height: 1.45,
                color: ShutterDropColors.textPrimary,
              ),
            ),
          ),
          IconButton(
            tooltip: '收起提示',
            visualDensity: VisualDensity.compact,
            onPressed: cam.clearStatusError,
            icon: const Icon(
              Icons.close_rounded,
              size: 16,
              color: ShutterDropColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConnectedCard(CameraSessionController cam) {
    final subtitle = cam.isPowerOffSession
        ? '关机唤醒已就绪 · ${cam.storages.length} 张存储卡'
        : '已连接 · ${cam.storages.length} 张存储卡';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: ShutterDropColors.success,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    cam.cameraModel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: ShutterDropColors.textPrimary,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: cam.disconnect,
                  child: const Text('断开'),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: const TextStyle(
                fontSize: 13,
                color: ShutterDropColors.textSecondary,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            if (cam.isPowerOffSession && cam.wakeupStatusMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                cam.wakeupStatusMessage!,
                style: const TextStyle(
                  fontSize: 12,
                  color: ShutterDropColors.cyan,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: widget.onConnectedGoGallery,
                    child: const Text('去看照片'),
                  ),
                ),
                if (cam.isPowerOffSession) ...[
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    key: const Key('btn_remote_sleep'),
                    onPressed: () => cam.sleepBackAndDisconnect(
                      ble: widget.bleController,
                    ),
                    icon: const Icon(Icons.bedtime_outlined, size: 17),
                    label: const Text('远程休眠'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeroCameraCard(
    CameraSessionController cam,
    BleGpsController? ble,
    SavedCameraProfile? saved,
  ) {
    final brandName = _shortBrandName(_selectedBrand);
    final liveProgress = cam.isConnecting
        ? (cam.smartConnectStepMessage ??
            cam.wakeupStatusMessage ??
            '正在连接$brandName相机…')
        : null;

    final Color readinessDotColor;
    final String readinessText;
    if (cam.usbCameras.isNotEmpty) {
      readinessDotColor = ShutterDropColors.success;
      readinessText = '已检测到数据线：${cam.usbCameras.first.productName}';
    } else if (saved != null && saved.hasWifiCredentials) {
      readinessDotColor = ShutterDropColors.success;
      readinessText = '已记住热点：${saved.wifiSsid}';
    } else if (ble != null && ble.isConnected) {
      readinessDotColor = ShutterDropColors.cyan;
      readinessText = '蓝牙已就绪：${ble.connectedDeviceName ?? '相机伴侣'}';
    } else {
      readinessDotColor = ShutterDropColors.textMuted;
      readinessText = '自动检测数据线、蓝牙唤醒或附近$brandName相机热点';
    }

    return Card(
      key: const Key('card_my_camera_hero'),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  '我的相机',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: ShutterDropColors.textPrimary,
                  ),
                ),
                const Spacer(),
                if (saved != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(
                          color: ShutterDropColors.success,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Text(
                        '已配对',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                    ],
                  )
                else
                  const Text(
                    '一键免输密码',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: ShutterDropColors.textMuted,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),

            // Horizontal Brand Capsules
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: _brandOrder.map((brand) {
                  final selected = _selectedBrand == brand;
                  final dotColor = selected
                      ? ShutterDropColors.canvas
                      : ShutterDropColors.forBrand(brand);
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: InkWell(
                      key: Key('brand_chip_${brand.name}'),
                      borderRadius: BorderRadius.circular(999),
                      onTap: cam.isConnecting ? null : () => _selectBrand(brand),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 170),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? ShutterDropColors.ink
                              : ShutterDropColors.surface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: selected
                                ? ShutterDropColors.ink
                                : ShutterDropColors.borderStrong,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: dotColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Text(
                              _shortBrandName(brand),
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: selected
                                    ? ShutterDropColors.canvas
                                    : ShutterDropColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),
            const SizedBox(height: 16),

            // Calm Remote Sleep confirmation notice after disconnecting
            if (!cam.isConnected &&
                !cam.isConnecting &&
                cam.lastSleepNotice != null &&
                cam.lastSleepNotice!.trim().isNotEmpty) ...[
              Container(
                key: const Key('banner_sleep_notice'),
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: ShutterDropColors.successSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: ShutterDropColors.success.withValues(alpha: 0.25),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: ShutterDropColors.success,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        cam.lastSleepNotice!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          height: 1.4,
                          color: ShutterDropColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // Calm Readiness / Live Progress Line
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: ShutterDropColors.canvas,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ShutterDropColors.border),
              ),
              child: Row(
                children: [
                  if (liveProgress != null)
                    const SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: ShutterDropColors.ink,
                      ),
                    )
                  else
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: readinessDotColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      liveProgress ?? readinessText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: ShutterDropColors.textSecondary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // Prominent BLE pairing entry right inside the main connection card
            Material(
              color: ShutterDropColors.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                key: const Key('row_hero_ble_pairing'),
                borderRadius: BorderRadius.circular(10),
                onTap: cam.isConnecting ? null : _openBleCompanionSheet,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: (ble?.isConnected == true)
                          ? ShutterDropColors.success.withValues(alpha: 0.45)
                          : (saved != null && saved.hasBleDevice)
                              ? ShutterDropColors.border
                              : ShutterDropColors.cyan.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        (ble?.isConnected == true)
                            ? Icons.bluetooth_connected_rounded
                            : Icons.bluetooth_searching_rounded,
                        size: 18,
                        color: (ble?.isConnected == true)
                            ? ShutterDropColors.success
                            : (saved != null && saved.hasBleDevice)
                                ? ShutterDropColors.cyan
                                : ShutterDropColors.ink,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              (ble?.isConnected == true)
                                  ? '蓝牙伴侣：${(ble?.connectedDeviceName?.isNotEmpty == true) ? ble!.connectedDeviceName! : '已连接'}'
                                  : (saved != null && saved.hasBleDevice)
                                      ? '蓝牙伴侣：${(saved.bleDeviceName?.isNotEmpty == true) ? saved.bleDeviceName! : '已绑定（支持关机唤醒）'}'
                                      : '第一步：配对相机蓝牙（推荐）',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: ShutterDropColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              (ble?.isConnected == true)
                                  ? '已就绪 · 支持关机唤醒 Wi-Fi 与时钟校准'
                                  : (saved != null && saved.hasBleDevice)
                                      ? '本机已独立绑定 · 支持关机唤醒与一键拉图（点此管理）'
                                      : '先完成蓝牙配对，解锁关机状态一键唤醒与拉图',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: ShutterDropColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: ShutterDropColors.textMuted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),

            // Compact 1-tap hotspot config row right above 下载照片
            Material(
              color: ShutterDropColors.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                key: const Key('row_hero_hotspot_config'),
                borderRadius: BorderRadius.circular(10),
                onTap: cam.isConnecting ? null : _openCameraQrSheet,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: ShutterDropColors.border),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        (saved != null && saved.hasWifiCredentials)
                            ? Icons.wifi_lock_rounded
                            : Icons.wifi_find_rounded,
                        size: 16,
                        color: (saved != null && saved.hasWifiCredentials)
                            ? ShutterDropColors.success
                            : ShutterDropColors.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          (saved != null && saved.hasWifiCredentials)
                              ? '相机热点：${saved.wifiSsid} · 修改'
                              : '填写相机热点与密码（免扫二维码）',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: ShutterDropColors.textPrimary,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Icon(
                        Icons.chevron_right_rounded,
                        size: 16,
                        color: ShutterDropColors.textMuted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),

            // ONE big deep-charcoal primary CTA: 下载照片
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const Key('btn_smart_download_photos'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                ),
                onPressed: cam.isConnecting ? null : _smartDownloadNow,
                icon: const Icon(Icons.download_rounded, size: 19),
                label: Text(
                  cam.isConnecting ? '正在连接…' : '下载照片',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),

            if (cam.isConnecting) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const Key('btn_cancel_connect'),
                  onPressed: cam.cancelSmartConnect,
                  icon: const Icon(Icons.close_rounded, size: 17),
                  label: const Text('取消连接'),
                ),
              ),
            ],

            // Quiet secondary outlined demo CTA when demo simulator is enabled
            if (AppBuildConfig.enableDemoSim) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  key: const Key('btn_sim_power_off_wake'),
                  onPressed: cam.isConnecting
                      ? null
                      : () async {
                          final ok = await cam.wakePowerOffCameraAndConnect(
                            brand: _selectedBrand,
                            ble: _effectiveBle,
                            simulated: true,
                          );
                          if (ok && mounted) {
                            widget.onConnectedGoGallery();
                          }
                        },
                  child: const Text('模拟关机唤醒'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w700,
          color: ShutterDropColors.textSecondary,
          letterSpacing: 0.1,
        ),
      ),
    );
  }
}

class _HelperActionRow extends StatelessWidget {
  const _HelperActionRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: ShutterDropColors.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                icon,
                size: 18,
                color: ShutterDropColors.textPrimary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: ShutterDropColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: ShutterDropColors.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}

class _SimulatorRow extends StatelessWidget {
  const _SimulatorRow({
    super.key,
    required this.dotColor,
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.onTap,
  });

  final Color dotColor;
  final String title;
  final String subtitle;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: ShutterDropColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 12,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: ShutterDropColors.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}

class _KeyValueLine extends StatelessWidget {
  const _KeyValueLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 12.5,
            color: ShutterDropColors.textSecondary,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: ShutterDropColors.textPrimary,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
