import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config/app_build_config.dart';
import '../share/exif_watermark_renderer.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../state/guest_drop_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'cube_import_dialog.dart';
import 'qr_code_card.dart';

class GuestDropScreen extends StatefulWidget {
  const GuestDropScreen({
    super.key,
    required this.cameraController,
    required this.filterController,
    required this.guestDropController,
    required this.onGoConnect,
    required this.onGoGallery,
  });

  final CameraSessionController cameraController;
  final FilterLibraryController filterController;
  final GuestDropController guestDropController;
  final VoidCallback onGoConnect;
  final VoidCallback onGoGallery;

  @override
  State<GuestDropScreen> createState() => _GuestDropScreenState();
}

class _GuestDropScreenState extends State<GuestDropScreen> {
  late final TextEditingController _ssidController;
  late final TextEditingController _passController;
  late final TextEditingController _relayController;
  late final TextEditingController _cardNameController;
  late final TextEditingController _cardHandleController;
  late final TextEditingController _cardBioController;

  @override
  void initState() {
    super.initState();
    final gd = widget.guestDropController;
    _ssidController = TextEditingController(text: gd.hotspotSsid);
    _passController = TextEditingController(text: gd.hotspotPassword);
    _relayController = TextEditingController(text: gd.cloudRelayUrl);
    _cardNameController =
        TextEditingController(text: gd.photographerCard.displayName);
    _cardHandleController =
        TextEditingController(text: gd.photographerCard.handle);
    _cardBioController = TextEditingController(text: gd.photographerCard.bio);
  }

  @override
  void dispose() {
    _ssidController.dispose();
    _passController.dispose();
    _relayController.dispose();
    _cardNameController.dispose();
    _cardHandleController.dispose();
    _cardBioController.dispose();
    super.dispose();
  }

