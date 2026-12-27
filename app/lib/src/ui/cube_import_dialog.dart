import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../state/filter_library_controller.dart';
import '../theme/shutterdrop_theme.dart';

class CubeImportDialog extends StatefulWidget {
  const CubeImportDialog({
    super.key,
    required this.filterController,
  });

  final FilterLibraryController filterController;

  @override
  State<CubeImportDialog> createState() => _CubeImportDialogState();
}

class _CubeImportDialogState extends State<CubeImportDialog> {
  final _nameController = TextEditingController();
  final _cubeController = TextEditingController();
  bool _isBusy = false;

  @override
  void dispose() {
    _nameController.dispose();
    _cubeController.dispose();
    super.dispose();
  }

  InputDecoration _inputDecoration(
    ShutterDropPalette c, {
    required String labelText,
    required String hintText,
    bool alignLabelWithHint = false,
  }) {
    return InputDecoration(
      labelText: labelText,
      hintText: hintText,
      alignLabelWithHint: alignLabelWithHint,
      filled: true,
      fillColor: c.surfaceElevated,
      labelStyle: TextStyle(
        fontSize: 12,
        color: c.textSecondary,
      ),
      hintStyle: TextStyle(
        fontSize: 12,
        color: c.textMuted,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: c.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: c.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: c.ink, width: 1.4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return AnimatedBuilder(
      animation: widget.filterController,
      builder: (context, _) {
        final err = widget.filterController.lastError;
        return Dialog(
          backgroundColor: c.surface,
          surfaceTintColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 20,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: c.border),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: c.accentSoft,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.palette_outlined,
                        size: 18,
                        color: c.accent,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '导入滤镜预设',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '支持尼康云创 .NP3、Lightroom .xmp 与 Adobe .cube 3D LUT，开启跨品牌校准后可全品牌通用。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.55,
                    color: c.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: const Key('btn_pick_cube_file'),
                    onTap: _isBusy
                        ? null
                        : () async {
                            final nav = Navigator.of(context);
                            setState(() => _isBusy = true);
                            try {
                              final preset = await widget.filterController
                                  .importFilterFromDevice();
                              if (!mounted) return;
                              if (preset != null) {
                                nav.pop(preset.id);
                              }
                            } finally {
                              if (mounted) {
                                setState(() => _isBusy = false);
                              }
                            }
                          },
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: c.surfaceElevated,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.borderStrong),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.folder_open_rounded,
                            size: 18,
                            color: c.textPrimary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '从手机选择 .NP3 / .xmp / .cube 文件',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                          if (_isBusy)
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: c.ink,
                              ),
                            )
                          else
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 18,
                              color: c.textMuted,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '快速载入示例预设',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: c.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                _SamplePresetTile(
                  key: const Key('btn_import_sample_np3'),
                  icon: Icons.wb_sunny_outlined,
                  title: 'Nature by Links',
                  badge: '.NP3',
                  onTap: _isBusy
                      ? null
                      : () async {
                          final nav = Navigator.of(context);
                          setState(() => _isBusy = true);
                          try {
                            final preset = await widget.filterController
                                .importSampleNp3Links();
                            if (preset != null && mounted) {
                              nav.pop(preset.id);
                            }
                          } finally {
                            if (mounted) {
                              setState(() => _isBusy = false);
                            }
                          }
                        },
                ),
                const SizedBox(height: 6),
                _SamplePresetTile(
                  key: const Key('btn_import_sample_xmp'),
                  icon: Icons.face_retouching_natural_outlined,
                  title: 'Canon 日系粉嫩人像',
                  badge: '.XMP',
                  onTap: _isBusy
                      ? null
                      : () async {
                          final nav = Navigator.of(context);
                          setState(() => _isBusy = true);
                          try {
                            final preset = await widget.filterController
                                .importSampleXmpCanonPortrait();
                            if (preset != null && mounted) {
                              nav.pop(preset.id);
                            }
                          } finally {
                            if (mounted) {
                              setState(() => _isBusy = false);
                            }
                          }
                        },
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: _SamplePresetTile(
                        key: const Key('btn_import_sample_tokyo'),
                        title: '东京青橙 3D',
                        badge: '.CUBE',
                        onTap: _isBusy
                            ? null
                            : () async {
                                final nav = Navigator.of(context);
                                setState(() => _isBusy = true);
                                try {
                                  final preset = await widget.filterController
                                      .importSampleCube(warm: false);
                                  if (preset != null && mounted) {
                                    nav.pop(preset.id);
                                  }
                                } finally {
                                  if (mounted) {
                                    setState(() => _isBusy = false);
                                  }
                                }
                              },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _SamplePresetTile(
                        key: const Key('btn_import_sample_warm'),
                        title: '京都暖调 3D',
                        badge: '.CUBE',
                        onTap: _isBusy
                            ? null
                            : () async {
                                final nav = Navigator.of(context);
                                setState(() => _isBusy = true);
                                try {
                                  final preset = await widget.filterController
                                      .importSampleCube(warm: true);
                                  if (preset != null && mounted) {
                                    nav.pop(preset.id);
                                  }
                                } finally {
                                  if (mounted) {
                                    setState(() => _isBusy = false);
                                  }
                                }
                              },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Divider(height: 1, thickness: 1, color: c.border),
                const SizedBox(height: 14),
                Text(
                  '或粘贴 .xmp / .cube 文本内容',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: c.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _nameController,
                  style: TextStyle(
                    fontSize: 13,
                    color: c.textPrimary,
                  ),
                  decoration: _inputDecoration(
                    c,
                    labelText: '滤镜名称（留空则读取文件内名称）',
                    hintText: '例如：Fujifilm 胶片模拟',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('input_cube_text'),
                  controller: _cubeController,
                  maxLines: 4,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontFamily: 'monospace',
                    color: c.textPrimary,
                  ),
                  decoration: _inputDecoration(
                    c,
                    labelText: '.xmp XML 或 .cube LUT 文本',
                    hintText: 'TITLE "My LUT"\nLUT_3D_SIZE 17\n...',
                    alignLabelWithHint: true,
                  ),
                ),
                if (err != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: c.dangerSoft,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: c.danger.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 15,
                          color: c.danger,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            err,
                            style: TextStyle(
                              fontSize: 12,
                              color: c.danger,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('取消'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton(
                        key: const Key('btn_parse_paste_cube'),
                        onPressed: _isBusy
                            ? null
                            : () async {
                                final nav = Navigator.of(context);
                                setState(() => _isBusy = true);
                                try {
                                  final raw = _cubeController.text;
                                  final isXmp = raw.contains('<x:xmpmeta') ||
                                      raw.contains('crs:');
                                  final ColorFilterPreset? preset;
                                  if (isXmp) {
                                    preset = await widget.filterController
                                        .importXmpText(
                                      raw,
                                      customName: _nameController.text,
                                    );
                                  } else {
                                    preset = await widget.filterController
                                        .importCubeText(
                                      raw,
                                      customName: _nameController.text,
                                    );
                                  }
                                  if (preset != null && mounted) {
                                    nav.pop(preset.id);
                                  }
                                } finally {
                                  if (mounted) {
                                    setState(() => _isBusy = false);
                                  }
                                }
                              },
                        child: Text(_isBusy ? '解析中…' : '解析并应用'),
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
}

class _SamplePresetTile extends StatelessWidget {
  const _SamplePresetTile({
    super.key,
    required this.title,
    required this.badge,
    required this.onTap,
    this.icon,
  });

  final String title;
  final String badge;
  final VoidCallback? onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: c.textSecondary),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: c.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: c.surfaceElevated,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: c.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
