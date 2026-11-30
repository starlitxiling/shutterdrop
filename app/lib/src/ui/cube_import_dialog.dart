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

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.filterController,
      builder: (context, _) {
        final err = widget.filterController.lastError;
        return Dialog(
          backgroundColor: ShutterDropColors.surface,
          insetPadding: const EdgeInsets.all(16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.palette_outlined, color: ShutterDropColors.accent),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '导入多品牌滤镜（.NP3 / .xmp / .cube）',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  '支持尼康云创 .NP3、Lightroom/ACR .xmp 预设及 Adobe .cube 3D LUT；开启跨品牌底色校准后，五大品牌相机可自由互用滤镜。',
                  style: TextStyle(
                    fontSize: 12,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),

                FilledButton.icon(
                  key: const Key('btn_pick_cube_file'),
                  onPressed: _isBusy
                      ? null
                      : () async {
                          final nav = Navigator.of(context);
                          setState(() => _isBusy = true);
                          final preset =
                              await widget.filterController.importFilterFromDevice();
                          if (!mounted) return;
                          setState(() => _isBusy = false);
                          if (preset != null) {
                            nav.pop(preset.id);
                          }
                        },
                  icon: const Icon(Icons.folder_open),
                  label: const Text('从手机选择 .NP3 / .xmp / .cube 文件'),
                ),

                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const Key('btn_import_sample_np3'),
                  onPressed: () async {
                    final nav = Navigator.of(context);
                    final preset =
                        await widget.filterController.importSampleNp3Links();
                    if (preset != null && mounted) {
                      nav.pop(preset.id);
                    }
                  },
                  icon: const Icon(Icons.wb_sunny_outlined, size: 17),
                  label: const Text('载入示例 .NP3: Nature by Links（尼康云创）'),
                ),

                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const Key('btn_import_sample_xmp'),
                  onPressed: () async {
                    final nav = Navigator.of(context);
                    final preset = await widget.filterController
                        .importSampleXmpCanonPortrait();
                    if (preset != null && mounted) {
                      nav.pop(preset.id);
                    }
                  },
                  icon: const Icon(Icons.face_retouching_natural, size: 17),
                  label: const Text('载入示例 .xmp: Canon 日系粉嫩人像'),
                ),

                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const Key('btn_import_sample_tokyo'),
                        onPressed: () async {
                          final nav = Navigator.of(context);
                          final preset = await widget.filterController
                              .importSampleCube(warm: false);
                          if (preset != null && mounted) {
                            nav.pop(preset.id);
                          }
                        },
                        child: const Text('载入示例: 东京青橙 3D'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        key: const Key('btn_import_sample_warm'),
                        onPressed: () async {
                          final nav = Navigator.of(context);
                          final preset = await widget.filterController
                              .importSampleCube(warm: true);
                          if (preset != null && mounted) {
                            nav.pop(preset.id);
                          }
                        },
                        child: const Text('载入示例: 京都暖调 3D'),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 14),
                const Divider(color: ShutterDropColors.border),
                const SizedBox(height: 10),
                const Text(
                  '或直接粘贴 .xmp / .cube 文件内容（自动识别格式）',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: ShutterDropColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: '滤镜名称（留空则读取文件内名称）',
                    hintText: '例如：Fujifilm 胶片模拟',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('input_cube_text'),
                  controller: _cubeController,
                  maxLines: 5,
                  style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
                  decoration: const InputDecoration(
                    labelText: '.xmp XML 或 .cube LUT 文本',
                    hintText: 'TITLE "My LUT"\nLUT_3D_SIZE 17\n...',
                    alignLabelWithHint: true,
                  ),
                ),

                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    err,
                    style: const TextStyle(
                      fontSize: 12,
                      color: ShutterDropColors.danger,
                    ),
                  ),
                ],

                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  key: const Key('btn_parse_paste_cube'),
                  onPressed: () async {
                    final nav = Navigator.of(context);
                    final raw = _cubeController.text;
                    final isXmp = raw.contains('<x:xmpmeta') || raw.contains('crs:');
                    final ColorFilterPreset? preset;
                    if (isXmp) {
                      preset = await widget.filterController.importXmpText(
                        raw,
                        customName: _nameController.text,
                      );
                    } else {
                      preset = await widget.filterController.importCubeText(
                        raw,
                        customName: _nameController.text,
                      );
                    }
                    if (preset != null && mounted) {
                      nav.pop(preset.id);
                    }
                  },
                  icon: const Icon(Icons.check),
                  label: const Text('解析并应用自定义滤镜'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
