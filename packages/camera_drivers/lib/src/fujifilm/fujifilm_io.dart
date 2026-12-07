import 'dart:typed_data';

import 'package:camera_core/io.dart';

import '../common/ptp_camera_session.dart';
import '../common/virtual_ptpip_server.dart';
import 'fujifilm_ptpip_session.dart';
import 'fujifilm_xt5_driver.dart';

class Fujifilm55740SimulatorServer extends VirtualPtpIpServer {
  Fujifilm55740SimulatorServer({
    super.host,
    super.port = 0,
    super.chunkSize,
    bool compactPayloads = true,
  }) : super(
          catalog: buildFujifilmXT5Catalog(compactPayloads: compactPayloads),
        );
}

Future<PtpCameraSession> connectFujifilmWifi({
  required String host,
  int port = CameraProtocolConstants.fujifilmPtpIpPort,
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
  final session = createFujifilmPtpIpSession(
    transport,
    connectionKind: CameraConnectionKind.wifiPtpIp,
  );
  await session.connect();
  return session;
}
