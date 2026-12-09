import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:camera_core/camera_core.dart';

import 'guest_drop_types.dart';

Future<GuestDropServerHandle> startPlatformGuestDropServer({
  required List<GuestDropPhoto> photos,
  required PhotographerCard photographerCard,
  required int ttlMinutes,
  String? advertisedIp,
  int preferredPort = 8788,
}) async {
  final token = _randomToken();
  final expiresAt = DateTime.now().add(Duration(minutes: ttlMinutes));
  HttpServer server;
  try {
    server = await HttpServer.bind(InternetAddress.anyIPv4, preferredPort);
  } catch (_) {
    server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
  }

  final host = (advertisedIp != null &&
          advertisedIp.trim().isNotEmpty &&
          advertisedIp != '0.0.0.0')
      ? advertisedIp.trim()
      : '127.0.0.1';

  return _IoGuestDropServerHandle(
    server: server,
    token: token,
    shareUrl: 'http://$host:${server.port}/drop/$token',
    expiresAt: expiresAt,
    photos: photos,
    photographerCard: photographerCard,
  );
}

String _randomToken() {
  const chars = 'abcdefghjkmnpqrstuvwxyz23456789';
  final rng = Random.secure();
  return List<String>.generate(
    6,
    (_) => chars[rng.nextInt(chars.length)],
  ).join();
}

class _IoGuestDropServerHandle implements GuestDropServerHandle {
  _IoGuestDropServerHandle({
    required HttpServer server,
    required this.token,
    required this.shareUrl,
    required this.expiresAt,
    required List<GuestDropPhoto> photos,
    required PhotographerCard photographerCard,
  })  : _server = server,
        _photosById = <String, GuestDropPhoto>{for (final p in photos) p.id: p},
        _photos = List<GuestDropPhoto>.unmodifiable(photos),
        _photographerCard = photographerCard {
    _sub = _server.listen(_handleRequest);
    final ttl = expiresAt.difference(DateTime.now());
    _expiryTimer = Timer(ttl.isNegative ? Duration.zero : ttl, () async {
      if (!_closed && !_events.isClosed) {
        _events.add(
          const GuestDropServerEvent(type: GuestDropServerEventType.expired),
        );
      }
      await close();
    });
  }

  final HttpServer _server;
  final Map<String, GuestDropPhoto> _photosById;
  final List<GuestDropPhoto> _photos;
  final PhotographerCard _photographerCard;
  final StreamController<GuestDropServerEvent> _events =
      StreamController<GuestDropServerEvent>.broadcast();

  late final StreamSubscription<HttpRequest> _sub;
  late final Timer _expiryTimer;
  bool _closed = false;

  @override
  final String token;

  @override
  final String shareUrl;

  @override
  int get port => _server.port;

  @override
  final DateTime expiresAt;

  @override
  Stream<GuestDropServerEvent> get events => _events.stream;

  @override
  bool get isClosed => _closed;

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    final isHead = req.method.toUpperCase() == 'HEAD';
    try {
      res.headers.set('Cache-Control', 'no-store, max-age=0');
      res.headers.set('X-Robots-Tag', 'noindex, nofollow');

      if (_closed || DateTime.now().isAfter(expiresAt)) {
        final expiredBytes = utf8.encode(
          '<!doctype html><meta charset="utf-8"><title>已失效</title>'
          '<body style="background:#0d0f13;color:#f4f6fa;font-family:sans-serif;padding:24px;">'
          '<h3>取图链接已过期或被摄影师关闭</h3></body>',
        );
        res.statusCode = HttpStatus.gone;
        res.headers.contentType = ContentType.html;
        res.headers.set(
          HttpHeaders.contentLengthHeader,
          expiredBytes.length.toString(),
        );
        if (!isHead) {
          res.add(expiredBytes);
        }
        await res.close();
        return;
      }

      final segments =
          req.uri.pathSegments.where((s) => s.isNotEmpty).toList(growable: false);

      if (segments.isEmpty) {
        res.statusCode = HttpStatus.found;
        res.headers.set(HttpHeaders.locationHeader, '/drop/$token');
        await res.close();
        return;
      }

      if (segments.length == 2 &&
          segments[0] == 'drop' &&
          segments[1] == token) {
        final html = GuestDropHtmlBuilder.buildPickupPageHtml(
          token: token,
          photos: _photos,
          expiresAt: expiresAt,
          photographerCard: _photographerCard,
        );
        final htmlBytes = utf8.encode(html);
        res.statusCode = HttpStatus.ok;
        res.headers.contentType = ContentType.html;
        res.headers.set(
          HttpHeaders.contentLengthHeader,
          htmlBytes.length.toString(),
        );
        if (!isHead) {
          res.add(htmlBytes);
          if (!_events.isClosed) {
            _events.add(
              const GuestDropServerEvent(
                type: GuestDropServerEventType.pageVisited,
              ),
            );
          }
        }
        await res.close();
        return;
      }

      if (segments.length == 4 &&
          segments[0] == 'drop' &&
          segments[1] == token &&
          segments[2] == 'file') {
        final photo = _photosById[segments[3]];
        if (photo == null) {
          res.statusCode = HttpStatus.notFound;
          if (!isHead) {
            res.write('Not found');
          }
          await res.close();
          return;
        }
        final diskFile = photo.hasDiskFile ? File(photo.filePath!) : null;
        final hasValidDiskFile = diskFile != null && await diskFile.exists();
        final contentLength = hasValidDiskFile
            ? await diskFile.length()
            : photo.bytes.length;
        res.statusCode = HttpStatus.ok;
        res.headers.contentType = ContentType.parse(photo.mimeType);
        res.headers.set('Content-Length', contentLength.toString());
        if (req.uri.queryParameters['dl'] == '1') {
          final safeName = Uri.encodeComponent(photo.filename);
          res.headers.set(
            'Content-Disposition',
            'attachment; filename*=UTF-8\'\'$safeName',
          );
          if (!isHead && !_events.isClosed) {
            _events.add(
              GuestDropServerEvent(
                type: GuestDropServerEventType.photoDownloaded,
                photoId: photo.id,
              ),
            );
          }
        }
        if (!isHead) {
          if (hasValidDiskFile) {
            await res.addStream(diskFile.openRead());
          } else {
            res.add(photo.bytes);
          }
        }
        await res.close();
        return;
      }

      res.statusCode = HttpStatus.notFound;
      if (!isHead) {
        res.write('Not found');
      }
      await res.close();
    } catch (_) {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _expiryTimer.cancel();
    await _server.close(force: true);
    await _sub.cancel();
    await _events.close();
  }
}
