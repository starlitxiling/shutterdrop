import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import 'guest_drop_types.dart';

const String _builtInTmpfilesUploadUrl = 'https://tmpfiles.org/api/v1/upload';
const String _builtInLitterboxUploadUrl =
    'https://litterbox.catbox.moe/resources/internals/api.php';
const String _shutterDropUserAgent = 'ShutterDrop/0.2.3';

const String _noInternetErrorMessage =
    '当前无可用蜂窝网络或公网连接；若您使用无 SIM 卡平板/手机且正连着相机 Wi-Fi，请改用「附近互传 / 系统分享」或「断开相机 Wi-Fi，改开热点扫码」';
const String _tlsOrProxyBlockedMessage =
    'HTTPS 安全握手被代理或 VPN 证书拦截，请检查或绕过 VPN / 代理后重试';
const String _timeoutErrorMessage =
    '5G 上传超时，当前移动网络较慢或照片体积较大，请重试或改用热点直传';

enum BuiltInCloudProviderKind {
  tmpfiles,
  litterbox,
}

class BuiltInCloudProvider {
  const BuiltInCloudProvider({
    required this.name,
    required this.uploadUrl,
    required this.kind,
    this.providerLabel = '内置 5G 临时快传 (60分钟自动销毁)',
    this.ttlMinutes = 60,
  });

  final String name;
  final String uploadUrl;
  final BuiltInCloudProviderKind kind;
  final String providerLabel;
  final int ttlMinutes;
}

const List<BuiltInCloudProvider> defaultBuiltInCloudProviders =
    <BuiltInCloudProvider>[
  BuiltInCloudProvider(
    name: 'tmpfiles',
    uploadUrl: _builtInTmpfilesUploadUrl,
    kind: BuiltInCloudProviderKind.tmpfiles,
    providerLabel: '内置 5G 临时快传 (60分钟自动销毁)',
    ttlMinutes: 60,
  ),
  BuiltInCloudProvider(
    name: 'litterbox',
    uploadUrl: _builtInLitterboxUploadUrl,
    kind: BuiltInCloudProviderKind.litterbox,
    providerLabel: '备用 5G 临时快传 (60分钟自动销毁)',
    ttlMinutes: 60,
  ),
];

Duration computeCloudDropUploadTimeout(int totalBytes) {
  final estimatedSeconds = (totalBytes / (200 * 1024)).ceil();
  final seconds = estimatedSeconds < 45 ? 45 : estimatedSeconds;
  return Duration(seconds: seconds);
}

CloudDropUploadException classifyCloudDropError(Object error) {
  if (error is CloudDropUploadException) return error;
  if (error is HandshakeException || error is TlsException) {
    return const CloudDropUploadException(
      _tlsOrProxyBlockedMessage,
      reason: CloudDropFailureReason.tlsOrProxyBlocked,
    );
  }
  if (error is TimeoutException) {
    return const CloudDropUploadException(
      _timeoutErrorMessage,
      reason: CloudDropFailureReason.timeout,
    );
  }
  if (error is SocketException) {
    return const CloudDropUploadException(
      _noInternetErrorMessage,
      reason: CloudDropFailureReason.noCellularOrInternet,
    );
  }
  if (error is HttpException) {
    return CloudDropUploadException(
      error.message,
      reason: CloudDropFailureReason.serverRejected,
    );
  }
  if (error is FormatException) {
    return CloudDropUploadException(
      error.message.isNotEmpty ? error.message : '服务器响应解析失败，请稍后重试',
      reason: CloudDropFailureReason.serverRejected,
    );
  }
  return CloudDropUploadException(
    '5G 上传失败：$error',
    reason: CloudDropFailureReason.unknown,
  );
}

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

Future<String?> _resolveNormalizedSystemProxy(
  Future<String?> Function()? proxyLoader,
) async {
  try {
    final raw = await (proxyLoader?.call() ??
        ShutterDropNative.instance.getSystemHttpProxy());
    final trimmed = raw?.trim();
    if (trimmed != null && trimmed.isNotEmpty && trimmed.contains(':')) {
      return trimmed;
    }
  } catch (_) {}
  return null;
}

HttpClient _createHttpClient({
  required Duration connectionTimeout,
  String? proxyAddress,
}) {
  final client = HttpClient()..connectionTimeout = connectionTimeout;
  if (proxyAddress != null && proxyAddress.isNotEmpty) {
    client.findProxy = (uri) {
      if (_isPrivateOrLocalHost(uri.host)) {
        return 'DIRECT';
      }
      return 'PROXY $proxyAddress; DIRECT';
    };
  } else {
    client.findProxy = (_) => 'DIRECT';
  }
  return client;
}

