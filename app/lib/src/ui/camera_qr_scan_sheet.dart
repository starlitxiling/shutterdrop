import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../state/camera_session_controller.dart';
import '../theme/shutterdrop_theme.dart';

/// Warm light-paper modal sheet for pairing a camera via its on-screen Wi-Fi
/// QR payload (standard `WIFI:S:...;T:WPA;P:...;;`, Sony `W01:...`, or direct
/// SSID + password entry) with zero heavy camera-ML binary dependencies.
class CameraQrScanSheet extends StatefulWidget {
  const CameraQrScanSheet({
    super.key,
    required this.controller,
    required this.initialBrand,
    this.onConnectedGoGallery,
  });

  final CameraSessionController controller;
  final CameraBrand initialBrand;
  final VoidCallback? onConnectedGoGallery;

  static Future<bool?> show(
    BuildContext context, {
    required CameraSessionController controller,
    required CameraBrand initialBrand,
    VoidCallback? onConnectedGoGallery,
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: ShutterDropColors.surface,
      builder: (_) => CameraQrScanSheet(
        controller: controller,
        initialBrand: initialBrand,
        onConnectedGoGallery: onConnectedGoGallery,
      ),
    );
  }

  @override
  State<CameraQrScanSheet> createState() => _CameraQrScanSheetState();
}

class _CameraQrScanSheetState extends State<CameraQrScanSheet> {
  final _qrInputController = TextEditingController();
  final _ssidController = TextEditingController();
  final _passController = TextEditingController();

  CameraWifiCredentials? _parsedFromQr;
  String? _parseHint;
  bool _obscurePass = true;
  bool _syncingFromQr = false;

  @override
  void initState() {
    super.initState();
    final saved = widget.controller.savedCameras.forBrand(widget.initialBrand);
    if (saved != null && saved.wifiSsid.trim().isNotEmpty) {
      _ssidController.text = saved.wifiSsid;
      _passController.text = saved.wifiPassphrase;
    }
    _qrInputController.addListener(_handleQrInputChanged);
    _ssidController.addListener(_handleManualChanged);
    _passController.addListener(_handleManualChanged);
  }

  @override
  void dispose() {
    _qrInputController.removeListener(_handleQrInputChanged);
    _ssidController.removeListener(_handleManualChanged);
    _passController.removeListener(_handleManualChanged);
    _qrInputController.dispose();
    _ssidController.dispose();
    _passController.dispose();
    super.dispose();
  }

