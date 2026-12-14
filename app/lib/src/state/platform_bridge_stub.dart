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
}) async =>
    '内存校验通过';

Future<String> saveAndShareMediaBytes({
  required Uint8List bytes,
  required String filename,
  required String mimeType,
  String? shareText,
}) async {
  return '已生成 ${(bytes.length / 1024).toStringAsFixed(0)} KB 水印成片 ($filename)';
}
