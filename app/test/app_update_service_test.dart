import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/src/state/app_update_service.dart';

void main() {
  test('AppUpdateService compares semantic versions accurately', () {
    expect(AppUpdateService.compareVersions('v0.2.1', '0.2.0+1'), greaterThan(0));
    expect(AppUpdateService.compareVersions('v0.2.1', '0.2.1+2'), 0);
    expect(AppUpdateService.compareVersions('0.2.0', '0.2.1'), lessThan(0));
    expect(AppUpdateService.compareVersions('v0.3.0', '0.2.9'), greaterThan(0));
    expect(AppUpdateService.compareVersions('v1.0.0', '0.9.9'), greaterThan(0));
    expect(
      AppUpdateService.compareVersions('v0.2.1', '0.2.1-rc1'),
      greaterThan(0),
    );
  });

  test('AppUpdateService selects arm64 production APK over demo APK', () async {
    final service = AppUpdateService(
      versionLoader: () async => '0.2.0',
      fetcher: (url, {required userAgent, timeout = const Duration(seconds: 10)}) async => {
        'tag_name': 'v0.2.1',
        'name': 'ShutterDrop v0.2.1',
        'html_url': 'https://github.com/starlitxiling/shutterdrop/releases/tag/v0.2.1',
        'body': '新增应用内检查更新功能',
        'assets': [
          {
            'name': 'ShutterDrop-v0.2.1-demo-arm64.apk',
            'size': 9400000,
            'browser_download_url':
                'https://github.com/starlitxiling/shutterdrop/releases/download/v0.2.1/ShutterDrop-v0.2.1-demo-arm64.apk',
          },
          {
            'name': 'ShutterDrop-v0.2.1-arm64.apk',
            'size': 9350000,
            'browser_download_url':
                'https://github.com/starlitxiling/shutterdrop/releases/download/v0.2.1/ShutterDrop-v0.2.1-arm64.apk',
          },
        ],
      },
    );

    final info = await service.checkForUpdate(preferDemoApk: false);
    expect(info.hasUpdate, isTrue);
    expect(info.currentVersion, '0.2.0');
    expect(info.latestVersion, '0.2.1');
    expect(info.assetName, 'ShutterDrop-v0.2.1-arm64.apk');
    expect(
      info.downloadUrl,
      'https://github.com/starlitxiling/shutterdrop/releases/download/v0.2.1/ShutterDrop-v0.2.1-arm64.apk',
    );
    expect(info.assetSizeBytes, 9350000);
  });

  test('AppUpdateService reports up-to-date when versions match', () async {
    final service = AppUpdateService(
      versionLoader: () async => '0.2.1',
      fetcher: (url, {required userAgent, timeout = const Duration(seconds: 10)}) async => {
        'tag_name': 'v0.2.1',
        'html_url': 'https://github.com/starlitxiling/shutterdrop/releases/tag/v0.2.1',
        'body': '',
        'assets': const [],
      },
    );

    final info = await service.checkForUpdate();
    expect(info.hasUpdate, isFalse);
    expect(info.downloadUrl, info.releasePageUrl);
  });
}
