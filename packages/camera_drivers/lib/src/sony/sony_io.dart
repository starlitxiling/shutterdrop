import 'dart:async';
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

Future<int> ioHttpStreamRequestHandler({
  required String method,
  required Uri uri,
  required FutureOr<void> Function(Uint8List chunk, int? contentLength) onChunk,
  CancelToken? cancelToken,
  Duration? chunkIdleTimeout,
}) async {
  final idleTimeout = chunkIdleTimeout ?? const Duration(seconds: 30);
  if (cancelToken?.isCancelled == true) {
    throw StateError('Download cancelled');
  }
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  var active = true;
  void Function()? onCancel;
  if (cancelToken != null) {
    onCancel = () {
      if (active) {
        try {
          client.close(force: true);
        } catch (_) {}
      }
    };
    cancelToken.addListener(onCancel);
  }
  try {
    final req = await client.openUrl(method, uri).timeout(idleTimeout);
    if (cancelToken?.isCancelled == true) {
      throw StateError('Download cancelled');
    }
    final resp = await req.close().timeout(idleTimeout);
    final statusCode = resp.statusCode;
    if (statusCode < 200 || statusCode >= 300) {
      try {
        await resp.drain<void>().timeout(const Duration(seconds: 5));
      } catch (_) {}
      return statusCode;
    }
    final contentLength = resp.contentLength > 0 ? resp.contentLength : null;
    final iter = StreamIterator<List<int>>(resp);
    var completedNormally = false;
    try {
      while (await iter.moveNext().timeout(idleTimeout)) {
        if (cancelToken?.isCancelled == true) {
          throw StateError('Download cancelled');
        }
        final raw = iter.current;
        if (raw.isEmpty) continue;
        final chunk = raw is Uint8List ? raw : Uint8List.fromList(raw);
        await onChunk(chunk, contentLength);
      }
      completedNormally = true;
    } finally {
      if (!completedNormally) {
        try {
          client.close(force: true);
        } catch (_) {}
      }
      try {
        await iter.cancel().timeout(const Duration(seconds: 1));
      } catch (_) {}
    }
    if (cancelToken?.isCancelled == true) {
      throw StateError('Download cancelled');
    }
    return statusCode;
  } catch (_) {
    if (cancelToken?.isCancelled == true) {
      throw StateError('Download cancelled');
    }
    rethrow;
  } finally {
    active = false;
    if (onCancel != null) {
      cancelToken?.removeListener(onCancel);
    }
    try {
      client.close(force: true);
    } catch (_) {}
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
    streamRequestHandler: ioHttpStreamRequestHandler,
    connectionKind: CameraConnectionKind.wifiHttp,
  );
  await session.connect();
  return session;
}
