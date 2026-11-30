import 'dart:convert';
import 'dart:io';

import 'package:camera_core/camera_core.dart';

import 'guest_drop_types.dart';

Future<CloudDropUploadResult> uploadGuestDropToRelay({
  required String relayBaseUrl,
  required List<GuestDropPhoto> photos,
  required PhotographerCard photographerCard,
  required int ttlMinutes,
}) async {
  final normalized = relayBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  final uri = Uri.tryParse('$normalized/api/drops');
  if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
    throw const FormatException('请先填写有效的 5G 云快传中转服务器地址（http/https）');
  }

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  try {
    final req = await client.postUrl(uri);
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

    final res = await req.close();
    final body = await utf8.decodeStream(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw HttpException('中转服务器返回 HTTP ${res.statusCode}: $body');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('中转服务器响应格式异常');
    }
    final token = (decoded['token'] ?? '').toString();
    final shareUrl = (decoded['shareUrl'] ?? '$normalized/drop/$token').toString();
    final expiresIso = decoded['expiresAt']?.toString();
    final expiresAt = expiresIso != null
        ? (DateTime.tryParse(expiresIso) ??
            DateTime.now().add(Duration(minutes: ttlMinutes)))
        : DateTime.now().add(Duration(minutes: ttlMinutes));

    return CloudDropUploadResult(
      token: token,
      shareUrl: shareUrl,
      expiresAt: expiresAt,
    );
  } finally {
    client.close();
  }
}

Future<void> deleteGuestDropFromRelay({
  required String relayBaseUrl,
  required String token,
}) async {
  final normalized = relayBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  final uri = Uri.tryParse('$normalized/api/drops/$token');
  if (uri == null || token.isEmpty) return;

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
  try {
    final req = await client.deleteUrl(uri);
    final res = await req.close();
    await res.drain<void>();
  } catch (_) {
    // Best-effort cleanup.
  } finally {
    client.close();
  }
}
