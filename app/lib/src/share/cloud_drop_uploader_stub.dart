import 'package:camera_core/camera_core.dart';

import 'guest_drop_types.dart';

Future<CloudDropUploadResult> uploadGuestDropToRelay({
  required String relayBaseUrl,
  required List<GuestDropPhoto> photos,
  required PhotographerCard photographerCard,
  required int ttlMinutes,
}) async {
  final normalized = relayBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (!normalized.startsWith('http://') && !normalized.startsWith('https://')) {
    throw const FormatException('请填写有效的 5G 中转服务地址（或使用自定义 Cloudflare Worker）');
  }
  final token = 'web5g${DateTime.now().millisecondsSinceEpoch % 10000}';
  return CloudDropUploadResult(
    token: token,
    shareUrl: '$normalized/drop/$token',
    expiresAt: DateTime.now().add(Duration(minutes: ttlMinutes)),
  );
}

Future<void> deleteGuestDropFromRelay({
  required String relayBaseUrl,
  required String token,
}) async {}
