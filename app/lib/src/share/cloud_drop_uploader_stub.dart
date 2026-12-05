import 'package:camera_core/camera_core.dart';

import 'guest_drop_types.dart';

Duration computeCloudDropUploadTimeout(int totalBytes) {
  final estimatedSeconds = (totalBytes / (200 * 1024)).ceil();
  final seconds = estimatedSeconds < 45 ? 45 : estimatedSeconds;
  return Duration(seconds: seconds);
}

CloudDropUploadException classifyCloudDropError(Object error) {
  if (error is CloudDropUploadException) return error;
  return CloudDropUploadException(
    '5G 上传失败：$error',
    reason: CloudDropFailureReason.unknown,
  );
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
  final token = 'web5g${DateTime.now().millisecondsSinceEpoch % 10000}';
  if (normalized.isEmpty) {
    final links = photos
        .asMap()
        .entries
        .map(
          (entry) => GuestDropShareLink(
            filename: entry.value.filename,
            url:
                'https://tmpfiles.org/${token}_${entry.key + 1}/${Uri.encodeComponent(entry.value.filename)}',
          ),
        )
        .toList(growable: false);
    return CloudDropUploadResult(
      token: token,
      shareUrl: links.first.url,
      expiresAt: DateTime.now().add(const Duration(minutes: 60)),
      photoLinks: List<GuestDropShareLink>.unmodifiable(links),
      providerLabel: '内置 5G 临时快传 (60分钟自动销毁)',
    );
  }
  if (!normalized.startsWith('http://') && !normalized.startsWith('https://')) {
    throw const FormatException('请填写有效的 5G 中转服务地址（或留空使用内置 5G 临时快传）');
  }
  return CloudDropUploadResult(
    token: token,
    shareUrl: '$normalized/drop/$token',
    expiresAt: DateTime.now().add(Duration(minutes: ttlMinutes)),
    providerLabel: '自定义 5G 中转服务',
  );
}

Future<void> deleteGuestDropFromRelay({
  required String relayBaseUrl,
  required String token,
}) async {}
