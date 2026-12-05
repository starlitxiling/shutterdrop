import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camera_core/camera_core.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import 'guest_drop_types.dart';

const String _builtInTmpfilesUploadUrl = 'https://tmpfiles.org/api/v1/upload';
const String _shutterDropUserAgent = 'ShutterDrop/0.2.2';
const String _noInternetErrorMessage =
    '当前网络无法访问公网，如仍连着相机 Wi-Fi 请先切回 5G/蜂窝网络后重试';

bool _isPrivateOrLocalHost(String host) {
  final h = host.trim().toLowerCase();
  if (h.isEmpty || h == 'localhost' || h == '::1' || h.endsWith('.local')) {
    return true;
  }
  if (h.startsWith('127.') || h.startsWith('10.') || h.startsWith('192.168.')) {
    return true;
  }
  if (h.startsWith('172.')) {
    final parts = h.split('.');
    final second = parts.length >= 2 ? int.tryParse(parts[1]) : null;
    if (second != null && second >= 16 && second <= 31) return true;
  }
  return false;
}

Future<HttpClient> _createPublicHttpClient(Duration connectionTimeout) async {
  final client = HttpClient()..connectionTimeout = connectionTimeout;
  String? systemProxy;
  try {
    systemProxy = await ShutterDropNative.instance.getSystemHttpProxy();
  } catch (_) {
    systemProxy = null;
  }
  final normalizedProxy = systemProxy?.trim();
  if (normalizedProxy != null &&
      normalizedProxy.isNotEmpty &&
      normalizedProxy.contains(':')) {
    client.findProxy = (uri) {
      if (_isPrivateOrLocalHost(uri.host)) {
        return 'DIRECT';
      }
      return 'PROXY $normalizedProxy; DIRECT';
    };
  }
  return client;
}

Future<CloudDropUploadResult> uploadGuestDropToRelay({
  required String relayBaseUrl,
  required List<GuestDropPhoto> photos,
  required PhotographerCard photographerCard,
  required int ttlMinutes,
}) async {
  if (photos.isEmpty) {
    throw const CloudDropUploadException('请先选择至少 1 张照片');
  }

  final normalized = relayBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (normalized.isEmpty) {
    return _uploadViaBuiltInTmpfiles(photos);
  }

  final uri = Uri.tryParse('$normalized/api/drops');
  if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
    throw const FormatException('请先填写有效的 5G 云快传中转服务器地址（http/https）');
  }

  final client = await _createPublicHttpClient(const Duration(seconds: 12));
  try {
    final req = await client.postUrl(uri);
    req.headers.set(HttpHeaders.userAgentHeader, _shutterDropUserAgent);
    req.headers.contentType = ContentType.json;
    req.write(
      jsonEncode(<String, Object?>{
        'ttlSeconds': ttlMinutes * 60,
        'photographerCard': photographerCard.toJson(),
        'photos': photos
            .map(
              (p) => <String, Object?>{
                'id': p.id,
                'filename': p.filename,
                'mimeType': p.mimeType,
                'cameraModel': p.cameraModel,
                'exposureSummary': p.exposureSummary,
                'filterName': p.filterName,
                'dataBase64': base64Encode(p.bytes),
              },
            )
            .toList(growable: false),
      }),
    );

    final res = await req.close().timeout(const Duration(seconds: 45));
    final body = await utf8.decodeStream(res).timeout(const Duration(seconds: 15));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw HttpException('中转服务器返回 HTTP ${res.statusCode}: $body');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('中转服务器响应格式异常');
    }
    final token = (decoded['token'] ?? '').toString();
    final shareUrl =
        (decoded['shareUrl'] ?? '$normalized/drop/$token').toString();
    final expiresIso = decoded['expiresAt']?.toString();
    final expiresAt = expiresIso != null
        ? (DateTime.tryParse(expiresIso) ??
            DateTime.now().add(Duration(minutes: ttlMinutes)))
        : DateTime.now().add(Duration(minutes: ttlMinutes));

    return CloudDropUploadResult(
      token: token,
      shareUrl: shareUrl,
      expiresAt: expiresAt,
      providerLabel: '自定义 5G 中转服务',
    );
  } on SocketException {
    throw const CloudDropUploadException(_noInternetErrorMessage);
  } on HandshakeException {
    throw const CloudDropUploadException(_noInternetErrorMessage);
  } on TimeoutException {
    throw const CloudDropUploadException(_noInternetErrorMessage);
  } finally {
    client.close();
  }
}

