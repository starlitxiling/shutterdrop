import 'dart:async';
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
  const chars = 'abcdefghjkmnpqrstuvwxyz23456789';
  final rng = Random();
  final token = List<String>.generate(
    6,
    (_) => chars[rng.nextInt(chars.length)],
  ).join();
  final host = (advertisedIp != null && advertisedIp.trim().isNotEmpty)
      ? advertisedIp.trim()
      : '172.20.10.1';
  return _StubGuestDropServerHandle(
    token: token,
    port: preferredPort,
    shareUrl: 'http://$host:$preferredPort/drop/$token',
    expiresAt: DateTime.now().add(Duration(minutes: ttlMinutes)),
  );
}

class _StubGuestDropServerHandle implements GuestDropServerHandle {
  _StubGuestDropServerHandle({
    required this.token,
    required this.port,
    required this.shareUrl,
    required this.expiresAt,
  });

  final StreamController<GuestDropServerEvent> _events =
      StreamController<GuestDropServerEvent>.broadcast();
  bool _closed = false;

  @override
  final String token;

  @override
  final String shareUrl;

  @override
  final int port;

  @override
  final DateTime expiresAt;

  @override
  Stream<GuestDropServerEvent> get events => _events.stream;

  @override
  bool get isClosed => _closed;

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _events.close();
  }
}
