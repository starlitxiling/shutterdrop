import 'dart:io';

import 'package:camera_core/camera_core.dart';

import '../common/virtual_camera_catalog.dart';
import '../sony/sony_io.dart';
import 'canon_ccapi_session.dart';
import 'canon_r5_driver.dart';

class CanonCcapiSimulatorServer {
  CanonCcapiSimulatorServer({
    VirtualCameraCatalog? catalog,
    this.host = '127.0.0.1',
    this.port = 0,
  }) : catalog = catalog ?? buildCanonR5Catalog(compactPayloads: true);

  final VirtualCameraCatalog catalog;
  final String host;
  final int port;
  HttpServer? _server;

  int get boundPort => _server?.port ?? port;

  Future<void> start() async {
    _server = await HttpServer.bind(host, port);
    _server!.listen((req) async {
      final res = handleCanonCcapiMockRequest(
        catalog,
        method: req.method,
        uri: req.uri,
      );
      req.response.statusCode = res.statusCode;
      req.response.add(res.body);
      await req.response.close();
    });
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }
}

Future<CanonCcapiSession> connectCanonCcapiWifi({
  required String host,
  int port = CameraProtocolConstants.defaultCcapiPort,
}) async {
  final session = CanonCcapiSession(
    baseUri: Uri.parse('http://$host:$port/'),
    requestHandler: ioHttpRequestHandler,
    streamRequestHandler: ioHttpStreamRequestHandler,
    connectionKind: CameraConnectionKind.wifiHttp,
  );
  await session.connect();
  return session;
}
