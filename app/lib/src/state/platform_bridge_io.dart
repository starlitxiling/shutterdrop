import 'dart:io';
import 'dart:typed_data';

import 'package:nikon_ptp/io.dart';
import 'package:zbridge_native/zbridge_native.dart';

class SimulatorHandle {
  const SimulatorHandle({
    required this.transport,
    required this.stop,
  });

  final PtpTransport transport;
  final Future<void> Function() stop;
}

Future<PtpTransport> createTcpPtpIpTransport({
  required String host,
  required int port,
}) async {
  return PtpIpTransport(host: host, port: port);
}

Future<SimulatorHandle> startPlatformZ5Simulator() async {
  final server = NikonZ5PtpIpServer(
    dataset: NikonZ5Dataset(compactPayloads: true),
    host: '127.0.0.1',
    port: 0,
    chunkSize: 128 * 1024,
  );
  await server.start();
  final transport = PtpIpTransport(
    host: '127.0.0.1',
    port: server.boundPort,
  );
  return SimulatorHandle(
    transport: transport,
    stop: server.stop,
  );
}

Future<String?> resolveTempFilePath(String filename) async {
  try {
    final nativeDir = await ZBridgeNative.instance.getTempDirectory();
    final basePath =
        (nativeDir != null && nativeDir.isNotEmpty) ? nativeDir : Directory.systemTemp.path;
    return '$basePath/zbridge_$filename';
  } catch (_) {
    return null;
  }
}

Future<String?> saveBytesToTempAndGallery({
  required Uint8List bytes,
  required String filename,
  required String mimeType,
}) async {
  try {
    final path = await resolveTempFilePath(filename);
    if (path == null) return null;
    final tempFile = File(path);
    await tempFile.writeAsBytes(bytes, flush: true);
    final saved = await ZBridgeNative.instance.saveToGallery(
      filePath: tempFile.path,
      filename: filename,
      mimeType: mimeType,
    );
    return saved ? tempFile.path : tempFile.path;
  } catch (_) {
    return null;
  }
}