  Future<void> _launchFromAlbum() async {
    final cam = widget.cameraController;
    final picked = cam.filteredMedia.where(cam.isPicked).toList(growable: false);
    final selected = cam.filteredMedia
        .where((m) => cam.selectedIds.contains(m.id))
        .toList(growable: false);
    final chosen = selected.isNotEmpty
        ? selected
        : (picked.isNotEmpty ? picked : cam.filteredMedia.take(2).toList());

    await widget.guestDropController.startDropFromMedia(
      items: chosen,
      cam: cam,
      filters: widget.filterController,
    );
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
        final cam = widget.cameraController;
        final flt = widget.filterController;
        final gd = widget.guestDropController;

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            if (gd.hasActiveSession) ...[
              _buildActiveQrCard(gd),
              const SizedBox(height: 12),
            ],
            _buildHeaderAndModeCard(cam, flt, gd),
            const SizedBox(height: 12),
            _buildFilterLibraryCard(flt),
            const SizedBox(height: 12),
            _buildPhotographerCardSection(gd),
          ],
        );
      },
    );
  }

  Widget _buildHeaderAndModeCard(
    CameraSessionController cam,
    FilterLibraryController flt,
    GuestDropController gd,
  ) {
    final filterDesc = flt.activePreset.isIdentity
        ? '原片直出'
        : '${flt.activePreset.name} ${(flt.intensity * 100).round()}%';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.qr_code_2, color: ShutterDropColors.accent),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '免加微信 · 现场扫码送图',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: ShutterDropColors.cyan.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: ShutterDropColors.cyan.withValues(alpha: 0.45),
                    ),
                  ),
                  child: const Text(
                    '无压缩原图',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: ShutterDropColors.cyan,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              '帮路人拍照后不用加微信，直接在当前页生成二维码：对方用手机相机/浏览器扫码即可把调色成片原图存进相册。',
              style: TextStyle(
                fontSize: 12,
                color: ShutterDropColors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),

            Row(
              children: [
                Expanded(
                  child: _ModeChoiceButton(
                    key: const Key('mode_lan_hotspot'),
                    title: '离线热点直传',
                    subtitle: '零流量 · 局域网直连',
                    icon: Icons.wifi_tethering,
                    selected: gd.mode == GuestDropMode.lanHotspot,
                    onTap: () => gd.setMode(GuestDropMode.lanHotspot),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _ModeChoiceButton(
                    key: const Key('mode_cloud_relay'),
                    title: '5G 公网快传',
                    subtitle: '不用连热点 · 阅后即焚',
                    icon: Icons.cloud_upload_outlined,
                    selected: gd.mode == GuestDropMode.cloudRelay,
                    onTap: () => gd.setMode(GuestDropMode.cloudRelay),
                  ),
                ),
              ],
            ),

            if (gd.mode == GuestDropMode.cloudRelay) ...[
              const SizedBox(height: 10),
              TextField(
                key: const Key('input_cloud_relay_url'),
                controller: _relayController,
                onChanged: gd.updateCloudRelayUrl,
                decoration: const InputDecoration(
                  labelText: '5G 中转服务地址（支持自部署 cloud/guest_drop_worker）',
                  hintText: 'https://drop.yourdomain.workers.dev',
                ),
              ),
            ],

            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  const Text(
                    '有效期:',
                    style: TextStyle(
                      fontSize: 12,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  for (final min in [5, 10, 15, 30])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text('$min 分钟'),
                        selected: gd.ttlMinutes == min,
                        onSelected: (_) => gd.setTtlMinutes(min),
                      ),
                    ),
                  const SizedBox(width: 6),
                  Text(
                    '滤镜: $filterDesc',
                    style: const TextStyle(
                      fontSize: 11,
                      color: ShutterDropColors.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: WatermarkStyle.values.map((style) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(style.label),
                      selected: gd.watermarkStyle == style,
                      onSelected: (_) => gd.setWatermarkStyle(style),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),

            if (gd.lastError != null) ...[
              const SizedBox(height: 10),
              Text(
                gd.lastError!,
                style: const TextStyle(
                  fontSize: 12,
                  color: ShutterDropColors.danger,
                ),
              ),
            ],

            const SizedBox(height: 12),
            if (!cam.isConnected)
              OutlinedButton.icon(
                onPressed: widget.onGoConnect,
                icon: const Icon(Icons.cable),
                label: const Text(
                  AppBuildConfig.enableDemoSim
                      ? '先连接相机或打开五品牌虚拟实验室选片'
                      : '先连接相机选片',
                ),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('btn_create_guest_drop'),
                      onPressed: gd.isBusy ? null : _launchFromAlbum,
                      icon: const Icon(Icons.qr_code),
                      label: Text(
                        gd.isBusy
                            ? '正在合成取图码…'
                            : '用${cam.selectedIds.isNotEmpty ? "已选 ${cam.selectedIds.length} 张" : cam.pickedCount > 0 ? "精选 ${cam.pickedCount} 张" : "相册前 2 张"}生成取图码',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: '去相册挑片',
                    onPressed: widget.onGoGallery,
                    icon: const Icon(Icons.photo_library_outlined),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveQrCard(GuestDropController gd) {
    final payload = gd.activeQrPayload ?? '';
    final isLan = gd.activeSessionMode == GuestDropMode.lanHotspot;
    final exp = gd.expiresAt;
    final expText = exp == null
        ? ''
        : '${exp.hour.toString().padLeft(2, '0')}:${exp.minute.toString().padLeft(2, '0')}';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.qr_code_scanner, color: ShutterDropColors.success),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    gd.showWifiQr ? '第 1 步：路人扫码连热点' : '请让对方直接扫码保存原图',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (isLan)
                  TextButton.icon(
                    key: const Key('btn_toggle_wifi_qr'),
                    onPressed: () => gd.setShowWifiQr(!gd.showWifiQr),
                    icon: Icon(
                      gd.showWifiQr ? Icons.photo : Icons.wifi,
                      size: 16,
                    ),
                    label: Text(gd.showWifiQr ? '切回取图码' : '先扫连热点'),
                  ),
              ],
            ),
            if (gd.statusNote != null)
              Text(
                gd.statusNote!,
                style: const TextStyle(
                  fontSize: 12,
                  color: ShutterDropColors.textSecondary,
                ),
              ),
            const SizedBox(height: 12),

            Center(
              child: QrCodeView(
                key: const Key('guest_drop_qr_view'),
                payload: payload,
                size: 204,
              ),
            ),

            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: ShutterDropColors.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ShutterDropColors.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      payload,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: payload));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('已复制取图链接')),
                      );
                    },
                    child: const Text('复制'),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _TelemetryChip(
                  icon: Icons.photo_outlined,
                  label: '待取 ${gd.activePhotos.length} 张',
                ),
                _TelemetryChip(
                  icon: Icons.visibility_outlined,
                  label: '已访问 ${gd.visitorCount} 次',
                ),
                _TelemetryChip(
                  icon: Icons.download_done,
                  label: '已保存 ${gd.totalDownloadCount} 次',
                ),
                if (expText.isNotEmpty)
                  _TelemetryChip(
                    icon: Icons.timer_outlined,
                    label: '$expText 自动失效',
                  ),
              ],
            ),

            if (isLan) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ssidController,
                      onChanged: (v) => gd.updateHotspotConfig(
                        ssid: v,
                        password: _passController.text,
                      ),
                      decoration: const InputDecoration(
                        labelText: '我的热点名称 (Wi-Fi QR)',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _passController,
                      onChanged: (v) => gd.updateHotspotConfig(
                        ssid: _ssidController.text,
                        password: v,
                      ),
                      decoration: const InputDecoration(
                        labelText: '热点密码（可留空）',
                      ),
                    ),
                  ),
                ],
              ),
            ],

            const SizedBox(height: 12),
            Row(
              children: [
                if (AppBuildConfig.enableDemoSim) ...[
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('btn_sim_guest_pickup'),
                      onPressed: gd.simulateGuestPickup,
                      icon: const Icon(Icons.touch_app_outlined, size: 17),
                      label: const Text('模拟路人扫码取图'),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: FilledButton.tonalIcon(
                    key: const Key('btn_destroy_guest_drop'),
                    onPressed: gd.destroySession,
                    icon: const Icon(Icons.delete_outline, size: 17),
                    label: const Text('关闭并销毁'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterLibraryCard(FilterLibraryController flt) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.auto_fix_high, color: ShutterDropColors.gold),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '五品牌色彩预设 (.NP3 / .xmp / .cube)',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton.icon(
                  key: const Key('btn_open_cube_import'),
                  onPressed: () {
                    showDialog<String?>(
                      context: context,
                      builder: (_) => CubeImportDialog(filterController: flt),
                    );
                  },
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('导入滤镜'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: BuiltInFilterPresets.categories.map((cat) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(cat),
                      visualDensity: VisualDensity.compact,
                      selected: flt.selectedCategory == cat,
                      onSelected: (_) => flt.setSelectedCategory(cat),
                    ),
                  );
                }).toList(growable: false),
              ),
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: flt.filteredPresets.map((preset) {
                  final selected = flt.activePreset.id == preset.id;
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: InputChip(
                      selected: selected,
                      label: Text(preset.name),
                      onSelected: (_) => flt.selectPreset(preset.id),
                      onDeleted: preset.isCustom
                          ? () => flt.removeCustomPreset(preset.id)
                          : null,
                    ),
                  );
                }).toList(growable: false),
              ),
            ),
            if (!flt.activePreset.isIdentity) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Text(
                    '滤镜强度',
                    style: TextStyle(
                      fontSize: 12,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      value: flt.intensity,
                      min: 0.0,
                      max: 1.0,
                      divisions: 20,
                      onChanged: flt.setIntensity,
                    ),
                  ),
                  Text(
                    '${(flt.intensity * 100).round()}%',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPhotographerCardSection(GuestDropController gd) {
    final card = gd.photographerCard;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              key: const Key('switch_photographer_card'),
              contentPadding: EdgeInsets.zero,
              title: const Text(
                '取图页展示摄影师名片（不暴露微信号）',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              ),
              subtitle: const Text(
                '可附上小红书 / Instagram / 微博主页，路人收图时自愿关注',
                style: TextStyle(fontSize: 12),
              ),
              value: card.enabled,
              onChanged: (enabled) =>
                  gd.updatePhotographerCard(card.copyWith(enabled: enabled)),
            ),
            if (card.enabled) ...[
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: ['小红书', 'Instagram', '微博', '抖音'].map((platform) {
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(platform),
                        selected: card.platform == platform,
                        onSelected: (_) => gd.updatePhotographerCard(
                          card.copyWith(platform: platform),
                        ),
                      ),
                    );
                  }).toList(growable: false),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _cardNameController,
                      onChanged: (v) => gd.updatePhotographerCard(
                        card.copyWith(displayName: v),
                      ),
                      decoration: const InputDecoration(
                        labelText: '摄影师署名',
                        hintText: '如：西陵快门',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: const Key('input_card_handle'),
                      controller: _cardHandleController,
                      onChanged: (v) => gd.updatePhotographerCard(
                        card.copyWith(handle: v),
                      ),
                      decoration: const InputDecoration(
                        labelText: '主页 ID（非微信号）',
                        hintText: '@shutterdrop',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _cardBioController,
                onChanged: (v) =>
                    gd.updatePhotographerCard(card.copyWith(bio: v)),
                decoration: const InputDecoration(
                  labelText: '一句话寄语（可选）',
                  hintText: '扫街人像随拍，喜欢可以小红书艾特返图',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ModeChoiceButton extends StatelessWidget {
  const _ModeChoiceButton({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: selected
              ? ShutterDropColors.accent.withValues(alpha: 0.14)
              : ShutterDropColors.surfaceElevated,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? ShutterDropColors.accent
                : ShutterDropColors.border,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 18,
              color: selected
                  ? ShutterDropColors.accent
                  : ShutterDropColors.textSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: selected
                          ? ShutterDropColors.textPrimary
                          : ShutterDropColors.textSecondary,
                    ),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TelemetryChip extends StatelessWidget {
  const _TelemetryChip({
    required this.icon,
    required this.label,
  });

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: ShutterDropColors.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: ShutterDropColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: ShutterDropColors.cyan),
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(fontSize: 11)),
        ],
      ),
    );
  }
}
