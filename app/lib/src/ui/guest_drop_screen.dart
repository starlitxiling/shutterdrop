import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config/app_build_config.dart';
import '../share/exif_watermark_renderer.dart';
import '../share/guest_drop_types.dart';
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
  static const _tabularStyle = [FontFeature.tabularFigures()];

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
    if (gd.mode == GuestDropMode.lanHotspot) {
      gd.refreshNetworkHealth(
        isOnCameraWifi:
            widget.cameraController.connectionKind == CameraConnectionKind.wifiPtpIp,
      );
    }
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

  List<CameraMediaItem> _resolveChosenItems() {
    final cam = widget.cameraController;
    final picked = cam.filteredMedia.where(cam.isPicked).toList(growable: false);
    final selected = cam.filteredMedia
        .where((m) => cam.selectedIds.contains(m.id))
        .toList(growable: false);
    return selected.isNotEmpty
        ? selected
        : (picked.isNotEmpty ? picked : cam.filteredMedia.take(2).toList());
  }

  Future<void> _launchFromAlbum() async {
    final chosen = _resolveChosenItems();
    await widget.guestDropController.startDropFromMedia(
      items: chosen,
      cam: widget.cameraController,
      filters: widget.filterController,
    );
  }

  Future<void> _shareViaSystemNearby() async {
    final chosen = _resolveChosenItems();
    await widget.guestDropController.shareViaSystemNearby(
      items: chosen,
      cam: widget.cameraController,
      filters: widget.filterController,
    );
  }

  void _openFilterAndWatermarkSheet(
    FilterLibraryController flt,
    GuestDropController gd,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: ShutterDropColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          top: false,
          child: AnimatedBuilder(
            animation: Listenable.merge([flt, gd]),
            builder: (ctx, _) {
              final maxHeight = MediaQuery.of(ctx).size.height * 0.82;
              return ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: ShutterDropColors.borderStrong,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              '滤镜与画框设置',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: ShutterDropColors.textPrimary,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            key: const Key('btn_open_cube_import'),
                            onPressed: () {
                              showDialog<String?>(
                                context: ctx,
                                builder: (_) =>
                                    CubeImportDialog(filterController: flt),
                              );
                            },
                            icon: const Icon(Icons.add, size: 16),
                            label: const Text('导入预设'),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        '支持五大品牌与大师色彩预设，以及自定义 .NP3 / .xmp / .cube 文件。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 16),

                      const Text(
                        '色彩分类',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: BuiltInFilterPresets.categories.map((cat) {
                          final selected = flt.selectedCategory == cat;
                          return _PaperCapsule(
                            label: cat,
                            selected: selected,
                            onTap: () => flt.setSelectedCategory(cat),
                          );
                        }).toList(growable: false),
                      ),

                      const SizedBox(height: 16),
                      const Text(
                        '色彩预设',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: flt.filteredPresets.map((preset) {
                          final selected = flt.activePreset.id == preset.id;
                          return _PaperCapsule(
                            label: preset.name,
                            selected: selected,
                            onTap: () => flt.selectPreset(preset.id),
                            onDelete: preset.isCustom
                                ? () => flt.removeCustomPreset(preset.id)
                                : null,
                          );
                        }).toList(growable: false),
                      ),

                      if (!flt.activePreset.isIdentity) ...[
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            const Text(
                              '滤镜强度',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: ShutterDropColors.textPrimary,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '${(flt.intensity * 100).round()}%',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: ShutterDropColors.accent,
                                fontFeatures: _tabularStyle,
                              ),
                            ),
                          ],
                        ),
                        Slider(
                          value: flt.intensity,
                          min: 0.0,
                          max: 1.0,
                          divisions: 20,
                          onChanged: flt.setIntensity,
                        ),
                      ],

                      const SizedBox(height: 16),
                      const Divider(height: 1, color: ShutterDropColors.border),
                      const SizedBox(height: 16),

                      const Text(
                        '水印画框',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: WatermarkStyle.values.map((style) {
                          return _PaperCapsule(
                            label: style.label,
                            selected: gd.watermarkStyle == style,
                            onTap: () => gd.setWatermarkStyle(style),
                          );
                        }).toList(growable: false),
                      ),

                      const SizedBox(height: 20),
                      FilledButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: const Text('完成设置'),
                      ),
                    ],
                  ),
                ),
              );
            },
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
        widget.guestDropController,
      ]),
      builder: (context, _) {
        final cam = widget.cameraController;
        final flt = widget.filterController;
        final gd = widget.guestDropController;

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            if (gd.hasActiveSession) ...[
              _buildActiveQrCard(gd),
              const SizedBox(height: 14),
              Card(
                clipBehavior: Clip.antiAlias,
                child: Theme(
                  data: Theme.of(context).copyWith(
                    dividerColor: Colors.transparent,
                  ),
                  child: ExpansionTile(
                    key: const Key('tile_guest_drop_reconfigure'),
                    initiallyExpanded: false,
                    tilePadding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 4,
                    ),
                    childrenPadding: EdgeInsets.zero,
                    iconColor: ShutterDropColors.textSecondary,
                    collapsedIconColor: ShutterDropColors.textSecondary,
                    title: const Text(
                      '调整滤镜或重新生成取图码',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: ShutterDropColors.textPrimary,
                      ),
                    ),
                    subtitle: Text(
                      '${gd.mode == GuestDropMode.lanHotspot ? "离线热点直传" : "5G 扫码快传"} · ${gd.mode == GuestDropMode.cloudRelay && gd.cloudRelayUrl.trim().isEmpty ? "60 分钟" : "${gd.ttlMinutes} 分钟"} · ${gd.watermarkStyle.label}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: ShutterDropColors.textSecondary,
                        fontFeatures: _tabularStyle,
                      ),
                    ),
                    children: [
                      const Divider(height: 1, color: ShutterDropColors.border),
                      _buildSetupCardContent(cam, flt, gd, embedded: true),
                    ],
                  ),
                ),
              ),
            ] else
              _buildSetupCard(cam, flt, gd),
          ],
        );
      },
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
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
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
                    gd.showWifiQr ? '第 1 步 · 扫码连热点' : '请让对方扫码取图',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: ShutterDropColors.textPrimary,
                    ),
                  ),
                ),
                if (isLan)
                  InkWell(
                    key: const Key('btn_toggle_wifi_qr'),
                    onTap: () => gd.setShowWifiQr(!gd.showWifiQr),
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: ShutterDropColors.surfaceElevated,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: ShutterDropColors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            gd.showWifiQr
                                ? Icons.qr_code_2_rounded
                                : Icons.wifi_rounded,
                            size: 14,
                            color: ShutterDropColors.ink,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            gd.showWifiQr ? '扫码取图' : '先扫连热点',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: ShutterDropColors.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            if (gd.statusNote != null) ...[
              const SizedBox(height: 6),
              Text(
                gd.statusNote!,
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: ShutterDropColors.textSecondary,
                ),
              ),
            ],

            const SizedBox(height: 20),
            Center(
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: ShutterDropColors.canvas,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: ShutterDropColors.border),
                ),
                child: QrCodeView(
                  key: const Key('guest_drop_qr_view'),
                  payload: payload,
                  size: 216,
                ),
              ),
            ),

            if (!gd.showWifiQr && gd.activePhotoLinks.length > 1) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: ShutterDropColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: ShutterDropColors.border),
                ),
                child: Row(
                  children: [
                    TextButton(
                      key: const Key('btn_prev_photo_link'),
                      onPressed: gd.activePhotoLinkIndex > 0
                          ? () => gd.selectActivePhotoLink(
                                gd.activePhotoLinkIndex - 1,
                              )
                          : null,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('上一张'),
                    ),
                    Expanded(
                      child: Text(
                        '第 ${gd.activePhotoLinkIndex + 1}/${gd.activePhotoLinks.length} 张 · ${gd.activePhotoLinks[gd.activePhotoLinkIndex].filename}',
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textPrimary,
                          fontFeatures: _tabularStyle,
                        ),
                      ),
                    ),
                    TextButton(
                      key: const Key('btn_next_photo_link'),
                      onPressed: gd.activePhotoLinkIndex <
                              gd.activePhotoLinks.length - 1
                          ? () => gd.selectActivePhotoLink(
                                gd.activePhotoLinkIndex + 1,
                              )
                          : null,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('下一张'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  key: const Key('btn_copy_all_photo_links'),
                  onPressed: () {
                    final allText = gd.activePhotoLinks
                        .map((link) => '${link.filename}: ${link.url}')
                        .join('\n');
                    Clipboard.setData(ClipboardData(text: allText));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          '已复制全部 ${gd.activePhotoLinks.length} 条取图链接',
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.copy_all_rounded, size: 15),
                  label: const Text('复制全部链接'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],

            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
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
                        fontSize: 12,
                        fontFamily: 'monospace',
                        color: ShutterDropColors.textPrimary,
                        fontFeatures: _tabularStyle,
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
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('复制'),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 4,
              children: [
                _StatText('待取 ${gd.activePhotos.length} 张'),
                const _StatDot(),
                _StatText('已访问 ${gd.visitorCount} 次'),
                const _StatDot(),
                _StatText('已保存 ${gd.totalDownloadCount} 次'),
                if (expText.isNotEmpty) ...[
                  const _StatDot(),
                  _StatText('$expText 失效'),
                ],
              ],
            ),

            if (isLan) ...[
              const SizedBox(height: 12),
              Theme(
                data: Theme.of(context).copyWith(
                  dividerColor: Colors.transparent,
                ),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(top: 6, bottom: 4),
                  visualDensity: VisualDensity.compact,
                  iconColor: ShutterDropColors.textSecondary,
                  collapsedIconColor: ShutterDropColors.textSecondary,
                  title: const Text(
                    '热点信息设置（可选）',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                  children: [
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
                              labelText: '热点名称 (Wi-Fi QR)',
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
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
                ),
              ),
            ],

            const SizedBox(height: 16),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton.tonalIcon(
                  key: const Key('btn_destroy_guest_drop'),
                  onPressed: gd.destroySession,
                  style: FilledButton.styleFrom(
                    backgroundColor: ShutterDropColors.dangerSoft,
                    foregroundColor: ShutterDropColors.danger,
                  ),
                  icon: const Icon(Icons.delete_outline, size: 17),
                  label: const Text('关闭并销毁'),
                ),
                if (AppBuildConfig.enableDemoSim) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const Key('btn_sim_guest_pickup'),
                    onPressed: gd.simulateGuestPickup,
                    icon: const Icon(Icons.touch_app_outlined, size: 16),
                    label: const Text('模拟路人扫码取图'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSetupCard(
    CameraSessionController cam,
    FilterLibraryController flt,
    GuestDropController gd,
  ) {
    return Card(
      child: _buildSetupCardContent(cam, flt, gd, embedded: false),
    );
  }

  Widget _buildSetupCardContent(
    CameraSessionController cam,
    FilterLibraryController flt,
    GuestDropController gd, {
    required bool embedded,
  }) {
    final filterDesc = flt.activePreset.isIdentity
        ? '原片直出'
        : '${flt.activePreset.name} ${(flt.intensity * 100).round()}%';
    final card = gd.photographerCard;

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!embedded) ...[
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '免加微信 · 扫码送图',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: ShutterDropColors.textPrimary,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: ShutterDropColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: ShutterDropColors.border),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 6,
                        height: 6,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: ShutterDropColors.cyan,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                      SizedBox(width: 6),
                      Text(
                        '无压缩原图',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: ShutterDropColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              '对方用手机扫码即可保存调色原图，链接到期自动失效。',
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: ShutterDropColors.textSecondary,
              ),
            ),
            const SizedBox(height: 16),
          ],

            // 2-way segmented selector (5G zero-config default first, LAN fallback second)
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: ShutterDropColors.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: ShutterDropColors.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _ModeSegmentOption(
                      key: const Key('mode_cloud_relay'),
                      title: '5G 扫码快传',
                      caption: '免连热点 · 推荐',
                      selected: gd.mode == GuestDropMode.cloudRelay,
                      onTap: () => gd.setMode(GuestDropMode.cloudRelay),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: _ModeSegmentOption(
                      key: const Key('mode_lan_hotspot'),
                      title: '离线热点直传',
                      caption: '局域网',
                      selected: gd.mode == GuestDropMode.lanHotspot,
                      onTap: () {
                        gd.setMode(GuestDropMode.lanHotspot);
                        gd.refreshNetworkHealth(
                          isOnCameraWifi: cam.connectionKind ==
                              CameraConnectionKind.wifiPtpIp,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),

            if (gd.mode == GuestDropMode.cloudRelay) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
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
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        gd.cloudRelayUrl.trim().isEmpty
                            ? '内置 5G 临时快传 · 免配服务器 · 扫完即开网页'
                            : '已启用自定义私有 5G 中转服务',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: ShutterDropColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Theme(
                data: Theme.of(context).copyWith(
                  dividerColor: Colors.transparent,
                ),
                child: ExpansionTile(
                  initiallyExpanded: false,
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(top: 6, bottom: 4),
                  visualDensity: VisualDensity.compact,
                  iconColor: ShutterDropColors.textSecondary,
                  collapsedIconColor: ShutterDropColors.textSecondary,
                  title: const Text(
                    '自定义私有中转地址（可选）',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                  children: [
                    TextField(
                      key: const Key('input_cloud_relay_url'),
                      controller: _relayController,
                      onChanged: gd.updateCloudRelayUrl,
                      decoration: const InputDecoration(
                        labelText: '自建 Cloudflare Worker 地址（留空即用内置 5G）',
                        hintText: 'https://drop.yourdomain.workers.dev',
                      ),
                    ),
                  ],
                ),
              ),
            ] else if (gd.localNetworkWarning != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFDF6E9),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: ShutterDropColors.gold.withValues(alpha: 0.30),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 1),
                          child: Icon(
                            Icons.info_outline_rounded,
                            size: 16,
                            color: ShutterDropColors.gold,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            gd.localNetworkWarning!,
                            style: const TextStyle(
                              fontSize: 12,
                              height: 1.45,
                              color: ShutterDropColors.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton(
                          onPressed: () async {
                            await gd.openHotspotSettings();
                          },
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            textStyle: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          child: const Text('打开热点设置'),
                        ),
                        TextButton(
                          onPressed: () => gd.setMode(GuestDropMode.cloudRelay),
                          style: TextButton.styleFrom(
                            foregroundColor: ShutterDropColors.accent,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            textStyle: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          child: const Text('改用 5G 快传'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text(
                  '有效期',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                for (final min in const [5, 10, 15, 30])
                  _PaperCapsule(
                    label: '$min 分钟',
                    selected: gd.ttlMinutes == min,
                    tabularNumbers: true,
                    onTap: () => gd.setTtlMinutes(min),
                  ),
              ],
            ),

            const SizedBox(height: 16),
            // Compact filter & watermark summary opening ModalBottomSheet
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              decoration: BoxDecoration(
                color: ShutterDropColors.canvas,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: ShutterDropColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.tune_rounded,
                        size: 16,
                        color: ShutterDropColors.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '滤镜：$filterDesc · ${gd.watermarkStyle.label}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: ShutterDropColors.textPrimary,
                            fontFeatures: _tabularStyle,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      key: const Key('btn_open_filter_sheet'),
                      onPressed: () => _openFilterAndWatermarkSheet(flt, gd),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        foregroundColor: ShutterDropColors.accent,
                      ),
                      icon: const Icon(Icons.auto_fix_high_outlined, size: 14),
                      label: const Text(
                        '调整滤镜 / 导入预设',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),
            const Divider(height: 1, color: ShutterDropColors.border),
            const SizedBox(height: 4),

            SwitchListTile.adaptive(
              key: const Key('switch_send_original_raw'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text(
                '发送原始 RAW 原片',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: ShutterDropColors.textPrimary,
                ),
              ),
              subtitle: const Text(
                '开启后直传 .NEF / .ARW / .CR3 等原文件（默认自动转高清直出图）',
                style: TextStyle(
                  fontSize: 12,
                  color: ShutterDropColors.textSecondary,
                ),
              ),
              value: gd.sendOriginalRaw,
              onChanged: gd.setSendOriginalRaw,
            ),

            // Subtle photographer card toggle
            SwitchListTile(
              key: const Key('switch_photographer_card'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text(
                '展示摄影师名片',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: ShutterDropColors.textPrimary,
                ),
              ),
              subtitle: const Text(
                '在取图页附上小红书 / IG 等主页（不暴露微信号）',
                style: TextStyle(
                  fontSize: 12,
                  color: ShutterDropColors.textSecondary,
                ),
              ),
              value: card.enabled,
              onChanged: (enabled) =>
                  gd.updatePhotographerCard(card.copyWith(enabled: enabled)),
            ),

            if (card.enabled) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: const ['小红书', 'Instagram', '微博', '抖音']
                    .map((platform) {
                  return _PaperCapsule(
                    label: platform,
                    selected: card.platform == platform,
                    onTap: () => gd.updatePhotographerCard(
                      card.copyWith(platform: platform),
                    ),
                  );
                }).toList(growable: false),
              ),
              const SizedBox(height: 10),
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
                  const SizedBox(width: 10),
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
              const SizedBox(height: 10),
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

            if (!gd.hasActiveSession && gd.statusNote != null) ...[
              const SizedBox(height: 12),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: ShutterDropColors.successSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: ShutterDropColors.success.withValues(alpha: 0.24),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.check_circle_outline_rounded,
                      size: 16,
                      color: ShutterDropColors.success,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        gd.statusNote!,
                        style: const TextStyle(
                          fontSize: 12,
                          height: 1.45,
                          color: ShutterDropColors.success,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            if (gd.lastError != null) ...[
              const SizedBox(height: 12),
              Container(
                key: const Key('card_guest_drop_error'),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: ShutterDropColors.dangerSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: ShutterDropColors.danger.withValues(alpha: 0.24),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 16,
                          color: ShutterDropColors.danger,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            gd.lastError!,
                            style: const TextStyle(
                              fontSize: 12,
                              height: 1.45,
                              color: ShutterDropColors.danger,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (gd.lastFailureReason ==
                        CloudDropFailureReason.noCellularOrInternet) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (cam.isConnected)
                            OutlinedButton.icon(
                              key: const Key('btn_fallback_nearby_share'),
                              onPressed: gd.isBusy ? null : _shareViaSystemNearby,
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                textStyle: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              icon: const Icon(Icons.share_rounded, size: 14),
                              label: const Text('附近互传 / 系统分享'),
                            ),
                          FilledButton.icon(
                            key: const Key('btn_fallback_hotspot'),
                            onPressed: gd.isBusy
                                ? null
                                : gd.disconnectCameraWifiAndSwitchToHotspot,
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 7,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              textStyle: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            icon: const Icon(
                              Icons.wifi_tethering_rounded,
                              size: 14,
                            ),
                            label: const Text('断开相机 Wi-Fi，改开热点扫码'),
                          ),
                        ],
                      ),
                    ] else if (gd.lastFailureReason ==
                            CloudDropFailureReason.tlsOrProxyBlocked &&
                        gd.vpnActiveOnFailure) ...[
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FilledButton.icon(
                          key: const Key('btn_guest_open_vpn_settings'),
                          onPressed: () async {
                            final messenger = ScaffoldMessenger.maybeOf(context);
                            final opened = await gd.openVpnSettings();
                            if (!opened && mounted) {
                              messenger?.showSnackBar(
                                const SnackBar(
                                  content: Text('请在系统设置 → VPN 中绕过或关闭代理后重试'),
                                ),
                              );
                            }
                          },
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            textStyle: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          icon: const Icon(Icons.vpn_key_outlined, size: 14),
                          label: const Text('打开 VPN 设置'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],

            const SizedBox(height: 16),
            if (!cam.isConnected)
              OutlinedButton.icon(
                onPressed: widget.onGoConnect,
                icon: const Icon(Icons.cable_rounded, size: 18),
                label: const Text(
                  AppBuildConfig.enableDemoSim
                      ? '前往连接相机或虚拟实验室选片'
                      : '前往连接相机选片',
                ),
              )
            else ...[
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('btn_create_guest_drop'),
                      onPressed: gd.isBusy ? null : _launchFromAlbum,
                      icon: gd.isBusy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: ShutterDropColors.surface,
                              ),
                            )
                          : const Icon(Icons.qr_code_rounded, size: 18),
                      label: Text(
                        gd.isBusy
                            ? '正在生成取图码…'
                            : '用${cam.selectedIds.isNotEmpty ? "已选 ${cam.selectedIds.length} 张" : cam.pickedCount > 0 ? "精选 ${cam.pickedCount} 张" : "相册前 2 张"}生成取图码',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Tooltip(
                    message: '去相册挑片',
                    child: OutlinedButton(
                      onPressed: widget.onGoGallery,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.all(12),
                        minimumSize: const Size(44, 44),
                      ),
                      child: const Icon(Icons.photo_library_outlined, size: 19),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const Key('btn_guest_native_share'),
                onPressed: gd.isBusy ? null : _shareViaSystemNearby,
                icon: const Icon(Icons.share_rounded, size: 17),
                label: const Text('附近互传 / 系统分享'),
              ),
            ],
        ],
      ),
    );
  }
}

class _ModeSegmentOption extends StatelessWidget {
  const _ModeSegmentOption({
    super.key,
    required this.title,
    required this.caption,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String caption;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? ShutterDropColors.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: selected ? ShutterDropColors.border : Colors.transparent,
          ),
          boxShadow: selected
              ? const [
                  BoxShadow(
                    color: Color(0x0A1E1D1B),
                    blurRadius: 6,
                    offset: Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected
                    ? ShutterDropColors.textPrimary
                    : ShutterDropColors.textSecondary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: selected
                    ? ShutterDropColors.accent
                    : ShutterDropColors.textMuted,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PaperCapsule extends StatelessWidget {
  const _PaperCapsule({
    required this.label,
    required this.selected,
    required this.onTap,
    this.onDelete,
    this.tabularNumbers = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onDelete;
  final bool tabularNumbers;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: EdgeInsets.fromLTRB(
          12,
          6,
          onDelete != null ? 8 : 12,
          6,
        ),
        decoration: BoxDecoration(
          color: selected
              ? ShutterDropColors.accentSoft
              : ShutterDropColors.surfaceElevated,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? ShutterDropColors.accent.withValues(alpha: 0.35)
                : ShutterDropColors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected
                    ? ShutterDropColors.accent
                    : ShutterDropColors.textPrimary,
                fontFeatures:
                    tabularNumbers ? const [FontFeature.tabularFigures()] : null,
              ),
            ),
            if (onDelete != null) ...[
              const SizedBox(width: 4),
              GestureDetector(
                onTap: onDelete,
                child: Icon(
                  Icons.close_rounded,
                  size: 14,
                  color: selected
                      ? ShutterDropColors.accent
                      : ShutterDropColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatText extends StatelessWidget {
  const _StatText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: ShutterDropColors.textSecondary,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    );
  }
}

class _StatDot extends StatelessWidget {
  const _StatDot();

  @override
  Widget build(BuildContext context) {
    return const Text(
      '·',
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: ShutterDropColors.textMuted,
      ),
    );
  }
}