Future<T> _runWithProxyHandshakeFallback<T>({
  required Duration connectionTimeout,
  required Future<T> Function(HttpClient client) action,
  Future<String?> Function()? proxyLoader,
}) async {
  final proxyAddress = await _resolveNormalizedSystemProxy(proxyLoader);
  final hasProxy = proxyAddress != null && proxyAddress.isNotEmpty;

  Future<T> runOnce({required bool useProxy}) async {
    final client = _createHttpClient(
      connectionTimeout: connectionTimeout,
      proxyAddress: useProxy ? proxyAddress : null,
    );
    var completedCleanly = false;
    try {
      final result = await action(client);
      completedCleanly = true;
      return result;
    } finally {
      client.close(force: !completedCleanly);
    }
  }

  try {
    return await runOnce(useProxy: hasProxy);
  } on HandshakeException {
    if (hasProxy) {
      return await runOnce(useProxy: false);
    }
    rethrow;
  }
}

Future<void> _writeStreamedRelayJson(
  HttpClientRequest req, {
  required int ttlMinutes,
  required PhotographerCard photographerCard,
  required List<GuestDropPhoto> photos,
}) async {
  final headerMeta = jsonEncode(<String, Object?>{
    'ttlSeconds': ttlMinutes * 60,
    'photographerCard': photographerCard.toJson(),
  });
  // Trim trailing '}' so we can stream the 'photos' array without allocating
  // one giant base64+JSON string for multi-megabyte RAW files.
  final prefix = '${headerMeta.substring(0, headerMeta.length - 1)},"photos":[';
  req.add(utf8.encode(prefix));

  // 192 KiB (divisible by 3) -> exact 256 KiB Base64 chunks with zero padding
  // until the final slice.
  const int rawChunkBytes = 192 * 1024;
  for (var i = 0; i < photos.length; i++) {
    final p = photos[i];
    if (i > 0) {
      req.add(const <int>[0x2C]); // ','
    }
    final itemHeader = jsonEncode(<String, Object?>{
      'id': p.id,
      'filename': p.filename,
      'mimeType': p.mimeType,
      'cameraModel': p.cameraModel,
      'exposureSummary': p.exposureSummary,
      'filterName': p.filterName,
    });
    final itemPrefix =
        '${itemHeader.substring(0, itemHeader.length - 1)},"dataBase64":"';
    req.add(utf8.encode(itemPrefix));

    final bytes = p.bytes;
    for (var offset = 0; offset < bytes.length; offset += rawChunkBytes) {
      final end = (offset + rawChunkBytes) > bytes.length
          ? bytes.length
          : (offset + rawChunkBytes);
      final slice = Uint8List.sublistView(bytes, offset, end);
      req.add(ascii.encode(base64Encode(slice)));
    }
    req.add(const <int>[0x22, 0x7D]); // '"}'
    await req.flush();
  }

  req.add(const <int>[0x5D, 0x7D]); // ']}'
}

Future<CloudDropUploadResult> uploadGuestDropToRelay({
  required String relayBaseUrl,
  required List<GuestDropPhoto> photos,
  required PhotographerCard photographerCard,
  required int ttlMinutes,
  List<BuiltInCloudProvider>? builtInProviders,
  Future<String?> Function()? proxyLoader,
}) async {
  if (photos.isEmpty) {
    throw const CloudDropUploadException('请先选择至少 1 张照片');
  }

  final normalized = relayBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (normalized.isEmpty) {
    return uploadViaBuiltInProviders(
      photos,
      providers: builtInProviders ?? defaultBuiltInCloudProviders,
      proxyLoader: proxyLoader,
    );
  }

  final uri = Uri.tryParse('$normalized/api/drops');
  if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
    throw const FormatException('请先填写有效的 5G 云快传中转服务器地址（http/https）');
  }

  final totalBytes = photos.fold<int>(0, (sum, p) => sum + p.bytes.length);
  final uploadTimeout = computeCloudDropUploadTimeout(totalBytes);

  try {
    return await _runWithProxyHandshakeFallback<CloudDropUploadResult>(
      connectionTimeout: const Duration(seconds: 12),
      proxyLoader: proxyLoader,
      action: (client) async {
        final req = await client.postUrl(uri);
        req.headers.set(HttpHeaders.userAgentHeader, _shutterDropUserAgent);
        req.headers.contentType = ContentType.json;

        await _writeStreamedRelayJson(
          req,
          ttlMinutes: ttlMinutes,
          photographerCard: photographerCard,
          photos: photos,
        );

        final res = await req.close().timeout(uploadTimeout);
        final body =
            await utf8.decodeStream(res).timeout(const Duration(seconds: 20));
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw CloudDropUploadException(
            '中转服务器返回 HTTP ${res.statusCode}: $body',
            reason: CloudDropFailureReason.serverRejected,
          );
        }
        final decoded = jsonDecode(body);
        if (decoded is! Map) {
          throw const CloudDropUploadException(
            '中转服务器响应格式异常',
            reason: CloudDropFailureReason.serverRejected,
          );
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
      },
    );
  } on Object catch (e) {
    throw classifyCloudDropError(e);
  }
}

