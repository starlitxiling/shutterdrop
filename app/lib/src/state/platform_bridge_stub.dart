import 'dart:async';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';

enum WifiProtocol {
  nikonPtpIp(
    label: 'Nikon PTP/IP',
    defaultHost: '192.168.1.1',
    defaultPort: CameraProtocolConstants.defaultPtpIpPort,
    brand: CameraBrand.nikon,
  ),
  canonCcapi(
    label: 'Canon CCAPI',
    defaultHost: '192.168.1.2',
    defaultPort: CameraProtocolConstants.defaultCcapiPort,
    brand: CameraBrand.canon,
  ),
  sonyHttp(
    label: 'Sony HTTP',
    defaultHost: '192.168.122.1',
    defaultPort: CameraProtocolConstants.defaultSonyHttpPort,
    brand: CameraBrand.sony,
  ),
  fujifilmPtpIp(
    label: 'Fujifilm 55740',
    defaultHost: '192.168.0.1',
    defaultPort: CameraProtocolConstants.fujifilmPtpIpPort,
    brand: CameraBrand.fujifilm,
  );

  const WifiProtocol({
    required this.label,
    required this.defaultHost,
    required this.defaultPort,
    required this.brand,
  });

  final String label;
  final String defaultHost;
  final int defaultPort;
  final CameraBrand brand;
}

class StreamedDiskTarget {
  StreamedDiskTarget({required this.path, this.initialOffset = 0});
  final String path;
  final int initialOffset;
  Future<void> addChunk(Uint8List chunk) async {}
  Future<void> finish() async {}
  Future<void> pausePreservePartial() async {}
  Future<void> abort() async {}
}

class ResumablePartHandle {
  const ResumablePartHandle({
    required this.partPath,
    required this.metaPath,
    required this.resumeOffset,
  });

  final String partPath;
  final String metaPath;
  final int resumeOffset;
}

/// Computes a safe page-aligned resume offset by rewinding 64 KiB from the
/// on-disk partial length so torn tail sectors never corrupt `.MOV` `mdat` boxes.
int computeSafeResumeOffset(int existingBytes, int expectedSize) {
  if (existingBytes <= 65536 || expectedSize <= 0) return 0;
  final clamped = existingBytes > expectedSize ? expectedSize : existingBytes;
  if (clamped <= 65536) return 0;
  return (clamped - 65536) & ~4095;
}

class DirectGalleryStreamTarget {
  DirectGalleryStreamTarget({
    required this.uri,
    required this.filename,
    this.isRaw = false,
  });
  final String uri;
  final String filename;
  final bool isRaw;
  Future<void> addChunk(Uint8List chunk) async {}
  Future<void> finish() async {}
  Future<String> commitToGallery({int? capturedAtMillis}) async => '已保存';
  Future<void> abort() async {}
}

Future<CameraSession> connectWifiCameraSession({
  required WifiProtocol protocol,
  required String host,
  required int port,
  String? clientName,
  Uint8List? clientGuid,
}) {
  return Future<CameraSession>.error(
    UnsupportedError(
      'Web 浏览器沙盒不支持原生 TCP Socket，请使用下方「虚拟相机实验室」或「FTP 模拟推图」。',
    ),
  );
}

Future<FtpPushSession> startPlatformFtpReceiver({
  int port = CameraProtocolConstants.defaultFtpPort,
}) async {
  return FtpPushSession(
    listenHost: '192.168.x.x (Web 模拟)',
    listenPort: port,
    connectionKind: CameraConnectionKind.ftpReceiver,
  );
}

Future<String?> resolveTempFilePath(String filename) async => null;

Future<ResumablePartHandle?> prepareResumablePart({
  required String storageId,
  required String mediaId,
  required String filename,
  required int expectedSize,
  int? captureTimestampSec,
}) async =>
    null;

Future<StreamedDiskTarget?> openResumableDiskStreamTarget(
  ResumablePartHandle handle,
) async =>
    null;

Future<void> deleteResumablePart(ResumablePartHandle? handle) async {}

Future<void> deleteResumableMetaOnly(ResumablePartHandle? handle) async {}

Future<void> cleanupStaleResumableParts({
  Duration maxAge = const Duration(hours: 24),
  Set<String> activePaths = const <String>{},
}) async {}

Future<int?> getAvailableStorageBytes() async => null;

Future<bool> stampJpegExifMetadata({
  required String filePath,
  String? dateTimeOriginal,
  String? make,
  String? model,
  String? lensModel,
  String? focalLength,
  String? aperture,
  String? shutterSpeed,
  int? iso,
  bool stripGps = false,
}) async =>
    false;

Future<StreamedDiskTarget?> openDiskStreamTarget(String filename) async => null;

Future<DirectGalleryStreamTarget?> openDirectGalleryStreamTarget({
  required String filename,
  required String mimeType,
  int? capturedAtMillis,
}) async =>
    null;

Future<void> cleanupOrphanShutterDropTempFiles({
  Duration maxAge = const Duration(minutes: 30),
  int maxTotalBytes = 256 * 1024 * 1024,
  Set<String> activePaths = const <String>{},
}) async {}

Future<void> deleteTempFileSafely(String? path) async {}

Future<Uint8List?> readLocalFileBytes(String path) async => null;

Future<int?> getLocalFileSize(String path) async => null;

Future<void> deleteLocalPickedTempFileIfOwned(String path) async {}

Future<void> streamFileInChunks(
  String path, {
  required FutureOr<void> Function(Uint8List chunk) onChunk,
  CancelToken? cancelToken,
}) async {}

Future<String> publishFileToGallery({
  required String filePath,
  required String filename,
  required String mimeType,
  int? capturedAtMillis,
  bool deleteSourceOnSuccess = false,
  bool deleteSourceOnFailure = true,
}) async =>
    '内存校验通过';

Future<String> saveAndShareMediaBytes({
  required Uint8List bytes,
  required String filename,
  required String mimeType,
  String? shareText,
}) async {
  if (bytes.isEmpty) {
    throw ArgumentError.value(
      bytes,
      'bytes',
      'Cannot save or share empty (0 B) media bytes for $filename',
    );
  }
  return '已生成 ${(bytes.length / 1024).toStringAsFixed(0)} KB 水印成片 ($filename)';
}
