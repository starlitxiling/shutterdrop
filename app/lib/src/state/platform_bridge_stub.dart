import 'dart:async';
import 'dart:typed_data';

import 'package:nikon_ptp/nikon_ptp.dart';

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
}) {
  return Future<PtpTransport>.error(
    UnsupportedError(
      'Web 浏览器沙盒不支持原生 TCP Socket，请使用“Z5 虚拟相机联调模式”或在 Android/iOS 上使用 Wi-Fi 直连。',
    ),
  );
}

Future<SimulatorHandle> startPlatformZ5Simulator() async {
  return SimulatorHandle(
    transport: InMemoryNikonZ5Transport(
      dataset: NikonZ5Dataset(compactPayloads: true),
      simulatedChunkDelay: const Duration(milliseconds: 25),
    ),
    stop: () async {},
  );
}

Future<String?> resolveTempFilePath(String filename) async => null;

Future<String?> saveBytesToTempAndGallery({
  required Uint8List bytes,
  required String filename,
  required String mimeType,
}) async {
  // On Web/sandboxed environments, bytes stay validated in memory.
  return null;
}
