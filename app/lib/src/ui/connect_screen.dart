import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../config/app_build_config.dart';
import '../state/ble_gps_controller.dart';
import '../state/camera_session_controller.dart';
import '../state/platform_bridge.dart';
import '../theme/shutterdrop_theme.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    super.key,
    required this.controller,
    this.bleController,
    required this.onConnectedGoGallery,
    required this.onConnectedGoTransfers,
  });

  final CameraSessionController controller;
  final BleGpsController? bleController;
  final VoidCallback onConnectedGoGallery;
  final VoidCallback onConnectedGoTransfers;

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

  @override
  void initState() {
    super.initState();
    _hostController = TextEditingController(text: _wifiProtocol.defaultHost);
    _portController = TextEditingController(
      text: _wifiProtocol.defaultPort.toString(),
    );
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _ssidController.dispose();
    _passController.dispose();
    super.dispose();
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

  void _selectBrand(CameraBrand brand) {
    final protocol = _defaultProtocolForBrand(brand);
    setState(() {
      _selectedBrand = brand;
      _wifiProtocol = protocol;
      _hostController.text = protocol.defaultHost;
      _portController.text = protocol.defaultPort.toString();
    });
  }

  void _selectProtocol(WifiProtocol protocol) {
    setState(() {
      _wifiProtocol = protocol;
      _hostController.text = protocol.defaultHost;
      _portController.text = protocol.defaultPort.toString();
    });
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

  void _openWifiAdvancedSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: ShutterDropColors.surface,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final cam = widget.controller;
            return Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                4,
                20,
                MediaQuery.of(sheetContext).viewInsets.bottom + 24,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Wi-Fi 高级设置',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: ShutterDropColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      '多数情况下保持品牌默认参数即可，仅在自定义局域网或自动切换热点时修改。',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: ShutterDropColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      '连接协议',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: ShutterDropColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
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
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _hostController,
                            decoration: const InputDecoration(
                              labelText: '相机 IP 地址',
                            ),
                            style: const TextStyle(
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 108,
                          child: TextField(
                            controller: _portController,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: '端口'),
                            style: const TextStyle(
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      value: _bindOsWifi,
                      onChanged: (v) {
                        setState(() => _bindOsWifi = v);
                        setSheetState(() {});
                      },
                      title: const Text(
                        '自动切到相机无外网热点',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: const Text(
                        '连接时自动填写相机 Wi-Fi 名称与密码',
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
                        decoration: const InputDecoration(
                          labelText: '相机 Wi-Fi 名称 (SSID)',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _passController,
                        obscureText: true,
                        decoration: const InputDecoration(
                          labelText: 'Wi-Fi 密码',
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton(
                            onPressed: cam.isConnecting
                                ? null
                                : () {
                                    Navigator.of(sheetContext).pop();
                                    _connectWifiNow();
                                  },
                            child: const Text('使用此配置连接'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        TextButton(
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          child: const Text('关闭'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _openPowerOffGuideSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: ShutterDropColors.surface,
      builder: (sheetContext) {
        final profile = PowerOffWakeupCatalog.forBrand(_selectedBrand);
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_shortBrandName(_selectedBrand)}相机设置步骤',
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
                    color: ShutterDropColors.surfaceElevated,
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
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: const Text('我知道了'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openFtpSheet() {
    final cam = widget.controller;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: ShutterDropColors.surface,
      builder: (sheetContext) {
        final ip = cam.localIpAddress ?? '本机局域网 IP';
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'FTP 拍完自动传图',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: ShutterDropColors.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '适合棚拍与活动现场：相机里填好下面的接收地址，每按一次快门，照片就会自动传到手机。',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.55,
                  color: ShutterDropColors.textSecondary,
                ),
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: ShutterDropColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: ShutterDropColors.border),
                ),
                child: Column(
                  children: [
                    _KeyValueLine(label: '接收地址', value: '$ip:2121'),
                    const SizedBox(height: 6),
                    const _KeyValueLine(label: '账号', value: 'shutter'),
                    const SizedBox(height: 6),
                    const _KeyValueLine(label: '密码', value: 'drop'),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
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
                  icon: const Icon(Icons.wifi_tethering_rounded, size: 18),
                  label: const Text('开启 FTP 接收'),
                ),
              ),
              if (AppBuildConfig.enableDemoSim) ...[
                const SizedBox(height: 10),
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
                    icon: const Icon(Icons.upload_file_rounded, size: 18),
                    label: const Text('模拟索尼推图'),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  void _openSimulatorSheet() {
    final cam = widget.controller;
    const entries = [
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
                const Text(
                  '离线体验（五品牌虚拟相机）',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: ShutterDropColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  '没带相机也能完整体验选片、滤镜调色、水印导出和面对面扫码送图。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  decoration: BoxDecoration(
                    color: ShutterDropColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: ShutterDropColors.border),
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < entries.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        _SimulatorRow(
                          key: Key('btn_sim_${entries[i].brand.name}'),
                          dotColor: ShutterDropColors.forBrand(
                            entries[i].brand,
                          ),
                          title: entries[i].title,
                          subtitle: entries[i].subtitle,
                          enabled: !cam.isConnecting,
                          onTap: () async {
                            Navigator.of(sheetContext).pop();
                            final ok = await cam.connectBrandSimulator(
                              entries[i].brand,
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
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.controller;
    final ble = widget.bleController;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
      children: [
        if (cam.statusError != null)
          Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: ShutterDropColors.dangerSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: ShutterDropColors.danger.withValues(alpha: 0.28),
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
              ],
            ),
          ),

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

        // Connected Camera Card (only when connected)
        if (cam.isConnected) ...[
          _buildConnectedCard(cam),
          const SizedBox(height: 20),
        ],

        // Step 1: Select Camera Brand
        const _SectionLabel(title: '1. 选择你的相机'),
        const SizedBox(height: 10),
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
                  onTap: () => _selectBrand(brand),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 170),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 9,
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
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w500,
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
        const SizedBox(height: 22),

        // Step 2: Choose Connection Method
        const _SectionLabel(title: '2. 选择连接方式'),
        const SizedBox(height: 10),

        // Card A: USB-C Wired
        _buildUsbCard(cam),
        const SizedBox(height: 12),

        // Card B: Wi-Fi Wireless
        _buildWifiCard(cam),
        const SizedBox(height: 12),

        // Card C: Power-Off Backpack BLE Wakeup
        _buildPowerOffCard(cam, ble),
        const SizedBox(height: 22),

        // Subtle "More Ways" section
        const _SectionLabel(title: '更多方式'),
        const SizedBox(height: 10),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              _MoreActionRow(
                key: const Key('row_more_ftp'),
                icon: Icons.bolt_rounded,
                title: 'FTP 拍完自动传图',
                subtitle: '适合棚拍与活动现场，按下快门自动传到手机',
                onTap: _openFtpSheet,
              ),
              if (AppBuildConfig.enableDemoSim) ...[
                const Divider(height: 1, indent: 52),
                _MoreActionRow(
                  key: const Key('row_more_simulator'),
                  icon: Icons.auto_awesome_outlined,
                  title: '离线体验（五品牌虚拟相机）',
                  subtitle: '身边没带相机？直接体验五品牌选片与送图',
                  onTap: _openSimulatorSheet,
                ),
              ],
            ],
          ),
        ),
      ],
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

  Widget _buildUsbCard(CameraSessionController cam) {
    final hasUsb = cam.usbCameras.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.usb_rounded,
                  size: 20,
                  color: ShutterDropColors.textPrimary,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '插线直连（最快）',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: ShutterDropColors.textPrimary,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: cam.refreshUsbCameras,
                  child: const Text('刷新'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              '用数据线把相机连上手机，插上就能直接看图导入原片。',
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: ShutterDropColors.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            if (!hasUsb)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: ShutterDropColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: ShutterDropColors.border),
                ),
                child: const Row(
                  children: [
                    SizedBox(
                      width: 6,
                      height: 6,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: ShutterDropColors.textMuted,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '未检测到数据线相机，插上线并在弹窗点“允许”即可',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              ...cam.usbCameras.map(
                (d) => Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                  decoration: BoxDecoration(
                    color: ShutterDropColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: ShutterDropColors.border),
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
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              d.productName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: ShutterDropColors.textPrimary,
                              ),
                            ),
                            Text(
                              d.manufacturerName,
                              style: const TextStyle(
                                fontSize: 12,
                                color: ShutterDropColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton(
                        onPressed: cam.isConnecting
                            ? null
                            : () async {
                                final ok = await cam.connectUsb(d);
                                if (ok && mounted) {
                                  widget.onConnectedGoGallery();
                                }
                              },
                        child: const Text('直连'),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildWifiCard(CameraSessionController cam) {
    final brandName = _shortBrandName(_selectedBrand);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(
                  Icons.wifi_rounded,
                  size: 20,
                  color: ShutterDropColors.textPrimary,
                ),
                SizedBox(width: 8),
                Text(
                  'Wi-Fi 无线连接',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: ShutterDropColors.textPrimary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '在手机设置里连上$brandName相机的 Wi-Fi 后，点下方按钮直接连接。',
              style: const TextStyle(
                fontSize: 13,
                height: 1.5,
                color: ShutterDropColors.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: cam.isConnecting ? null : _connectWifiNow,
                child: const Text('连接相机 Wi-Fi'),
              ),
            ),
            const SizedBox(height: 4),
            Center(
              child: TextButton(
                key: const Key('btn_wifi_advanced'),
                onPressed: _openWifiAdvancedSheet,
                child: const Text('高级设置（IP / 端口 / 热点）'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPowerOffCard(
    CameraSessionController cam,
    BleGpsController? ble,
  ) {
    final statusMsg = cam.wakeupStatusMessage;
    return Card(
      key: const Key('card_power_off_transfer'),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(
                  Icons.bluetooth_searching_rounded,
                  size: 20,
                  color: ShutterDropColors.textPrimary,
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '关机取图（包内蓝牙唤醒）',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: ShutterDropColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              '不用把相机从包里拿出来开机，蓝牙一键唤醒后直接传原图，传完还能远程休眠。',
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: ShutterDropColors.textSecondary,
              ),
            ),
            if (statusMsg != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: ShutterDropColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: ShutterDropColors.cyan,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        statusMsg,
                        style: const TextStyle(
                          fontSize: 12,
                          color: ShutterDropColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    key: const Key('btn_ble_wake_connect'),
                    onPressed: (cam.isConnecting || ble == null)
                        ? null
                        : () async {
                            final ok = await cam.wakePowerOffCameraAndConnect(
                              brand: _selectedBrand,
                              ble: ble,
                              host: _hostController.text,
                              port: int.tryParse(_portController.text),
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
                if (AppBuildConfig.enableDemoSim) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton(
                      key: const Key('btn_sim_power_off_wake'),
                      onPressed: (cam.isConnecting || ble == null)
                          ? null
                          : () async {
                              final ok = await cam.wakePowerOffCameraAndConnect(
                                brand: _selectedBrand,
                                ble: ble,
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
            const SizedBox(height: 4),
            Center(
              child: TextButton(
                key: const Key('btn_power_off_guide'),
                onPressed: _openPowerOffGuideSheet,
                child: const Text('查看相机设置步骤'),
              ),
            ),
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
    return Text(
      title,
      style: const TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w700,
        color: ShutterDropColors.textSecondary,
        letterSpacing: 0.1,
      ),
    );
  }
}

class _MoreActionRow extends StatelessWidget {
  const _MoreActionRow({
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
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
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