Future<CloudDropUploadResult> _uploadViaBuiltInTmpfiles(
  List<GuestDropPhoto> photos,
) async {
  final uploadUri = Uri.parse(_builtInTmpfilesUploadUrl);
  final client = await _createPublicHttpClient(const Duration(seconds: 15));
  final photoLinks = <GuestDropShareLink>[];

  try {
    for (var i = 0; i < photos.length; i++) {
      final photo = photos[i];
      final safeFilename = _sanitizeMultipartFilename(photo.filename, i);
      final mimeType =
          photo.mimeType.trim().isEmpty ? 'image/jpeg' : photo.mimeType.trim();
      final boundary =
          '----ShutterDropBoundary${DateTime.now().microsecondsSinceEpoch}_$i';
      final headerBytes = utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; filename="$safeFilename"\r\n'
        'Content-Type: $mimeType\r\n'
        '\r\n',
      );
      final footerBytes = utf8.encode('\r\n--$boundary--\r\n');

      final req = await client.postUrl(uploadUri);
      req.headers.set(HttpHeaders.userAgentHeader, _shutterDropUserAgent);
      req.headers.set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$boundary',
      );
      req.headers.contentLength =
          headerBytes.length + photo.bytes.length + footerBytes.length;

      req.add(headerBytes);
      req.add(photo.bytes);
      req.add(footerBytes);

      final res = await req.close().timeout(const Duration(seconds: 45));
      final body =
          await utf8.decodeStream(res).timeout(const Duration(seconds: 15));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw CloudDropUploadException(
          '5G 临时快传上传失败（HTTP ${res.statusCode}），请稍后重试',
        );
      }

      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const CloudDropUploadException('5G 临时快传返回格式异常');
      }
      final data = decoded['data'];
      final rawUrl =
          (data is Map ? data['url'] : null)?.toString().trim() ?? '';
      if (rawUrl.isEmpty) {
        throw const CloudDropUploadException('5G 临时快传未返回有效取图链接');
      }

      final normalizedUrl = rawUrl.startsWith('http://')
          ? 'https://${rawUrl.substring('http://'.length)}'
          : rawUrl;
      final parsedUrl = Uri.tryParse(normalizedUrl);
      if (parsedUrl == null ||
          (!parsedUrl.isScheme('https') && !parsedUrl.isScheme('http'))) {
        throw const CloudDropUploadException('5G 临时快传返回了无效的取图链接');
      }

      photoLinks.add(
        GuestDropShareLink(
          filename: photo.filename,
          url: normalizedUrl,
        ),
      );
    }

    final firstUri = Uri.parse(photoLinks.first.url);
    final token = firstUri.pathSegments.isNotEmpty
        ? firstUri.pathSegments.first
        : 'tmp_${DateTime.now().millisecondsSinceEpoch % 100000}';

    return CloudDropUploadResult(
      token: token,
      shareUrl: photoLinks.first.url,
      expiresAt: DateTime.now().add(const Duration(minutes: 60)),
      photoLinks: List<GuestDropShareLink>.unmodifiable(photoLinks),
      providerLabel: '内置 5G 临时快传 (60分钟自动销毁)',
    );
  } on SocketException {
    throw const CloudDropUploadException(_noInternetErrorMessage);
  } on HandshakeException {
    throw const CloudDropUploadException(_noInternetErrorMessage);
  } on TimeoutException {
    throw const CloudDropUploadException(_noInternetErrorMessage);
  } on FormatException {
    throw const CloudDropUploadException('5G 临时快传响应解析失败，请稍后重试');
  } finally {
    client.close();
  }
}

String _sanitizeMultipartFilename(String filename, int index) {
  final cleaned = filename
      .replaceAll(RegExp(r'[\r\n"\\/]'), '_')
      .trim();
  if (cleaned.isEmpty) {
    return 'photo_${index + 1}.jpg';
  }
  return cleaned;
}

Future<void> deleteGuestDropFromRelay({
  required String relayBaseUrl,
  required String token,
}) async {
  final normalized = relayBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (normalized.isEmpty || token.isEmpty) return;
  final uri = Uri.tryParse('$normalized/api/drops/$token');
  if (uri == null) return;

  final client = await _createPublicHttpClient(const Duration(seconds: 6));
  try {
    final req = await client.deleteUrl(uri);
    final res = await req.close().timeout(const Duration(seconds: 6));
    await res.drain<void>();
  } on Object {
    // Best-effort remote cleanup; local session state is already cleared.
  } finally {
    client.close();
  }
}
