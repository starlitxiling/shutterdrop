import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../config/app_build_config.dart';
import 'app_update_fetcher_stub.dart'
    if (dart.library.io) 'app_update_fetcher_io.dart';

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.hasUpdate,
    required this.downloadUrl,
    required this.releasePageUrl,
    required this.releaseTitle,
    required this.releaseNotes,
    this.assetName,
    this.assetSizeBytes,
  });

  final String currentVersion;
  final String latestVersion;
  final bool hasUpdate;
  final String downloadUrl;
  final String releasePageUrl;
  final String releaseTitle;
  final String releaseNotes;
  final String? assetName;
  final int? assetSizeBytes;
}

typedef ReleaseJsonFetcher = Future<Map<String, Object?>> Function(
  String apiUrl, {
  required String userAgent,
  Duration timeout,
});

typedef AppVersionLoader = Future<String?> Function();

class AppUpdateService {
  AppUpdateService({
    ReleaseJsonFetcher? fetcher,
    AppVersionLoader? versionLoader,
    String? fallbackVersion,
  })  : _fetcher = fetcher ?? fetchGitHubReleaseJson,
        _versionLoader =
            versionLoader ?? ShutterDropNative.instance.getAppVersion,
        _fallbackVersion = fallbackVersion ?? AppBuildConfig.appVersion;

  final ReleaseJsonFetcher _fetcher;
  final AppVersionLoader _versionLoader;
  final String _fallbackVersion;

  Future<String> resolveCurrentVersion() async {
    try {
      final nativeVersion = await _versionLoader();
      if (nativeVersion != null && nativeVersion.trim().isNotEmpty) {
        return normalizeVersion(nativeVersion);
      }
    } catch (_) {}
    return normalizeVersion(_fallbackVersion);
  }

  Future<AppUpdateInfo> checkForUpdate({
    bool preferDemoApk = false,
  }) async {
    final currentVersion = await resolveCurrentVersion();
    final json = await _fetcher(
      AppBuildConfig.latestReleaseApiUrl,
      userAgent: 'ShutterDrop/$currentVersion',
      timeout: const Duration(seconds: 10),
    );
    return parseLatestRelease(
      json,
      currentVersion: currentVersion,
      preferDemoApk: preferDemoApk,
    );
  }

  static AppUpdateInfo parseLatestRelease(
    Map<String, Object?> json, {
    required String currentVersion,
    bool preferDemoApk = false,
  }) {
    final tagName = (json['tag_name'] as String?)?.trim() ?? '';
    final latestVersion = normalizeVersion(tagName);
    if (latestVersion.isEmpty) {
      throw const FormatException('最新 Release 缺少版本号 tag_name');
    }

    final releasePageUrl = (json['html_url'] as String?)?.trim().isNotEmpty ==
            true
        ? (json['html_url'] as String).trim()
        : AppBuildConfig.releasesPageUrl;
    final releaseTitle = (json['name'] as String?)?.trim().isNotEmpty == true
        ? (json['name'] as String).trim()
        : 'ShutterDrop v$latestVersion';
    final releaseNotes = (json['body'] as String?)?.trim() ?? '';

    final selectedAsset = _pickBestApkAsset(
      json['assets'],
      preferDemoApk: preferDemoApk,
    );
    final downloadUrl =
        (selectedAsset?['browser_download_url'] as String?)?.trim().isNotEmpty ==
                true
            ? (selectedAsset!['browser_download_url'] as String).trim()
            : releasePageUrl;
    final assetName = (selectedAsset?['name'] as String?)?.trim();
    final assetSizeBytes = (selectedAsset?['size'] as num?)?.toInt();

    return AppUpdateInfo(
      currentVersion: normalizeVersion(currentVersion),
      latestVersion: latestVersion,
      hasUpdate: compareVersions(latestVersion, currentVersion) > 0,
      downloadUrl: downloadUrl,
      releasePageUrl: releasePageUrl,
      releaseTitle: releaseTitle,
      releaseNotes: releaseNotes,
      assetName: assetName,
      assetSizeBytes: assetSizeBytes,
    );
  }

  static Map<String, Object?>? _pickBestApkAsset(
    Object? rawAssets, {
    required bool preferDemoApk,
  }) {
    if (rawAssets is! List) return null;
    final apkAssets = <Map<String, Object?>>[];
    for (final item in rawAssets) {
      if (item is! Map) continue;
      final map = item.cast<String, Object?>();
      final name = (map['name'] as String?)?.toLowerCase() ?? '';
      final url = (map['browser_download_url'] as String?)?.trim() ?? '';
      if (name.endsWith('.apk') &&
          (url.startsWith('https://') || url.startsWith('http://'))) {
        apkAssets.add(map);
      }
    }
    if (apkAssets.isEmpty) return null;

    int score(Map<String, Object?> asset) {
      final name = (asset['name'] as String?)?.toLowerCase() ?? '';
      var s = 0;
      if (name.contains('arm64')) s += 4;
      final isDemo = name.contains('demo') || name.contains('debug');
      if (preferDemoApk) {
        if (isDemo) s += 2;
      } else {
        if (!isDemo) s += 3;
      }
      return s;
    }

    apkAssets.sort((a, b) => score(b).compareTo(score(a)));
    return apkAssets.first;
  }

  static String normalizeVersion(String raw) {
    var cleaned = raw.trim();
    if (cleaned.startsWith('v') || cleaned.startsWith('V')) {
      cleaned = cleaned.substring(1);
    }
    final plusIndex = cleaned.indexOf('+');
    if (plusIndex >= 0) {
      cleaned = cleaned.substring(0, plusIndex);
    }
    return cleaned.trim();
  }

  /// Returns > 0 when [latest] is newer than [current], 0 if equal, < 0 if older.
  static int compareVersions(String latest, String current) {
    final a = _parseSemver(normalizeVersion(latest));
    final b = _parseSemver(normalizeVersion(current));
    for (var i = 0; i < 3; i++) {
      if (a.parts[i] != b.parts[i]) {
        return a.parts[i].compareTo(b.parts[i]);
      }
    }
    if (a.isPreRelease != b.isPreRelease) {
      return a.isPreRelease ? -1 : 1;
    }
    return a.preRelease.compareTo(b.preRelease);
  }

  static ({List<int> parts, bool isPreRelease, String preRelease}) _parseSemver(
    String v,
  ) {
    final dashIndex = v.indexOf('-');
    final core = dashIndex >= 0 ? v.substring(0, dashIndex) : v;
    final pre = dashIndex >= 0 ? v.substring(dashIndex + 1) : '';
    final segments = core.split('.');
    final parts = List<int>.generate(3, (i) {
      if (i >= segments.length) return 0;
      return int.tryParse(segments[i]) ?? 0;
    });
    return (parts: parts, isPreRelease: dashIndex >= 0, preRelease: pre);
  }

  static String formatFriendlyError(Object error) {
    final raw = error.toString();
    if (raw.contains('SocketException') ||
        raw.contains('Failed host lookup') ||
        raw.contains('TimeoutException') ||
        raw.contains('HandshakeException')) {
      return '无法连接 GitHub 检查更新，请先确认手机已连外网（若正连接相机无外网热点请先断开）。';
    }
    if (raw.contains('UnsupportedError')) {
      return '当前环境不支持直接拉取接口，可点击下方按钮在浏览器打开发布页。';
    }
    return raw
        .replaceFirst('HttpException: ', '')
        .replaceFirst('FormatException: ', '');
  }
}