Future<CloudDropUploadResult> uploadViaBuiltInProviders(
  List<GuestDropPhoto> photos, {
  List<BuiltInCloudProvider> providers = defaultBuiltInCloudProviders,
  Future<String?> Function()? proxyLoader,
}) async {
  Object? lastError;

  for (var pIdx = 0; pIdx < providers.length; pIdx++) {
    final provider = providers[pIdx];
    final uploadUri = Uri.parse(provider.uploadUrl);
    final photoLinks = <GuestDropShareLink>[];

    try {
      await _runWithProxyHandshakeFallback<void>(
        connectionTimeout: const Duration(seconds: 15),
        proxyLoader: proxyLoader,
        action: (client) async {
          photoLinks.clear();
          for (var i = 0; i < photos.length; i++) {
            final photo = photos[i];
            final safeFilename = _sanitizeMultipartFilename(photo.filename, i);
            final mimeType = photo.mimeType.trim().isEmpty
                ? 'image/jpeg'
                : photo.mimeType.trim();
            final boundary =
                '----ShutterDropBoundary${DateTime.now().microsecondsSinceEpoch}_$i';

            final fieldBytes = provider.kind ==
                    BuiltInCloudProviderKind.litterbox
                ? utf8.encode(
                    '--$boundary\r\n'
                    'Content-Disposition: form-data; name="reqtype"\r\n\r\n'
                    'fileupload\r\n'
                    '--$boundary\r\n'
                    'Content-Disposition: form-data; name="time"\r\n\r\n'
                    '1h\r\n',
                  )
                : Uint8List(0);
            final fileFieldName =
                provider.kind == BuiltInCloudProviderKind.litterbox
                    ? 'fileToUpload'
                    : 'file';

            final headerBytes = utf8.encode(
              '--$boundary\r\n'
              'Content-Disposition: form-data; name="$fileFieldName"; filename="$safeFilename"\r\n'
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
            req.headers.contentLength = fieldBytes.length +
                headerBytes.length +
                photo.bytes.length +
                footerBytes.length;

            if (fieldBytes.isNotEmpty) {
              req.add(fieldBytes);
            }
            req.add(headerBytes);
            req.add(photo.bytes);
            req.add(footerBytes);

            final timeout = computeCloudDropUploadTimeout(photo.bytes.length);
            final res = await req.close().timeout(timeout);
            final body = await utf8
                .decodeStream(res)
                .timeout(const Duration(seconds: 20));
            if (res.statusCode < 200 || res.statusCode >= 300) {
              throw CloudDropUploadException(
                '5G 临时快传上传失败（HTTP ${res.statusCode}），请稍后重试',
                reason: CloudDropFailureReason.serverRejected,
              );
            }

            final String rawUrl;
            if (provider.kind == BuiltInCloudProviderKind.litterbox) {
              rawUrl = body.trim();
            } else {
              final decoded = jsonDecode(body);
              if (decoded is! Map) {
                throw const CloudDropUploadException(
                  '5G 临时快传返回格式异常',
                  reason: CloudDropFailureReason.serverRejected,
                );
              }
              final data = decoded['data'];
              rawUrl =
                  (data is Map ? data['url'] : null)?.toString().trim() ?? '';
            }

            if (rawUrl.isEmpty) {
              throw const CloudDropUploadException(
                '5G 临时快传未返回有效取图链接',
                reason: CloudDropFailureReason.serverRejected,
              );
            }

            final normalizedUrl = rawUrl.startsWith('http://')
                ? 'https://${rawUrl.substring('http://'.length)}'
                : rawUrl;
            final parsedUrl = Uri.tryParse(normalizedUrl);
            if (parsedUrl == null ||
                (!parsedUrl.isScheme('https') &&
                    !parsedUrl.isScheme('http'))) {
              throw const CloudDropUploadException(
                '5G 临时快传返回了无效的取图链接',
                reason: CloudDropFailureReason.serverRejected,
              );
            }

            photoLinks.add(
              GuestDropShareLink(
                filename: photo.filename,
                url: normalizedUrl,
              ),
            );
          }
        },
      );

      final firstUri = Uri.parse(photoLinks.first.url);
      final token = firstUri.pathSegments.isNotEmpty
          ? firstUri.pathSegments.first
          : 'tmp_${DateTime.now().millisecondsSinceEpoch % 100000}';

      return CloudDropUploadResult(
        token: token,
        shareUrl: photoLinks.first.url,
        expiresAt: DateTime.now().add(Duration(minutes: provider.ttlMinutes)),
        photoLinks: List<GuestDropShareLink>.unmodifiable(photoLinks),
        providerLabel: provider.providerLabel,
      );
    } on Object catch (e) {
      lastError = e;
      // Atomic batch guarantee: only switch to backup provider if photo #1
      // failed before any photo in this batch succeeded.
      if (photoLinks.isEmpty && pIdx + 1 < providers.length) {
        continue;
      }
      throw classifyCloudDropError(e);
    }
  }

  throw classifyCloudDropError(
    lastError ?? const CloudDropUploadException('5G 临时快传不可用'),
  );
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

  final proxy = await _resolveNormalizedSystemProxy(null);
  final client = _createHttpClient(
    connectionTimeout: const Duration(seconds: 6),
    proxyAddress: proxy,
  );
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
