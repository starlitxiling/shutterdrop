import 'dart:io';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

import '../common/virtual_camera_catalog.dart';
import 'sony_a7rv_driver.dart';
import 'sony_http_session.dart';

Future<({int statusCode, Uint8List body})> ioHttpRequestHandler({
  required String method,
  required Uri uri,
  Uint8List? body,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await client.openUrl(method, uri);
    if (body != null && body.isNotEmpty) {
      req.headers.contentType = ContentType.json;
      req.add(body);
    }
    final resp = await req.close();
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in resp) {
      bytes.add(chunk);
    }
    return (statusCode: resp.statusCode, body: bytes.takeBytes());
  } finally {
    client.close();
  }
}

class SonyHttpSimulatorServer {
  SonyHttpSimulatorServer({
    VirtualCameraCatalog? catalog,
    this.host = '127.0.0.1',
    this.port = 0,
  }) : catalog = catalog ?? buildSonyA7RVCatalog(compactPayloads: true);

  final VirtualCameraCatalog catalog;
  final String host;
  final int port;
  HttpServer? _server;

  int get boundPort => _server?.port ?? port;

  Future<void> start() async {
    _server = await HttpServer.bind(host, port);
    _server!.listen((req) async {
      final bodyBuilder = BytesBuilder(copy: false);
      await for (final chunk in req) {
        bodyBuilder.add(chunk);
      }
      final result = handleSonyMockHttpRequest(
        catalog,
        method: req.method,
        uri: req.uri,
        body: bodyBuilder.takeBytes(),
      );
      req.response.statusCode = result.statusCode;
      req.response.add(result.body);
      await req.response.close();
    });
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }
}

Future<SonyHttpSession> connectSonyHttpWifi({
  required String host,
  int port = CameraProtocolConstants.defaultSonyHttpPort,
}) async {
  final session = SonyHttpSession(
    baseUri: Uri.parse('http://$host:$port/'),
    requestHandler: ioHttpRequestHandler,
    connectionKind: CameraConnectionKind.wifiHttp,
  );
  await session.connect();
  return session;
}
