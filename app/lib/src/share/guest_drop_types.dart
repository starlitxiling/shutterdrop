import 'dart:async';

enum GuestDropServerEventType {
  pageVisited,
  photoDownloaded,
  expired,
}

class GuestDropServerEvent {
  const GuestDropServerEvent({
    required this.type,
    this.photoId,
  });

  final GuestDropServerEventType type;
  final String? photoId;
}

abstract class GuestDropServerHandle {
  String get token;
  String get shareUrl;
  int get port;
  DateTime get expiresAt;
  Stream<GuestDropServerEvent> get events;
  bool get isClosed;

  Future<void> close();
}

class CloudDropUploadResult {
  const CloudDropUploadResult({
    required this.token,
    required this.shareUrl,
    required this.expiresAt,
  });

  final String token;
  final String shareUrl;
  final DateTime expiresAt;
}
