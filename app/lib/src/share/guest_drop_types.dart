import 'dart:async';

import 'package:camera_core/camera_core.dart';

enum GuestDropServerEventType {
  pageVisited,
  photoDownloaded,
  expired,
}

enum GuestDropStage {
  idle,
  preparing,
  switchingNetwork,
  openingHotspot,
  needsHotspotPermission,
  uploading,
  ready,
}

enum GuestDropPhotoUploadStatus {
  pending,
  uploading,
  ready,
  failed,
}

class GuestDropPhotoSlot {
  const GuestDropPhotoSlot({
    required this.index,
    required this.filename,
    this.photo,
    this.status = GuestDropPhotoUploadStatus.pending,
    this.progress = 0.0,
    this.shareUrl,
    this.errorMessage,
  });

  final int index;
  final String filename;
  final GuestDropPhoto? photo;
  final GuestDropPhotoUploadStatus status;
  final double progress;
  final String? shareUrl;
  final String? errorMessage;

  GuestDropPhotoSlot copyWith({
    GuestDropPhoto? photo,
    GuestDropPhotoUploadStatus? status,
    double? progress,
    String? shareUrl,
    String? errorMessage,
    bool clearError = false,
  }) {
    return GuestDropPhotoSlot(
      index: index,
      filename: filename,
      photo: photo ?? this.photo,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      shareUrl: shareUrl ?? this.shareUrl,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

enum CloudDropFailureReason {
  noCellularOrInternet,
  tlsOrProxyBlocked,
  timeout,
  serverRejected,
  cancelled,
  unknown,
}

class CloudDropUploadProgress {
  const CloudDropUploadProgress({
    required this.completedPhotos,
    required this.totalPhotos,
    required this.uploadedBytes,
    required this.totalBytes,
    this.activeProviderName,
  });

  final int completedPhotos;
  final int totalPhotos;
  final int uploadedBytes;
  final int totalBytes;
  final String? activeProviderName;

  double get fraction {
    if (totalBytes > 0) {
      return (uploadedBytes / totalBytes).clamp(0.0, 1.0);
    }
    if (totalPhotos > 0) {
      return (completedPhotos / totalPhotos).clamp(0.0, 1.0);
    }
    return 0.0;
  }
}

typedef CloudDropProgressCallback = void Function(
  CloudDropUploadProgress progress,
);

/// Cooperative cancellation token that immediately aborts active HTTP clients
/// and in-flight preparation loops when the user taps cancel.
class CloudDropCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void addListener(void Function() listener) {
    if (_cancelled) {
      try {
        listener();
      } catch (_) {}
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final copy = List<void Function()>.from(_listeners);
    _listeners.clear();
    for (final fn in copy) {
      try {
        fn();
      } catch (_) {}
    }
  }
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
    this.providerName,
    this.viaProxyFallback = false,
  });

  final String token;
  final String shareUrl;
  final DateTime expiresAt;
  final List<GuestDropShareLink> photoLinks;
  final String providerLabel;
  final String? providerName;
  final bool viaProxyFallback;
}
