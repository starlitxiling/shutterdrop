import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../config/app_build_config.dart';
import '../state/app_update_service.dart';
import '../theme/shutterdrop_theme.dart';

class AppUpdateSheet extends StatefulWidget {
  const AppUpdateSheet({
    super.key,
    this.updateService,
    this.openUrlHandler,
  });

  final AppUpdateService? updateService;
  final Future<bool> Function(String url)? openUrlHandler;

  @override
  State<AppUpdateSheet> createState() => _AppUpdateSheetState();
}

class _AppUpdateSheetState extends State<AppUpdateSheet> {
  late final AppUpdateService _service;
  bool _loading = true;
  String _currentVersion = AppBuildConfig.appVersion;
  AppUpdateInfo? _info;
  String? _error;
  String? _actionFeedback;

  @override
  void initState() {
    super.initState();
    _service = widget.updateService ?? AppUpdateService();
    _runCheck();
  }

  Future<void> _runCheck() async {
    setState(() {
      _loading = true;
      _error = null;
      _actionFeedback = null;
    });

    final current = await _service.resolveCurrentVersion();
    if (!mounted) return;
    setState(() => _currentVersion = current);

    try {
      final info = await _service.checkForUpdate(preferDemoApk: false);
      if (!mounted) return;
      setState(() {
        _info = info;
        _currentVersion = info.currentVersion;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = AppUpdateService.formatFriendlyError(e);
        _loading = false;
      });
    }
  }

  Future<void> _openInBrowser(String url) async {
    final opener =
        widget.openUrlHandler ?? ShutterDropNative.instance.openExternalUrl;
    final ok = await opener(url);
    if (!mounted) return;
    if (ok) {
      setState(() => _actionFeedback = '已在浏览器中打开下载链接');
    } else {
      await Clipboard.setData(ClipboardData(text: url));
      if (!mounted) return;
      setState(() => _actionFeedback = '未能自动拉起浏览器，已复制下载链接到剪贴板');
    }
  }

  String _formatSize(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    final mib = bytes / (1024 * 1024);
    return '${mib.toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: ShutterDropColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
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
              const SizedBox(height: 14),
              Row(
                children: [
                  const Text(
                    '检查版本更新',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: ShutterDropColors.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: ShutterDropColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'v$_currentVersion',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: ShutterDropColors.textSecondary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_loading)
                _buildLoadingState()
              else if (_error != null)
                _buildErrorState(_error!)
              else if (_info != null && _info!.hasUpdate)
                _buildUpdateAvailableState(_info!)
              else
                _buildUpToDateState(_info),
              if (_actionFeedback != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: ShutterDropColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _actionFeedback!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: ShutterDropColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLoadingState() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      decoration: BoxDecoration(
        color: ShutterDropColors.canvas,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ShutterDropColors.border),
      ),
      child: const Row(
        children: [
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: ShutterDropColors.ink,
            ),
          ),
          SizedBox(width: 12),
          Expanded(
            child: Text(
              '正在检查 GitHub 最新版本…',
              style: TextStyle(
                fontSize: 14,
                color: ShutterDropColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUpdateAvailableState(AppUpdateInfo info) {
    final sizeLabel = _formatSize(info.assetSizeBytes);
    final notesPreview = info.releaseNotes.length > 360
        ? '${info.releaseNotes.substring(0, 360)}…'
        : info.releaseNotes;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: ShutterDropColors.canvas,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: ShutterDropColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                      color: ShutterDropColors.accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '发现新版本 v${info.latestVersion}',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: ShutterDropColors.textPrimary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  if (sizeLabel.isNotEmpty)
                    Text(
                      sizeLabel,
                      style: const TextStyle(
                        fontSize: 12,
                        color: ShutterDropColors.textSecondary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '当前版本 v${info.currentVersion} → 最新版本 v${info.latestVersion}',
                style: const TextStyle(
                  fontSize: 12,
                  color: ShutterDropColors.textSecondary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              if (notesPreview.isNotEmpty) ...[
                const Divider(height: 18),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 160),
                  child: SingleChildScrollView(
                    child: Text(
                      notesPreview,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.55,
                        color: ShutterDropColors.textPrimary,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        FilledButton.icon(
          key: const Key('btn_open_update_download'),
          onPressed: () => _openInBrowser(info.downloadUrl),
          icon: const Icon(Icons.open_in_browser_rounded, size: 18),
          label: const Text('浏览器下载安装包'),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                key: const Key('btn_open_release_page'),
                onPressed: () => _openInBrowser(info.releasePageUrl),
                child: const Text('查看发布页'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextButton(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: info.downloadUrl));
                  if (!mounted) return;
                  setState(() => _actionFeedback = '已复制安装包下载链接');
                },
                child: const Text('复制下载链接'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildUpToDateState(AppUpdateInfo? info) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: ShutterDropColors.successSoft,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: ShutterDropColors.success.withValues(alpha: 0.2),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: const BoxDecoration(
                  color: ShutterDropColors.success,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '当前已是最新版本（v$_currentVersion）',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: ShutterDropColors.textPrimary,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        FilledButton(
          key: const Key('btn_recheck_update'),
          onPressed: _runCheck,
          child: const Text('重新检查'),
        ),
        const SizedBox(height: 6),
        TextButton(
          onPressed: () =>
              _openInBrowser(info?.releasePageUrl ?? AppBuildConfig.releasesPageUrl),
          child: const Text('在浏览器打开 GitHub 发布页'),
        ),
      ],
    );
  }

  Widget _buildErrorState(String message) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: ShutterDropColors.dangerSoft,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: ShutterDropColors.danger.withValues(alpha: 0.22),
            ),
          ),
          child: Text(
            message,
            style: const TextStyle(
              fontSize: 13,
              height: 1.5,
              color: ShutterDropColors.danger,
            ),
          ),
        ),
        const SizedBox(height: 14),
        FilledButton(
          key: const Key('btn_retry_update_check'),
          onPressed: _runCheck,
          child: const Text('重试检查'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('btn_fallback_release_browser'),
          onPressed: () => _openInBrowser(AppBuildConfig.releasesPageUrl),
          icon: const Icon(Icons.open_in_browser_rounded, size: 17),
          label: const Text('浏览器打开发布页'),
        ),
      ],
    );
  }
}
