import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import 'guest_drop_types.dart';

const String _builtInTmpfileLinkUploadUrl = 'https://tmpfile.link/api/upload';
const String _builtInTmpfilesUploadUrl = 'https://tmpfiles.org/api/v1/upload';
const String _builtInTempShUploadUrl = 'https://temp.sh/upload';
const String _builtInLitterboxUploadUrl =
    'https://litterbox.catbox.moe/resources/internals/api.php';
const String _shutterDropUserAgent = 'ShutterDrop/0.5.1';

const int _builtInMaxConcurrentUploads = 3;
const Duration _builtInConnectTimeout = Duration(seconds: 6);
const Duration _stickyProviderTtl = Duration(minutes: 10);
const int _uploadProgressChunkBytes = 64 * 1024;

const String _noInternetErrorMessage =
    '当前无可用蜂窝网络或公网连接；若您使用无 SIM 卡平板/手机且正连着相机 Wi-Fi，请改用「附近互传 / 系统分享」或「断开相机 Wi-Fi，改开热点扫码」';
const String _tlsOrProxyBlockedMessage =
    'HTTPS 安全握手被代理或 VPN 证书拦截，请检查或绕过 VPN / 代理后重试';
const String _timeoutErrorMessage =
    '5G 上传超时，当前移动网络较慢或照片体积较大，请重试或改用热点直传';

String? _stickyProviderName;
DateTime? _stickyProviderAt;

void resetPreferredCloudProviderCache() {
  _stickyProviderName = null;
  _stickyProviderAt = null;
}

String? _activeStickyProviderName() {
  final name = _stickyProviderName;
  final at = _stickyProviderAt;
  if (name == null || at == null) return null;
  if (DateTime.now().difference(at) > _stickyProviderTtl) {
    _stickyProviderName = null;
    _stickyProviderAt = null;
    return null;
  }
  return name;
}

void _rememberStickyProvider(String name) {
  _stickyProviderName = name;
  _stickyProviderAt = DateTime.now();
}

enum BuiltInCloudProviderKind {
  tmpfileLink,
  tmpfiles,
  tempSh,
  litterbox,
}