  void _handleQrInputChanged() {
    final raw = _qrInputController.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _parsedFromQr = null;
        _parseHint = null;
      });
      return;
    }

    final parsed = CameraWifiQrParser.parse(raw);
    if (parsed != null) {
      _syncingFromQr = true;
      _ssidController.text = parsed.ssid;
      _passController.text = parsed.passphrase;
      _syncingFromQr = false;
      setState(() {
        _parsedFromQr = parsed;
        _parseHint = null;
      });
    } else {
      setState(() {
        _parsedFromQr = null;
        _parseHint = '未识别为标准相机 Wi-Fi 二维码，可直接在下方填写热点名称和密码。';
      });
    }
  }

  void _handleManualChanged() {
    if (_syncingFromQr) return;
    setState(() {});
  }

  CameraBrand get _effectiveBrand {
    final fromQr = _parsedFromQr?.brandHint;
    if (fromQr != null) return fromQr;
    final ssid = _ssidController.text.trim();
    if (ssid.isNotEmpty) {
      final inferred = CameraWifiQrParser.inferBrandFromSsid(ssid);
      if (inferred != null) return inferred;
    }
    return widget.initialBrand;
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

  Future<void> _pasteFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (!mounted) return;
      if (text.isEmpty) {
        setState(() {
          _parseHint = '剪贴板暂无内容，请先复制相机配网文本，或直接在下方填写热点名称与密码。';
        });
        return;
      }
      _qrInputController.text = text;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _parseHint = '读取剪贴板失败，请长按输入框手动粘贴。';
      });
    }
  }

  Future<void> _connectAndSave() async {
    final ssid = _ssidController.text.trim();
    if (ssid.isEmpty) return;

    final brand = _effectiveBrand;
    final creds = CameraWifiCredentials(
      ssid: ssid,
      passphrase: _passController.text,
      brandHint: brand,
      hostHint: _parsedFromQr?.hostHint,
      rawPayload: _qrInputController.text.trim().isNotEmpty
          ? _qrInputController.text.trim()
          : 'SSID=$ssid',
    );

    final ok = await widget.controller.connectFromWifiQr(
      creds,
      fallbackBrand: widget.initialBrand,
    );
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
      widget.onConnectedGoGallery?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final cam = widget.controller;
        final ssid = _ssidController.text.trim();
        final brand = _effectiveBrand;
        final brandDot = ShutterDropColors.forBrand(brand);
        final hasPreview = ssid.isNotEmpty;

        return Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            4,
            20,
            MediaQuery.of(context).viewInsets.bottom + 24,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '相机二维码 / 热点配网',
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
                      onPressed: () => Navigator.of(context).pop(false),
                      icon: const Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: ShutterDropColors.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: ShutterDropColors.canvas,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: ShutterDropColors.border),
                  ),
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '方式一 · 用手机系统相机扫相机二维码',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textPrimary,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        '系统相机识别后可直接加入相机 Wi-Fi 热点，连上后切回本应用点「下载照片」即可传图。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.45,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                      SizedBox(height: 8),
                      Text(
                        '方式二 · 粘贴配网信息或手动填热点与密码',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textPrimary,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        '下方粘贴相机二维码文本，或直接填写 SSID 与密码后点「连接并记住此相机」，后续免重输。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.45,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // QR Payload Paste Field
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '粘贴相机配网文本（可选）',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textPrimary,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      key: const Key('btn_qr_paste_clipboard'),
                      onPressed: cam.isConnecting ? null : _pasteFromClipboard,
                      icon: const Icon(Icons.content_paste_rounded, size: 15),
                      label: const Text('从剪贴板粘贴'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                TextField(
                  key: const Key('input_qr_payload'),
                  controller: _qrInputController,
                  enabled: !cam.isConnecting,
                  minLines: 2,
                  maxLines: 3,
                  style: const TextStyle(
                    fontSize: 13,
                    fontFeatures: [FontFeature.tabularFigures()],
                    color: ShutterDropColors.textPrimary,
                  ),
                  decoration: InputDecoration(
                    hintText:
                        '例如 WIFI:S:Nikon_Z5_1234;T:WPA;P:12345678;; 或索尼 W01:...',
                    suffixIcon: _qrInputController.text.isNotEmpty
                        ? IconButton(
                            tooltip: '清空',
                            onPressed: () => _qrInputController.clear(),
                            icon: const Icon(
                              Icons.clear_rounded,
                              size: 18,
                              color: ShutterDropColors.textMuted,
                            ),
                          )
                        : null,
                  ),
                ),

                if (_parseHint != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _parseHint!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: ShutterDropColors.accent,
                    ),
                  ),
                ],

                if (hasPreview) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const Key('qr_parsed_preview'),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: ShutterDropColors.canvas,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: ShutterDropColors.border),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: brandDot,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${_shortBrandName(brand)}相机热点 · $ssid',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: ShutterDropColors.textPrimary,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _passController.text.isNotEmpty
                                    ? (_parsedFromQr != null
                                        ? '已自动识别密码，点击连接即刻记住此相机'
                                        : '已填密码，点击连接即刻记住此相机')
                                    : '无密码热点（开放网络），点击连接即刻记住此相机',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: ShutterDropColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 16),
                const Text(
                  '热点与密码（可手动核对或直接填写）',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: ShutterDropColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('input_qr_ssid'),
                  controller: _ssidController,
                  enabled: !cam.isConnecting,
                  textInputAction: TextInputAction.next,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                  decoration: const InputDecoration(
                    labelText: '相机 Wi-Fi 名称 (SSID)',
                    hintText: '如 Z_5_8002847 / Nikon_Z5_XXXX / DIRECT-XXXX',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('input_qr_passphrase'),
                  controller: _passController,
                  enabled: !cam.isConnecting,
                  obscureText: _obscurePass,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) {
                    if (ssid.isNotEmpty && !cam.isConnecting) {
                      _connectAndSave();
                    }
                  },
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                  decoration: InputDecoration(
                    labelText: 'Wi-Fi 密码（若无密码可留空）',
                    suffixIcon: IconButton(
                      tooltip: _obscurePass ? '显示密码' : '隐藏密码',
                      onPressed: () =>
                          setState(() => _obscurePass = !_obscurePass),
                      icon: Icon(
                        _obscurePass
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                        color: ShutterDropColors.textSecondary,
                      ),
                    ),
                  ),
                ),

                if (cam.isConnecting && cam.smartConnectStepMessage != null) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: ShutterDropColors.ink,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          cam.smartConnectStepMessage!,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: ShutterDropColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],

                if (cam.statusError != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: ShutterDropColors.dangerSoft,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: ShutterDropColors.danger.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Text(
                      cam.statusError!,
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        color: ShutterDropColors.textPrimary,
                      ),
                    ),
                  ),
                ],

                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const Key('btn_qr_connect_and_save'),
                    onPressed: (cam.isConnecting || ssid.isEmpty)
                        ? null
                        : _connectAndSave,
                    child: Text(
                      cam.isConnecting ? '正在连接…' : '连接并记住此相机',
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Center(
                  child: TextButton(
                    onPressed: cam.isConnecting
                        ? null
                        : () =>
                            ShutterDropNative.instance.openWifiSettingsPanel(),
                    child: const Text('改为打开系统 Wi-Fi 面板手动连网'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
