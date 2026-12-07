import 'dart:typed_data';

import 'package:camera_core/io.dart';

import '../common/ptp_camera_session.dart';
import '../common/virtual_ptpip_server.dart';
import 'nikon_driver.dart';

class NikonZ5PtpIpServer extends VirtualPtpIpServer {
  NikonZ5PtpIpServer({
    super.host,
    super.port,
    super.chunkSize,
    super.disablePropList,
    super.disableLargeThumb,
    super.dropConnectionAfterDataChunks,
    bool compactPayloads = true,
  }) : super(
          catalog: buildNikonZ5Catalog(compactPayloads: compactPayloads),
        );
}

Future<PtpCameraSession> connectNikonWifi({
  required String host,
  int port = CameraProtocolConstants.defaultPtpIpPort,
  String? clientName,
  Uint8List? clientGuid,
}) async {
  final effectiveName = (clientName != null && clientName.trim().isNotEmpty)
      ? clientName.trim()
      : 'ShutterDrop';
  final transport = PtpIpTransport(
    host: host,
    port: port,
    clientName: effectiveName,
    clientGuid: clientGuid,
  );
  final session = createNikonPtpIpSession(
    transport,
    connectionKind: CameraConnectionKind.wifiPtpIp,
  );
  await session.connect();
  return session;
}
