import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/io.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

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
  StreamedDiskTarget({required this.path, required File file})
      : _sink = file.openWrite();

  final String path;
  final IOSink _sink;

  void addChunk(Uint8List chunk) => _sink.add(chunk);

  Future<void> finish() async {
    await _sink.flush();
    await _sink.close();
  }
}

Future<CameraSession> connectWifiCameraSession({
  required WifiProtocol protocol,
  required String host,
  required int port,
  String? clientName,
  Uint8List? clientGuid,
}) {
  return switch (protocol) {
    WifiProtocol.nikonPtpIp => connectNikonWifi(
        host: host,
        port: port,
        clientName: clientName,
        clientGuid: clientGuid,
      ),
    WifiProtocol.canonCcapi => connectCanonCcapiWifi(host: host, port: port),
    WifiProtocol.sonyHttp => connectSonyHttpWifi(host: host, port: port),
    WifiProtocol.fujifilmPtpIp => connectFujifilmWifi(
        host: host,
        port: port,
        clientName: clientName,
        clientGuid: clientGuid,
      ),
  };
}

Future<FtpPushSession> startPlatformFtpReceiver({
  int port = CameraProtocolConstants.defaultFtpPort,
}) async {
  final ip = await ShutterDropNative.instance.getLocalIpAddress() ?? '127.0.0.1';
  try {
    final server = FtpPushReceiverServer(
      host: '0.0.0.0',
      port: port,
      advertisedHost: ip,
    );
    return await server.start();
  } catch (_) {
    // Fallback to ephemeral port if privileged/occupied port fails on test host.
    final server = FtpPushReceiverServer(
      host: '127.0.0.1',
      port: 0,
      advertisedHost: ip,
    );
    return server.start();
  }
}

Future<String?> resolveTempFilePath(String filename) async {
  try {
    final nativeDir = await ShutterDropNative.instance.getTempDirectory();
    final basePath =
        (nativeDir != null && nativeDir.isNotEmpty) ? nativeDir : Directory.systemTemp.path;
    return '$basePath/shutterdrop_$filename';
  } catch (_) {
    return null;
  }
}

Future<StreamedDiskTarget?> openDiskStreamTarget(String filename) async {
  final path = await resolveTempFilePath(filename);
  if (path == null) return null;
  final file = File(path);
  await file.parent.create(recursive: true);
  return StreamedDiskTarget(path: path, file: file);
}

Future<Uint8List?> readLocalFileBytes(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return null;
  final file = File(trimmed);
  if (!await file.exists()) return null;
  return file.readAsBytes();
}

Future<int?> getLocalFileSize(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return null;
  final file = File(trimmed);
  if (!await file.exists()) return null;
  return file.length();
}

Future<void> deleteLocalPickedTempFileIfOwned(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return;
  final normalized = trimmed.replaceAll('\\', '/');
  if (!normalized.contains('/picked_raw/')) return;
  try {
    final file = File(trimmed);
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {
    // Best-effort temp file cleanup on disconnect.
  }
}

Future<void> streamFileInChunks(
  String path, {
  required FutureOr<void> Function(Uint8List chunk) onChunk,
  CancelToken? cancelToken,
}) async {
  final file = File(path);
  await for (final chunk in file.openRead()) {
    if (cancelToken?.isCancelled == true) {
      throw StateError('Cancelled');
    }
    await onChunk(Uint8List.fromList(chunk));
  }
}

Future<String> publishFileToGallery({
  required String filePath,
  required String filename,
  required String mimeType,
}) async {
  final saved = await ShutterDropNative.instance.saveToGallery(
    filePath: filePath,
    filename: filename,
    mimeType: mimeType,
    albumName: 'ShutterDrop',
  );
  if (!saved) {
    return '本地文件已落盘 ($filename)';
  }
  final kind = CameraMediaItem.classifyMediaKind(filename);
  return switch (kind) {
    MediaKind.raw => 'Download/ShutterDrop',
    MediaKind.video => 'Movies/ShutterDrop',
    MediaKind.jpeg || MediaKind.other => '相册 / ShutterDrop',
  };
}

Future<String> saveAndShareMediaBytes({
  required Uint8List bytes,
  required String filename,
  required String mimeType,
  String? shareText,
}) async {
  final path = await resolveTempFilePath(filename);
  if (path == null) {
    return '已生成分享图 (${bytes.length} B)';
  }
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);

  await ShutterDropNative.instance.saveToGallery(
    filePath: file.path,
    filename: filename,
    mimeType: mimeType,
    albumName: 'ShutterDrop',
  );
  final shared = await ShutterDropNative.instance.shareFile(
    filePath: file.path,
    mimeType: mimeType,
    text: shareText,
  );
  return shared ? '已调起系统分享：$filename' : '已保存到本地：$filename';
}
