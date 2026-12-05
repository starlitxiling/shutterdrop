import 'dart:async';

enum GuestDropServerEventType {
  pageVisited,
  photoDownloaded,
  expired,
}

enum CloudDropFailureReason {
  noCellularOrInternet,
  tlsOrProxyBlocked,
  timeout,
  serverRejected,
  unknown,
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

class GuestDropShareLink {
  const GuestDropShareLink({
    required this.filename,
    required this.url,
  });

  final String filename;
  final String url;
}

class CloudDropUploadException implements Exception {
  const CloudDropUploadException(
    this.message, {
    this.reason = CloudDropFailureReason.unknown,
  });

  final String message;
  final CloudDropFailureReason reason;

  @override
  String toString() => message;
}

class CloudDropUploadResult {
  const CloudDropUploadResult({
    required this.token,
    required this.shareUrl,
    required this.expiresAt,
    this.photoLinks = const <GuestDropShareLink>[],
    this.providerLabel = '5G 云快传',
  });

  final String token;
  final String shareUrl;
  final DateTime expiresAt;
  final List<GuestDropShareLink> photoLinks;
  final String providerLabel;
}