class BuiltInCloudProvider {
  const BuiltInCloudProvider({
    required this.name,
    required this.uploadUrl,
    required this.kind,
    this.providerLabel = '极速 5G 云快传',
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
    name: 'tmpfile_link',
    uploadUrl: _builtInTmpfileLinkUploadUrl,
    kind: BuiltInCloudProviderKind.tmpfileLink,
    providerLabel: '极速 5G 云快传 (R2 直链)',
    ttlMinutes: 60,
  ),
  BuiltInCloudProvider(
    name: 'tmpfiles',
    uploadUrl: _builtInTmpfilesUploadUrl,
    kind: BuiltInCloudProviderKind.tmpfiles,
    providerLabel: '极速 5G 云快传 (60分钟自动销毁)',
    ttlMinutes: 60,
  ),
  BuiltInCloudProvider(
    name: 'temp_sh',
    uploadUrl: _builtInTempShUploadUrl,
    kind: BuiltInCloudProviderKind.tempSh,
    providerLabel: '备用 5G 云快传',
    ttlMinutes: 60,
  ),
  BuiltInCloudProvider(
    name: 'litterbox',
    uploadUrl: _builtInLitterboxUploadUrl,
    kind: BuiltInCloudProviderKind.litterbox,
    providerLabel: '备用 5G 云快传 (60分钟自动销毁)',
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

void _throwIfCancelled(CloudDropCancelToken? token) {
  if (token?.isCancelled == true) {
    throw const CloudDropUploadException(
      '已取消生成取图码',
      reason: CloudDropFailureReason.cancelled,
    );
  }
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
  final client = HttpClient()
    ..connectionTimeout = connectionTimeout
    ..maxConnectionsPerHost = 4;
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
  CloudDropCancelToken? cancelToken,
}) async {
  _throwIfCancelled(cancelToken);
  final proxyAddress = await _resolveNormalizedSystemProxy(proxyLoader);
  final hasProxy = proxyAddress != null && proxyAddress.isNotEmpty;

  Future<T> runOnce({required bool useProxy}) async {
    _throwIfCancelled(cancelToken);
    final client = _createHttpClient(
      connectionTimeout: connectionTimeout,
      proxyAddress: useProxy ? proxyAddress : null,
    );
    void onCancel() {
      try {
        client.close(force: true);
      } catch (_) {}
    }

    cancelToken?.addListener(onCancel);
    var completedCleanly = false;
    try {
      final result = await action(client);
      completedCleanly = true;
      return result;
    } on Object {
      if (cancelToken?.isCancelled == true) {
        throw const CloudDropUploadException(
          '已取消生成取图码',
          reason: CloudDropFailureReason.cancelled,
        );
      }
      rethrow;
    } finally {
      cancelToken?.removeListener(onCancel);
      client.close(force: !completedCleanly);
    }
  }

  try {
    return await runOnce(useProxy: hasProxy);
  } on HandshakeException {
    _throwIfCancelled(cancelToken);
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
  CloudDropProgressCallback? onProgress,
  CloudDropCancelToken? cancelToken,
}) async {
  final totalBytes = photos.fold<int>(0, (sum, p) => sum + p.bytes.length);
  var uploadedBytes = 0;

  final headerMeta = jsonEncode(<String, Object?>{
    'ttlSeconds': ttlMinutes * 60,
    'photographerCard': photographerCard.toJson(),
  });
  final prefix = '${headerMeta.substring(0, headerMeta.length - 1)},"photos":[';
  req.add(utf8.encode(prefix));

  // 192 KiB (divisible by 3) -> exact 256 KiB Base64 chunks with zero padding
  // until the final slice.
  const int rawChunkBytes = 192 * 1024;
  for (var i = 0; i < photos.length; i++) {
    _throwIfCancelled(cancelToken);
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
      _throwIfCancelled(cancelToken);
      final end = (offset + rawChunkBytes) > bytes.length
          ? bytes.length
          : (offset + rawChunkBytes);
      final slice = Uint8List.sublistView(bytes, offset, end);
      req.add(ascii.encode(base64Encode(slice)));
      uploadedBytes += (end - offset);
      onProgress?.call(
        CloudDropUploadProgress(
          completedPhotos: i,
          totalPhotos: photos.length,
          uploadedBytes: uploadedBytes,
          totalBytes: totalBytes,
          activeProviderName: 'custom_relay',
        ),
      );
    }
    req.add(const <int>[0x22, 0x7D]); // '"}'
    await req.flush();
    onProgress?.call(
      CloudDropUploadProgress(
        completedPhotos: i + 1,
        totalPhotos: photos.length,
        uploadedBytes: uploadedBytes,
        totalBytes: totalBytes,
        activeProviderName: 'custom_relay',
      ),
    );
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
  CloudDropProgressCallback? onProgress,
  CloudDropCancelToken? cancelToken,
  bool? raceTopProviders,
  void Function(int index, GuestDropShareLink link, String providerLabel, int ttlMinutes)? onPhotoReady,
  void Function(int index, double fraction)? onPhotoProgress,
  void Function(int index, CloudDropUploadException error)? onPhotoFailed,
}) async {
  if (photos.isEmpty) {
    throw const CloudDropUploadException('请先选择至少 1 张照片');
  }
  _throwIfCancelled(cancelToken);

  final normalized = relayBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (normalized.isEmpty) {
    final useRace = raceTopProviders ?? (builtInProviders == null);
    return uploadViaBuiltInProviders(
      photos,
      providers: builtInProviders ?? defaultBuiltInCloudProviders,
      proxyLoader: proxyLoader,
      onProgress: onProgress,
      cancelToken: cancelToken,
      raceTopProviders: useRace,
      onPhotoReady: onPhotoReady,
      onPhotoProgress: onPhotoProgress,
      onPhotoFailed: onPhotoFailed,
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
      connectionTimeout: const Duration(seconds: 10),
      proxyLoader: proxyLoader,
      cancelToken: cancelToken,
      action: (client) async {
        final req = await client.postUrl(uri);
        req.headers.set(HttpHeaders.userAgentHeader, _shutterDropUserAgent);
        req.headers.contentType = ContentType.json;

        await _writeStreamedRelayJson(
          req,
          ttlMinutes: ttlMinutes,
          photographerCard: photographerCard,
          photos: photos,
          onProgress: onProgress,
          cancelToken: cancelToken,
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

Future<GuestDropShareLink> _uploadSinglePhotoToProvider({
  required HttpClient client,
  required BuiltInCloudProvider provider,
  required Uri uploadUri,
  required GuestDropPhoto photo,
  required int index,
  void Function(int sentBytes)? onPhotoBytesProgress,
  CloudDropCancelToken? cancelToken,
}) async {
  _throwIfCancelled(cancelToken);
  final safeFilename = _sanitizeMultipartFilename(photo.filename, index);
  final mimeType =
      photo.mimeType.trim().isEmpty ? 'image/jpeg' : photo.mimeType.trim();
  final boundary =
      '----ShutterDropBoundary${DateTime.now().microsecondsSinceEpoch}_$index';

  final fieldBytes = provider.kind == BuiltInCloudProviderKind.litterbox
      ? utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="reqtype"\r\n\r\n'
          'fileupload\r\n'
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="time"\r\n\r\n'
          '1h\r\n',
        )
      : Uint8List(0);
  final fileFieldName = provider.kind == BuiltInCloudProviderKind.litterbox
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

  final bytes = photo.bytes;
  if (bytes.length <= _uploadProgressChunkBytes) {
    req.add(bytes);
    onPhotoBytesProgress?.call(bytes.length);
  } else {
    for (var offset = 0; offset < bytes.length; offset += _uploadProgressChunkBytes) {
      _throwIfCancelled(cancelToken);
      final end = (offset + _uploadProgressChunkBytes) > bytes.length
          ? bytes.length
          : (offset + _uploadProgressChunkBytes);
      req.add(Uint8List.sublistView(bytes, offset, end));
      onPhotoBytesProgress?.call(end);
    }
  }
  req.add(footerBytes);

  final timeout = computeCloudDropUploadTimeout(bytes.length);
  final res = await req.close().timeout(timeout);
  final body = await utf8.decodeStream(res).timeout(const Duration(seconds: 15));
  _throwIfCancelled(cancelToken);

  if (res.statusCode < 200 || res.statusCode >= 300) {
    throw CloudDropUploadException(
      '5G 临时快传上传失败（HTTP ${res.statusCode}），请稍后重试',
      reason: CloudDropFailureReason.serverRejected,
    );
  }

  final rawUrl = parseBuiltInProviderResponseUrl(provider.kind, body);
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
      (!parsedUrl.isScheme('https') && !parsedUrl.isScheme('http'))) {
    throw const CloudDropUploadException(
      '5G 临时快传返回了无效的取图链接',
      reason: CloudDropFailureReason.serverRejected,
    );
  }

  return GuestDropShareLink(
    filename: photo.filename,
    url: normalizedUrl,
  );
}

String parseBuiltInProviderResponseUrl(
  BuiltInCloudProviderKind kind,
  String body,
) {
  switch (kind) {
    case BuiltInCloudProviderKind.litterbox:
    case BuiltInCloudProviderKind.tempSh:
      return body.trim();
    case BuiltInCloudProviderKind.tmpfileLink:
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const CloudDropUploadException(
          '5G 临时快传返回格式异常',
          reason: CloudDropFailureReason.serverRejected,
        );
      }
      final direct = decoded['downloadLink']?.toString().trim() ?? '';
      if (direct.isNotEmpty) return direct;
      return decoded['downloadLinkEncoded']?.toString().trim() ?? '';
    case BuiltInCloudProviderKind.tmpfiles:
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const CloudDropUploadException(
          '5G 临时快传返回格式异常',
          reason: CloudDropFailureReason.serverRejected,
        );
      }
      final data = decoded['data'];
      return (data is Map ? data['url'] : null)?.toString().trim() ?? '';
  }
}

Future<CloudDropUploadResult> _uploadBatchOnSingleProvider({
  required BuiltInCloudProvider provider,
  required List<GuestDropPhoto> photos,
  GuestDropShareLink? alreadyUploadedFirst,
  Future<String?> Function()? proxyLoader,
  CloudDropProgressCallback? onProgress,
  CloudDropCancelToken? cancelToken,
  void Function(int index, GuestDropShareLink link, String providerLabel, int ttlMinutes)? onPhotoReady,
  void Function(int index, double fraction)? onPhotoProgress,
  void Function(int index, CloudDropUploadException error)? onPhotoFailed,
}) async {
  final uploadUri = Uri.parse(provider.uploadUrl);
  final totalBytes = photos.fold<int>(0, (sum, p) => sum + p.bytes.length);
  final links = List<GuestDropShareLink?>.filled(photos.length, null);
  final perPhotoBytes = List<int>.filled(photos.length, 0);
  var completedCount = 0;

  if (alreadyUploadedFirst != null) {
    links[0] = alreadyUploadedFirst;
    perPhotoBytes[0] = photos[0].bytes.length;
    completedCount = 1;
  }

  void emitProgress() {
    if (onProgress == null) return;
    final sent = perPhotoBytes.fold<int>(0, (a, b) => a + b);
    onProgress(
      CloudDropUploadProgress(
        completedPhotos: completedCount,
        totalPhotos: photos.length,
        uploadedBytes: sent,
        totalBytes: totalBytes,
        activeProviderName: provider.name,
      ),
    );
  }

  final startIndex = alreadyUploadedFirst != null ? 1 : 0;
  if (startIndex < photos.length) {
    await _runWithProxyHandshakeFallback<void>(
      connectionTimeout: _builtInConnectTimeout,
      proxyLoader: proxyLoader,
      cancelToken: cancelToken,
      action: (client) async {
        // Clear any partial state from an aborted proxy attempt before retrying DIRECT.
        for (var i = startIndex; i < photos.length; i++) {
          links[i] = null;
          perPhotoBytes[i] = 0;
        }
        completedCount = alreadyUploadedFirst != null ? 1 : 0;

        // Upload photo #0 first when starting fresh to preserve atomic single-host
        // fallback guarantee before fanning out remaining photos concurrently.
        var parallelStart = startIndex;
        if (startIndex == 0) {
          final firstLink = await _uploadSinglePhotoToProvider(
            client: client,
            provider: provider,
            uploadUri: uploadUri,
            photo: photos[0],
            index: 0,
            cancelToken: cancelToken,
            onPhotoBytesProgress: (sent) {
              perPhotoBytes[0] = sent;
              final denom = photos[0].bytes.length;
              if (denom > 0) {
                onPhotoProgress?.call(0, (sent / denom).clamp(0.0, 1.0));
              }
              emitProgress();
            },
          );
          links[0] = firstLink;
          completedCount = 1;
          perPhotoBytes[0] = photos[0].bytes.length;
          onPhotoProgress?.call(0, 1.0);
          onPhotoReady?.call(0, firstLink, provider.providerLabel, provider.ttlMinutes);
          emitProgress();
          parallelStart = 1;
        }

        if (parallelStart < photos.length) {
          var nextIdx = parallelStart;
          final workers = photos.length - parallelStart < _builtInMaxConcurrentUploads
              ? photos.length - parallelStart
              : _builtInMaxConcurrentUploads;

          Future<void> worker() async {
            while (true) {
              _throwIfCancelled(cancelToken);
              final idx = nextIdx;
              if (idx >= photos.length) return;
              nextIdx++;
              try {
                final link = await _uploadSinglePhotoToProvider(
                  client: client,
                  provider: provider,
                  uploadUri: uploadUri,
                  photo: photos[idx],
                  index: idx,
                  cancelToken: cancelToken,
                  onPhotoBytesProgress: (sent) {
                    perPhotoBytes[idx] = sent;
                    final denom = photos[idx].bytes.length;
                    if (denom > 0) {
                      onPhotoProgress?.call(idx, (sent / denom).clamp(0.0, 1.0));
                    }
                    emitProgress();
                  },
                );
                links[idx] = link;
                perPhotoBytes[idx] = photos[idx].bytes.length;
                completedCount++;
                onPhotoProgress?.call(idx, 1.0);
                onPhotoReady?.call(idx, link, provider.providerLabel, provider.ttlMinutes);
                emitProgress();
              } on Object catch (e) {
                if (e is HandshakeException || cancelToken?.isCancelled == true) {
                  rethrow;
                }
                if (onPhotoFailed != null) {
                  onPhotoFailed(idx, classifyCloudDropError(e));
                } else {
                  rethrow;
                }
              }
            }
          }

          await Future.wait<void>(
            List<Future<void>>.generate(workers, (_) => worker()),
            eagerError: true,
          );
        }
      },
    );
  } else {
    emitProgress();
  }

  final finalLinks = links.whereType<GuestDropShareLink>().toList(growable: false);
  final firstUri = Uri.parse(finalLinks.first.url);
  final token = firstUri.pathSegments.isNotEmpty
      ? firstUri.pathSegments.first
      : 'tmp_${DateTime.now().millisecondsSinceEpoch % 100000}';

  return CloudDropUploadResult(
    token: token,
    shareUrl: finalLinks.first.url,
    expiresAt: DateTime.now().add(Duration(minutes: provider.ttlMinutes)),
    photoLinks: List<GuestDropShareLink>.unmodifiable(finalLinks),
    providerLabel: provider.providerLabel,
  );
}

class _FirstPhotoRaceWinner {
  const _FirstPhotoRaceWinner({
    required this.provider,
    required this.firstLink,
  });

  final BuiltInCloudProvider provider;
  final GuestDropShareLink firstLink;
}

Future<_FirstPhotoRaceWinner> _raceFirstPhotoAcrossProviders({
  required List<BuiltInCloudProvider> racers,
  required GuestDropPhoto firstPhoto,
  required int totalPhotos,
  required int totalBytes,
  Future<String?> Function()? proxyLoader,
  CloudDropProgressCallback? onProgress,
  CloudDropCancelToken? cancelToken,
}) {
  final completer = Completer<_FirstPhotoRaceWinner>();
  final childTokens = <CloudDropCancelToken>[];
  var remaining = racers.length;
  var maxReportedSent = 0;

  void abortAllChildren() {
    for (final t in childTokens) {
      t.cancel();
    }
  }

  cancelToken?.addListener(abortAllChildren);

  for (var i = 0; i < racers.length; i++) {
    final provider = racers[i];
    final childToken = CloudDropCancelToken();
    childTokens.add(childToken);
    if (cancelToken?.isCancelled == true) {
      childToken.cancel();
    }

    () async {
      try {
        final link = await _runWithProxyHandshakeFallback<GuestDropShareLink>(
          connectionTimeout: _builtInConnectTimeout,
          proxyLoader: proxyLoader,
          cancelToken: childToken,
          action: (client) => _uploadSinglePhotoToProvider(
            client: client,
            provider: provider,
            uploadUri: Uri.parse(provider.uploadUrl),
            photo: firstPhoto,
            index: 0,
            cancelToken: childToken,
            onPhotoBytesProgress: (sent) {
              if (!completer.isCompleted && sent > maxReportedSent) {
                maxReportedSent = sent;
                onProgress?.call(
                  CloudDropUploadProgress(
                    completedPhotos: 0,
                    totalPhotos: totalPhotos,
                    uploadedBytes: sent,
                    totalBytes: totalBytes,
                    activeProviderName: provider.name,
                  ),
                );
              }
            },
          ),
        );
        if (!completer.isCompleted) {
          completer.complete(
            _FirstPhotoRaceWinner(provider: provider, firstLink: link),
          );
          for (final other in childTokens) {
            if (!identical(other, childToken)) {
              other.cancel();
            }
          }
        }
      } on Object catch (e) {
        remaining--;
        if (remaining == 0 && !completer.isCompleted) {
          completer.completeError(
            cancelToken?.isCancelled == true
                ? const CloudDropUploadException(
                    '已取消生成取图码',
                    reason: CloudDropFailureReason.cancelled,
                  )
                : e,
          );
        }
      }
    }();
  }

  return completer.future.whenComplete(() {
    cancelToken?.removeListener(abortAllChildren);
  });
}

Future<CloudDropUploadResult> uploadViaBuiltInProviders(
  List<GuestDropPhoto> photos, {
  List<BuiltInCloudProvider> providers = defaultBuiltInCloudProviders,
  Future<String?> Function()? proxyLoader,
  CloudDropProgressCallback? onProgress,
  CloudDropCancelToken? cancelToken,
  bool raceTopProviders = false,
  void Function(int index, GuestDropShareLink link, String providerLabel, int ttlMinutes)? onPhotoReady,
  void Function(int index, double fraction)? onPhotoProgress,
  void Function(int index, CloudDropUploadException error)? onPhotoFailed,
}) async {
  if (photos.isEmpty) {
    throw const CloudDropUploadException('请先选择至少 1 张照片');
  }
  _throwIfCancelled(cancelToken);

  final totalBytes = photos.fold<int>(0, (sum, p) => sum + p.bytes.length);
  Object? lastError;

  // When racing default providers (and no sticky winner is cached yet),
  // race the top 2 hosts concurrently for photo #1 so China-direct (tmpfile.link)
  // and proxy/overseas (tmpfiles.org) each win in ~1-2s with zero 15s stalls.
  final stickyName = raceTopProviders ? _activeStickyProviderName() : null;
  var orderedProviders = List<BuiltInCloudProvider>.from(providers);

  if (raceTopProviders && stickyName != null) {
    final stickyIdx = orderedProviders.indexWhere((p) => p.name == stickyName);
    if (stickyIdx > 0) {
      final winner = orderedProviders.removeAt(stickyIdx);
      orderedProviders.insert(0, winner);
    }
  } else if (raceTopProviders && orderedProviders.length >= 2) {
    final topTwo = orderedProviders.sublist(0, 2);
    final fallbacks = orderedProviders.sublist(2);
    try {
      final raced = await _raceFirstPhotoAcrossProviders(
        racers: topTwo,
        firstPhoto: photos.first,
        totalPhotos: photos.length,
        totalBytes: totalBytes,
        proxyLoader: proxyLoader,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
      _rememberStickyProvider(raced.provider.name);
      onPhotoProgress?.call(0, 1.0);
      onPhotoReady?.call(
        0,
        raced.firstLink,
        raced.provider.providerLabel,
        raced.provider.ttlMinutes,
      );
      return await _uploadBatchOnSingleProvider(
        provider: raced.provider,
        photos: photos,
        alreadyUploadedFirst: raced.firstLink,
        proxyLoader: proxyLoader,
        onProgress: onProgress,
        cancelToken: cancelToken,
        onPhotoReady: onPhotoReady,
        onPhotoProgress: onPhotoProgress,
        onPhotoFailed: onPhotoFailed,
      );
    } on Object catch (e) {
      final classified = classifyCloudDropError(e);
      if (classified.reason == CloudDropFailureReason.cancelled) {
        throw classified;
      }
      lastError = classified;
      orderedProviders = fallbacks;
    }
  }

  for (var pIdx = 0; pIdx < orderedProviders.length; pIdx++) {
    _throwIfCancelled(cancelToken);
    final provider = orderedProviders[pIdx];
    var photo0Succeeded = false;

    try {
      final result = await _uploadBatchOnSingleProvider(
        provider: provider,
        photos: photos,
        proxyLoader: proxyLoader,
        cancelToken: cancelToken,
        onPhotoReady: (idx, link, label, ttl) {
          if (idx == 0) photo0Succeeded = true;
          onPhotoReady?.call(idx, link, label, ttl);
        },
        onPhotoProgress: onPhotoProgress,
        onPhotoFailed: onPhotoFailed,
        onProgress: (progress) {
          if (progress.completedPhotos >= 1) {
            photo0Succeeded = true;
          }
          onProgress?.call(progress);
        },
      );
      if (raceTopProviders) {
        _rememberStickyProvider(provider.name);
      }
      return result;
    } on Object catch (e) {
      final classified = classifyCloudDropError(e);
      if (classified.reason == CloudDropFailureReason.cancelled) {
        throw classified;
      }
      lastError = classified;
      // Atomic batch guarantee: only switch to backup provider if photo #1
      // failed before any photo in this batch succeeded.
      if (!photo0Succeeded && pIdx + 1 < orderedProviders.length) {
        if (raceTopProviders && _stickyProviderName == provider.name) {
          resetPreferredCloudProviderCache();
        }
        continue;
      }
      throw classified;
    }
  }

  throw classifyCloudDropError(
    lastError ?? const CloudDropUploadException('5G 临时快传不可用'),
  );
}

Future<GuestDropShareLink> uploadSinglePhotoViaBuiltIn({
  required GuestDropPhoto photo,
  required int index,
  String? preferredProviderName,
  List<BuiltInCloudProvider> providers = defaultBuiltInCloudProviders,
  Future<String?> Function()? proxyLoader,
  CloudDropCancelToken? cancelToken,
}) async {
  final sticky = preferredProviderName ?? _activeStickyProviderName();
  final ordered = List<BuiltInCloudProvider>.from(providers);
  if (sticky != null) {
    final idx = ordered.indexWhere((p) => p.name == sticky);
    if (idx > 0) {
      final chosen = ordered.removeAt(idx);
      ordered.insert(0, chosen);
    }
  }

  Object? lastError;
  for (final provider in ordered) {
    try {
      return await _runWithProxyHandshakeFallback<GuestDropShareLink>(
        connectionTimeout: _builtInConnectTimeout,
        proxyLoader: proxyLoader,
        cancelToken: cancelToken,
        action: (client) => _uploadSinglePhotoToProvider(
          client: client,
          provider: provider,
          uploadUri: Uri.parse(provider.uploadUrl),
          photo: photo,
          index: index,
          cancelToken: cancelToken,
        ),
      );
    } on Object catch (e) {
      final classified = classifyCloudDropError(e);
      if (classified.reason == CloudDropFailureReason.cancelled) {
        throw classified;
      }
      lastError = classified;
    }
  }
  throw classifyCloudDropError(
    lastError ?? const CloudDropUploadException('重试上传失败'),
  );
}

String _sanitizeMultipartFilename(String filename, int index) {
  final cleaned = filename.replaceAll(RegExp(r'[\r\n"\\/]'), '_').trim();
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
