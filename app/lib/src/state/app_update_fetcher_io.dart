import 'dart:convert';
import 'dart:io';

Future<Map<String, Object?>> fetchGitHubReleaseJson(
  String apiUrl, {
  required String userAgent,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final request = await client.getUrl(Uri.parse(apiUrl)).timeout(timeout);
    request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
    request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    request.headers.set('X-GitHub-Api-Version', '2022-11-28');

    final response = await request.close().timeout(timeout);
    final body = await response.transform(utf8.decoder).join().timeout(timeout);

    if (response.statusCode == HttpStatus.forbidden ||
        response.statusCode == HttpStatus.tooManyRequests) {
      throw const HttpException('GitHub API 请求频率受限，请稍后再试或直接去发布页查看');
    }
    if (response.statusCode == HttpStatus.notFound) {
      throw const HttpException('暂未找到已发布的版本记录');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('服务器返回 HTTP ${response.statusCode}');
    }

    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('更新接口返回格式异常');
    }
    return decoded.cast<String, Object?>();
  } finally {
    client.close(force: true);
  }
}
