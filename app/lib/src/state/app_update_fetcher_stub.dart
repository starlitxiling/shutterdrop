Future<Map<String, Object?>> fetchGitHubReleaseJson(
  String apiUrl, {
  required String userAgent,
  Duration timeout = const Duration(seconds: 10),
}) async {
  throw UnsupportedError('Web 预览环境请直接打开 GitHub Releases 下载 Android 安装包');
}
