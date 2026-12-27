import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../share/cloud_drop_uploader.dart';
import '../share/exif_watermark_renderer.dart';
import '../share/guest_drop_disk_cache.dart';
import '../share/guest_drop_server.dart';
import 'camera_session_controller.dart';
import 'filter_library_controller.dart';
import 'platform_bridge.dart';

typedef GuestDropLanStarter = Future<GuestDropServerHandle> Function({
  required List<GuestDropPhoto> photos,
  required PhotographerCard photographerCard,
  required int ttlMinutes,
  String? advertisedIp,
});

typedef CloudDropUploader = Future<CloudDropUploadResult> Function({
  required String relayBaseUrl,
  required List<GuestDropPhoto> photos,
  required PhotographerCard photographerCard,
  required int ttlMinutes,
});

typedef ProgressiveCloudDropUploader = Future<CloudDropUploadResult> Function({
  required String relayBaseUrl,
  required List<GuestDropPhoto> photos,
  required PhotographerCard photographerCard,
  required int ttlMinutes,
  CloudDropCancelToken? cancelToken,
  CloudDropProgressCallback? onProgress,
  void Function(int index, double fraction)? onPhotoProgress,
  void Function(
    int index,
    GuestDropShareLink link,
    String providerLabel,
    int ttlMinutes,
  )? onPhotoReady,
  void Function(int index, CloudDropUploadException error)? onPhotoFailed,
});

/// Orchestrates zero-WeChat face-to-face Guest Drop sharing over either:
/// 1. Zero-config 5G Ephemeral HTTPS Relay (`GuestDropMode.cloudRelay`, default)
/// 2. Offline LAN / Phone Hotspot HTTP direct pickup (`GuestDropMode.lanHotspot`)
class GuestDropController extends ChangeNotifier {
  GuestDropController({
    ShutterDropNative? native,
    GuestDropLanStarter? lanServerStarter,
    CloudDropUploader? cloudUploader,
    ProgressiveCloudDropUploader? progressiveCloudUploader,
  })  : _native = native ?? ShutterDropNative.instance,
        _lanServerStarter = lanServerStarter ?? startPlatformGuestDropServer,
        _hasCustomLanStarter = lanServerStarter != null,
        _customCloudUploader = cloudUploader,
        _progressiveCloudUploader = progressiveCloudUploader;

  static const _settingsKey = 'shutterdrop_guest_drop_settings_v1';
  static const int maxCellularCloudDropBytes = 60 * 1024 * 1024;
  static const int cloudDeliveryMaxEdgePx = 2048;
  static const int cloudDeliveryJpegQuality = 88;
  static const int cloudHd4kMaxEdgePx = 4096;
  static const int cloudHd4kJpegQuality = 92;
  static const int cloudSkipReencodeMaxBytes = 550 * 1024;

  final ShutterDropNative _native;
  final GuestDropLanStarter _lanServerStarter;
  final bool _hasCustomLanStarter;
  final CloudDropUploader? _customCloudUploader;
  final ProgressiveCloudDropUploader? _progressiveCloudUploader;

  GuestDropMode _mode = GuestDropMode.cloudRelay;
  int _ttlMinutes = 30;
  WatermarkStyle _watermarkStyle = WatermarkStyle.none;
  GuestDropQuality _defaultQuality = GuestDropQuality.fast2k;
  PhotographerCard _photographerCard = const PhotographerCard();
  String _hotspotSsid = '';
  String _hotspotPassword = '';
  String _cloudRelayUrl = '';
  bool _hasShownCardSetupPrompt = false;
  int? _lohsUnsupportedSdk;
  int _currentAndroidSdk = 0;

  // Per-session overrides (Opus §1 & §4.3 — affect ONLY this drop, never overwrite defaults)
  bool? _sessionIncludeCardOverride;
  GuestDropQuality? _sessionQualityOverride;
  WatermarkStyle? _sessionWatermarkStyleOverride;
  GuestDropQuality? _savedCloudQualityBeforeLan;

  bool _isBusy = false;
  GuestDropStage _stage = GuestDropStage.idle;
  int _preparingIndex = 0;
  int _preparingTotal = 0;
  int _uploadCompletedCount = 0;
  int _uploadTotalCount = 0;
  int _uploadedBytes = 0;
  int _totalUploadBytes = 0;
  DateTime? _uploadStartedAt;
  bool _lastRequireCellularRoute = false;
  bool _isOver5gOriginalLimitError = false;
  bool _viaProxyFallbackWarning = false;
  bool _wasCameraConnectedBeforeHotspot = false;
  bool _isUsingLocalOnlyHotspot = false;
  bool _hotspotStoppedUnexpectedly = false;
  bool _lohsNeedsLocationService = false;
  String? _hotspotFallbackReason;
  String _activeHotspotSsid = '';
  String _activeHotspotPassphrase = '';
  String? _activeDiskSessionId;
  CloudDropCancelToken? _activeCancelToken;
  StreamSubscription<NativeEvent>? _nativeEventSub;
  List<GuestDropPhotoSlot> _photoSlots = const <GuestDropPhotoSlot>[];
  bool _loaded = false;
  bool _disposed = false;
  bool _showWifiQr = false;
  String? _lastError;
  CloudDropFailureReason? _lastFailureReason;
  bool _vpnActiveOnFailure = false;
  String? _statusNote;
  String? _localNetworkWarning;

  GuestDropServerHandle? _lanServer;
  StreamSubscription<GuestDropServerEvent>? _serverSub;
  CloudDropUploadResult? _cloudSession;

  List<GuestDropPhoto> _activePhotos = const <GuestDropPhoto>[];
  List<GuestDropPhoto> _pendingFallbackPhotos = const <GuestDropPhoto>[];
  List<GuestDropShareLink> _activePhotoLinks = const <GuestDropShareLink>[];
  int _activePhotoLinkIndex = 0;
  String? _activeToken;
  String? _activeShareUrl;
  DateTime? _expiresAt;
  GuestDropMode? _activeSessionMode;
  int _visitorCount = 0;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  GuestDropMode get mode => _mode;
  int get ttlMinutes => _ttlMinutes;
  WatermarkStyle get watermarkStyle => _watermarkStyle;
  WatermarkStyle get effectiveWatermarkStyle =>
      _sessionWatermarkStyleOverride ?? _watermarkStyle;
  bool get hasSessionWatermarkOverride =>
      _sessionWatermarkStyleOverride != null;
  GuestDropQuality get defaultQuality => _defaultQuality;
  GuestDropQuality get effectiveQuality {
    final raw = _sessionQualityOverride ?? _defaultQuality;
    if (_mode == GuestDropMode.lanHotspot && raw == GuestDropQuality.fast2k) {
      return GuestDropQuality.hd4k;
    }
    return raw;
  }

  /// Legacy compatibility getters forwarding to [GuestDropQuality.original].
  bool get sendOriginalRaw => _defaultQuality == GuestDropQuality.original;
  bool get effectiveSendOriginalRaw =>
      effectiveQuality == GuestDropQuality.original;

  bool get isOver5gOriginalLimitError => _isOver5gOriginalLimitError;
  bool get viaProxyFallbackWarning => _viaProxyFallbackWarning;
  bool get wasCameraConnectedBeforeHotspot => _wasCameraConnectedBeforeHotspot;
  bool get isUsingLocalOnlyHotspot => _isUsingLocalOnlyHotspot;
  bool get hotspotStoppedUnexpectedly => _hotspotStoppedUnexpectedly;
  bool get lohsNeedsLocationService => _lohsNeedsLocationService;
  String? get hotspotFallbackReason => _hotspotFallbackReason;
  bool get isLohsMarkedUnsupported =>
      _lohsUnsupportedSdk != null &&
      (_currentAndroidSdk <= 0 || _lohsUnsupportedSdk == _currentAndroidSdk);
  bool get hasPendingFallbackPhotos => _pendingFallbackPhotos.isNotEmpty;

  String get displayHotspotSsid =>
      _activeHotspotSsid.isNotEmpty ? _activeHotspotSsid : _hotspotSsid.trim();
  String get displayHotspotPassword => _activeHotspotSsid.isNotEmpty
      ? _activeHotspotPassphrase
      : _hotspotPassword;

  /// Accurate photo-paper right-top badge per Opus v0.5.2 §1.
  String formatQualityBadge(
    int photoCount, {
    String? singleFileExt,
  }) {
    final isLan = (_activeSessionMode ?? _mode) == GuestDropMode.lanHotspot;
    final q = effectiveQuality;
    if (q == GuestDropQuality.original) {
      if (photoCount == 1 && singleFileExt != null && singleFileExt.isNotEmpty) {
        return '原片 · ${singleFileExt.toUpperCase()}';
      }
      return '$photoCount 张 · 原片';
    }
    if (isLan) {
      return '$photoCount 张 · 高清原图';
    }
    return '$photoCount 张 · ${q.cloudLabel}';
  }

  static int estimateOriginalBatchBytes(List<CameraMediaItem> items) =>
      items.fold<int>(0, (sum, m) => sum + m.sizeBytes);

  static bool exceeds5gOriginalLimit(List<CameraMediaItem> items) =>
      estimateOriginalBatchBytes(items) > maxCellularCloudDropBytes;

  static String format5gOverLimitMessage(List<CameraMediaItem> items) {
    final mb = (estimateOriginalBatchBytes(items) / (1024 * 1024)).round();
    return '所选 ${items.length} 张原片约 $mb MB，超过 5G 单次 60 MB 上限';
  }
  PhotographerCard get photographerCard => _photographerCard;
  bool get effectiveIncludeCard =>
      _sessionIncludeCardOverride ?? _photographerCard.enabled;
  PhotographerCard get effectivePhotographerCard =>
      _photographerCard.copyWith(enabled: effectiveIncludeCard);
  bool get hasShownCardSetupPrompt => _hasShownCardSetupPrompt;
  String get hotspotSsid => _hotspotSsid;
  String get hotspotPassword => _hotspotPassword;
  String get cloudRelayUrl => _cloudRelayUrl;
  bool get isBuiltInCloudRelay =>
      (_activeSessionMode ?? _mode) == GuestDropMode.cloudRelay &&
      _cloudRelayUrl.trim().isEmpty;

  bool get isBusy => _isBusy;
  GuestDropStage get stage => _stage;
  int get preparingIndex => _preparingIndex;
  int get preparingTotal => _preparingTotal;
  int get uploadCompletedCount => _uploadCompletedCount;
  int get uploadTotalCount => _uploadTotalCount;
  int get uploadedBytes => _uploadedBytes;
  int get totalUploadBytes => _totalUploadBytes;
  DateTime? get uploadStartedAt => _uploadStartedAt;
  List<GuestDropPhotoSlot> get photoSlots =>
      List<GuestDropPhotoSlot>.unmodifiable(_photoSlots);
  int get readyPhotoCount => _photoSlots
      .where((s) => s.status == GuestDropPhotoUploadStatus.ready)
      .length;
  bool get isUploadingRemaining =>
      hasActiveSession &&
      _isBusy &&
      _photoSlots.any(
        (s) =>
            s.status == GuestDropPhotoUploadStatus.uploading ||
            s.status == GuestDropPhotoUploadStatus.pending,
      );
  bool get isSessionExpired =>
      _activeShareUrl != null &&
      _expiresAt != null &&
      !DateTime.now().isBefore(_expiresAt!);
  bool get isPreparing =>
      _isBusy && _stage == GuestDropStage.preparing && _preparingTotal > 0;
  bool get isUploading => _isBusy && _stage == GuestDropStage.uploading;
  bool get hasActiveSession =>
      _activeShareUrl != null &&
      _expiresAt != null &&
      DateTime.now().isBefore(_expiresAt!);

  double get progressFraction {
    if (hasActiveSession && !_isBusy) return 1.0;
    if (!_isBusy) return 0.0;
    switch (_stage) {
      case GuestDropStage.idle:
        return 0.0;
      case GuestDropStage.preparing:
        if (_preparingTotal <= 0) return 0.08;
        final prepRatio = (_preparingIndex / _preparingTotal).clamp(0.0, 1.0);
        return (0.05 + prepRatio * 0.30).clamp(0.05, 0.35);
      case GuestDropStage.switchingNetwork:
        return 0.38;
      case GuestDropStage.openingHotspot:
        return 0.68;
      case GuestDropStage.needsHotspotPermission:
        return 0.50;
      case GuestDropStage.uploading:
        final upRatio = _totalUploadBytes > 0
            ? (_uploadedBytes / _totalUploadBytes).clamp(0.0, 1.0)
            : (_uploadTotalCount > 0
                ? (_uploadCompletedCount / _uploadTotalCount).clamp(0.0, 1.0)
                : 0.0);
        return (0.40 + upRatio * 0.56).clamp(0.40, 0.96);
      case GuestDropStage.ready:
        return 1.0;
    }
  }

  String get progressHeadline {
    switch (_stage) {
      case GuestDropStage.preparing:
        if (_preparingTotal > 0) {
          return '正在优化第 $_preparingIndex/$_preparingTotal 张…';
        }
        return '正在准备照片…';
      case GuestDropStage.switchingNetwork:
        return '正在借用 5G 网络上传…';
      case GuestDropStage.openingHotspot:
        return '正在开启临时热点…';
      case GuestDropStage.needsHotspotPermission:
        return '需要授权开启临时热点';
      case GuestDropStage.uploading:
        final pct = (_totalUploadBytes > 0
                ? (_uploadedBytes * 100 / _totalUploadBytes).round()
                : (_uploadTotalCount > 0
                    ? (_uploadCompletedCount * 100 / _uploadTotalCount).round()
                    : 0))
            .clamp(0, 99);
        final sizeText = _totalUploadBytes > 0
            ? _formatCompactBytes(_totalUploadBytes)
            : '';
        if (sizeText.isNotEmpty) {
          return '正在生成取图码 · $sizeText · $pct%';
        }
        return '正在上传 $_uploadCompletedCount/$_uploadTotalCount 张…';
      case GuestDropStage.ready:
        return '取图码已就绪';
      case GuestDropStage.idle:
        return '正在生成取图码…';
    }
  }

  String get activeDeliveryTotalSizeLabel {
    final total =
        _activePhotos.fold<int>(0, (sum, p) => sum + p.effectiveByteLength);
    return _formatCompactBytes(total);
  }

  static String _formatCompactBytes(int bytes) {
    if (bytes <= 0) return '0 KB';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).round()} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  void cancelPendingDrop() {
    final token = _activeCancelToken;
    if (token != null && !token.isCancelled) {
      token.cancel();
    }
  }
  Duration get remainingDuration {
    final exp = _expiresAt;
    if (exp == null) return Duration.zero;
    final diff = exp.difference(DateTime.now());
    return diff.isNegative ? Duration.zero : diff;
  }

  String get formattedRemainingCountdown {
    final d = remainingDuration;
    final mins = d.inMinutes.clamp(0, 999);
    final secs = d.inSeconds % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }
  bool get showWifiQr => _showWifiQr;
  String? get lastError => _lastError;
  CloudDropFailureReason? get lastFailureReason => _lastFailureReason;
  bool get vpnActiveOnFailure => _vpnActiveOnFailure;
  String? get statusNote => _statusNote;
  String? get localNetworkWarning => _localNetworkWarning;

  List<GuestDropPhoto> get activePhotos =>
      List<GuestDropPhoto>.unmodifiable(_activePhotos);
  List<GuestDropShareLink> get activePhotoLinks =>
      List<GuestDropShareLink>.unmodifiable(_activePhotoLinks);
  int get activePhotoLinkIndex => _activePhotoLinkIndex;
  String? get activeToken => _activeToken;
  String? get activeShareUrl => _activeShareUrl;
  DateTime? get expiresAt => _expiresAt;
  GuestDropMode? get activeSessionMode => _activeSessionMode;
  int get visitorCount => _visitorCount;
  int get totalDownloadCount =>
      _activePhotos.fold<int>(0, (sum, p) => sum + p.downloadCount);

  String get wifiJoinPayload {
    final ssid = displayHotspotSsid;
    final pass = displayHotspotPassword;
    return QrCodeMatrix.buildWifiPayload(
      ssid: ssid.isEmpty ? 'ShutterDrop_AP' : ssid,
      password: pass,
      authType: pass.isEmpty ? 'nopass' : 'WPA',
    );
  }

  String? get activeQrPayload {
    if (!hasActiveSession) return null;
    if (_activeSessionMode == GuestDropMode.lanHotspot && _showWifiQr) {
      return wifiJoinPayload;
    }
    if (_photoSlots.isNotEmpty &&
        _activePhotoLinkIndex >= 0 &&
        _activePhotoLinkIndex < _photoSlots.length) {
      final slotUrl = _photoSlots[_activePhotoLinkIndex].shareUrl;
      return (slotUrl != null && slotUrl.isNotEmpty) ? slotUrl : null;
    }
    if (_activePhotoLinks.length > 1 &&
        _activePhotoLinkIndex >= 0 &&
        _activePhotoLinkIndex < _activePhotoLinks.length) {
      return _activePhotoLinks[_activePhotoLinkIndex].url;
    }
    return _activeShareUrl;
  }

  void selectActivePhotoLink(int index) {
    final len = _photoSlots.isNotEmpty
        ? _photoSlots.length
        : _activePhotoLinks.length;
    if (len == 0) return;
    final clamped = index.clamp(0, len - 1);
    if (clamped == _activePhotoLinkIndex) return;
    _activePhotoLinkIndex = clamped;
    _safeNotify();
  }

  Future<void> refreshNetworkHealth({bool isOnCameraWifi = false}) async {
    if (kIsWeb) {
      if (_localNetworkWarning != null) {
        _localNetworkWarning = null;
        _safeNotify();
      }
      return;
    }

    String? ip;
    String? kind;
    try {
      final info = await _native.getLocalNetworkInfo();
      ip = info.ip?.trim();
      kind = info.kind.trim().toLowerCase();
    } on PlatformException catch (e) {
      debugPrint('ShutterDrop getLocalNetworkInfo failed: $e');
    }

    if (ip == null || ip.isEmpty) {
      try {
        ip = (await _native.getLocalIpAddress())?.trim();
      } on Object catch (e) {
        debugPrint('ShutterDrop getLocalIpAddress fallback failed: $e');
      }
    }

    String? nextWarning;
    if (isOnCameraWifi) {
      nextWarning =
          '当前手机正连着相机 Wi-Fi，路人扫码无法直连本机；建议改用「5G 扫码快传」或先开启手机个人热点。';
    } else if (kind == 'cellular' || _isCgnatIp(ip)) {
      final ipNote = (ip != null && ip.isNotEmpty) ? '（运营商内网 $ip）' : '';
      nextWarning =
          '当前处于蜂窝移动网络$ipNote，路人无法访问局域网 IP；建议改用「5G 扫码快传」或先打开手机个人热点。';
    } else if (ip == null ||
        ip.isEmpty ||
        ip == '127.0.0.1' ||
        ip == '0.0.0.0') {
      nextWarning =
          '未检测到可用的局域网/热点 IP；请先打开手机个人热点或连接同一 Wi-Fi，或直接改用「5G 扫码快传」。';
    }

    if (_localNetworkWarning != nextWarning) {
      _localNetworkWarning = nextWarning;
      _safeNotify();
    }
  }

  Future<bool> openHotspotSettings() async {
    if (kIsWeb) return false;
    try {
      final opened = await _native.openHotspotSettings();
      if (opened) return true;
    } on PlatformException catch (e) {
      debugPrint('ShutterDrop openHotspotSettings failed: $e');
    }
    return _native.openWifiSettingsPanel();
  }

  static bool _isCgnatIp(String? ip) {
    if (ip == null || ip.isEmpty) return false;
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final p0 = int.tryParse(parts[0]);
    final p1 = int.tryParse(parts[1]);
    if (p0 == null || p1 == null) return false;
    return p0 == 100 && p1 >= 64 && p1 <= 127;
  }

  Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    if (!kIsWeb) {
      unawaited(pruneStaleGuestDropSessionDirs());
      _nativeEventSub ??= _native.nativeEvents.listen((event) {
        if (event.type == 'hotspot_stopped' && _isUsingLocalOnlyHotspot) {
          _isUsingLocalOnlyHotspot = false;
          _hotspotStoppedUnexpectedly = true;
          _statusNote = '系统已关闭临时热点，请重新开启或改用 5G 快传';
          _safeNotify();
        }
      });
    }
    try {
      final rawList = await _native.getStringList(_settingsKey);
      if (rawList.isNotEmpty) {
        final decoded = jsonDecode(rawList.first);
        if (decoded is Map<String, Object?> || decoded is Map) {
          final map = Map<String, Object?>.from(decoded as Map);
          if (map['hotspotSsid'] != null) {
            final loadedSsid = map['hotspotSsid'].toString();
            _hotspotSsid =
                loadedSsid == 'ShutterDrop_AP' ? '' : loadedSsid;
          }
          if (map['hotspotPassword'] != null) {
            _hotspotPassword = map['hotspotPassword'].toString();
          }
          if (map['cloudRelayUrl'] != null) {
            _cloudRelayUrl = map['cloudRelayUrl'].toString();
          }
          if (map['ttlMinutes'] is num) {
            _ttlMinutes = (map['ttlMinutes'] as num).toInt().clamp(1, 180);
          }
          if (map['defaultQuality'] != null) {
            _defaultQuality =
                GuestDropQuality.fromId(map['defaultQuality'].toString());
          } else if (map['sendOriginalRaw'] == true) {
            _defaultQuality = GuestDropQuality.original;
          }
          if (map['hasShownCardSetupPrompt'] is bool) {
            _hasShownCardSetupPrompt = map['hasShownCardSetupPrompt'] as bool;
          }
          if (map['lohsUnsupportedSdk'] is num) {
            _lohsUnsupportedSdk = (map['lohsUnsupportedSdk'] as num).toInt();
          }
          if (map['photographerCard'] is Map) {
            _photographerCard = PhotographerCard.fromJson(
              Map<String, Object?>.from(map['photographerCard'] as Map),
            );
          }
        }
      }
    } catch (_) {
      // Safe fallback on Web or tests.
    }
  }

  void setMode(GuestDropMode mode) {
    if (_mode == mode) return;
    if (mode == GuestDropMode.lanHotspot) {
      final currentCloudQ = _sessionQualityOverride ?? _defaultQuality;
      if (currentCloudQ != GuestDropQuality.original) {
        _savedCloudQualityBeforeLan = currentCloudQ;
      }
    } else if (mode == GuestDropMode.cloudRelay) {
      if (_savedCloudQualityBeforeLan != null &&
          effectiveQuality != GuestDropQuality.original) {
        _sessionQualityOverride = _savedCloudQualityBeforeLan;
      }
      _showWifiQr = false;
      _pendingFallbackPhotos = const <GuestDropPhoto>[];
    }
    _mode = mode;
    _lastError = null;
    _lastFailureReason = null;
    _isOver5gOriginalLimitError = false;
    _hotspotFallbackReason = null;
    _vpnActiveOnFailure = false;
    notifyListeners();
  }

  Future<bool> disconnectCameraWifiAndSwitchToHotspot({
    CameraSessionController? cam,
  }) async {
    final preserved = List<GuestDropPhoto>.from(_pendingFallbackPhotos);
    if (cam != null &&
        cam.isConnected &&
        (cam.connectionKind == CameraConnectionKind.wifiPtpIp ||
            cam.connectionKind == CameraConnectionKind.wifiHttp)) {
      _wasCameraConnectedBeforeHotspot = true;
      try {
        await cam.disconnect().timeout(const Duration(milliseconds: 800));
      } on Object catch (e) {
        debugPrint('ShutterDrop graceful camera disconnect before hotspot failed: $e');
      }
    }
    try {
      await _native.unbindCameraWifiAndWait();
    } on Object catch (e) {
      debugPrint('ShutterDrop unbindCameraWifiAndWait failed: $e');
    }
    _mode = GuestDropMode.lanHotspot;
    _lastError = null;
    _lastFailureReason = null;
    _isOver5gOriginalLimitError = false;
    _hotspotFallbackReason = null;
    _vpnActiveOnFailure = false;

    if (preserved.isNotEmpty) {
      return _startHotspotWithPreparedPhotos(preserved);
    }

    await refreshNetworkHealth(isOnCameraWifi: false);
    _statusNote = '已切换为离线热点模式';
    _safeNotify();
    return false;
  }

  Future<bool> openVpnSettings() async {
    if (kIsWeb) return false;
    try {
      return await _native.openVpnSettings();
    } on Object {
      return false;
    }
  }

  void setTtlMinutes(int minutes, {bool persist = true}) {
    _ttlMinutes = minutes.clamp(1, 180);
    notifyListeners();
    if (persist) {
      unawaited(_persistSettings());
    }
  }

  void setWatermarkStyle(WatermarkStyle style) {
    _sessionWatermarkStyleOverride = null;
    _watermarkStyle = style;
    notifyListeners();
  }

  void setSessionWatermarkOverride(
    WatermarkStyle? style, {
    bool notify = true,
  }) {
    if (_sessionWatermarkStyleOverride == style) return;
    _sessionWatermarkStyleOverride = style;
    if (notify) {
      notifyListeners();
    }
  }

  void setDefaultQuality(GuestDropQuality quality, {bool persist = true}) {
    if (_defaultQuality == quality) return;
    _defaultQuality = quality;
    notifyListeners();
    if (persist) {
      unawaited(_persistSettings());
    }
  }

  void setSendOriginalRaw(bool value, {bool persist = true}) {
    setDefaultQuality(
      value ? GuestDropQuality.original : GuestDropQuality.fast2k,
      persist: persist,
    );
  }

  void setSessionOverrides({
    bool? includeCard,
    bool? sendOriginalRaw,
    GuestDropQuality? quality,
    WatermarkStyle? watermarkStyle,
  }) {
    if (includeCard != null) {
      _sessionIncludeCardOverride = includeCard;
    }
    if (watermarkStyle != null) {
      _sessionWatermarkStyleOverride = watermarkStyle;
    }
    if (quality != null) {
      _sessionQualityOverride = quality;
      if (_mode == GuestDropMode.cloudRelay &&
          quality != GuestDropQuality.original) {
        _savedCloudQualityBeforeLan = quality;
      }
    } else if (sendOriginalRaw != null) {
      _sessionQualityOverride = sendOriginalRaw
          ? GuestDropQuality.original
          : GuestDropQuality.fast2k;
    }
    notifyListeners();
  }

  void clearSessionOverrides() {
    _sessionIncludeCardOverride = null;
    _sessionQualityOverride = null;
    _sessionWatermarkStyleOverride = null;
    _savedCloudQualityBeforeLan = null;
  }

  Future<void> markCardSetupPromptShown() async {
    if (_hasShownCardSetupPrompt) return;
    _hasShownCardSetupPrompt = true;
    await _persistSettings();
  }

  void setShowWifiQr(bool show) {
    _showWifiQr = show;
    notifyListeners();
  }

  Future<void> updateHotspotConfig({
    required String ssid,
    required String password,
  }) async {
    if (_disposed) return;
    if (_hotspotSsid == ssid && _hotspotPassword == password) return;
    _hotspotSsid = ssid;
    _hotspotPassword = password;
    _safeNotify();
    await _persistSettings();
  }

  Future<void> updateCloudRelayUrl(String url) async {
    if (_disposed) return;
    final trimmed = url.trim();
    if (_cloudRelayUrl == trimmed) return;
    _cloudRelayUrl = trimmed;
    _safeNotify();
    await _persistSettings();
  }

  Future<void> updatePhotographerCard(PhotographerCard card) async {
    if (_disposed) return;
    _photographerCard = card;
    _safeNotify();
    await _persistSettings();
  }

  Future<List<GuestDropPhoto>> _preparePhotosFromMedia({
    required List<CameraMediaItem> items,
    required CameraSessionController cam,
    required FilterLibraryController filters,
    WatermarkStyle? watermarkStyleOverride,
    CloudDropCancelToken? cancelToken,
  }) async {
    final appliedStyle = watermarkStyleOverride ?? effectiveWatermarkStyle;
    final appliedFilter = filters.exportPreset;
    final appliedIntensity = filters.intensity;
    final filterLabel = (appliedFilter != null &&
            !appliedFilter.isIdentity &&
            appliedIntensity > 0.001)
        ? appliedFilter.name
        : null;

    final sessionId = 's_${DateTime.now().millisecondsSinceEpoch}';
    final prepared = <GuestDropPhoto>[];
    _stage = GuestDropStage.preparing;
    _preparingTotal = items.length;
    _preparingIndex = 0;
    _safeNotify();

    final quality = effectiveQuality;
    final useOriginal = quality == GuestDropQuality.original;
    final targetMaxEdge = (_mode == GuestDropMode.cloudRelay &&
            quality == GuestDropQuality.fast2k)
        ? cloudDeliveryMaxEdgePx
        : cloudHd4kMaxEdgePx;
    final targetJpegQuality = (_mode == GuestDropMode.cloudRelay &&
            quality == GuestDropQuality.fast2k)
        ? cloudDeliveryJpegQuality
        : cloudHd4kJpegQuality;
    final skipMaxBytes = _mode == GuestDropMode.cloudRelay
        ? (quality == GuestDropQuality.fast2k
            ? cloudSkipReencodeMaxBytes
            : 2500 * 1024)
        : 0;

    for (var i = 0; i < items.length; i++) {
      if (cancelToken?.isCancelled == true) {
        throw const CloudDropUploadException(
          '已取消生成取图码',
          reason: CloudDropFailureReason.cancelled,
        );
      }
      _preparingIndex = i + 1;
      _safeNotify();
      final item = items[i];
      if (useOriginal) {
        final rawBytes = await cam.readOriginalMediaBytes(item);
        if (rawBytes == null || rawBytes.isEmpty) {
          throw StateError('无法读取原片文件：${item.filename}');
        }
        final diskPath = !kIsWeb
            ? await writeGuestDropSessionFile(
                sessionId: sessionId,
                filename: '${i + 1}_${item.filename}',
                bytes: rawBytes,
              )
            : null;
        prepared.add(
          GuestDropPhoto(
            id: 'p${i + 1}',
            filename: item.filename,
            mimeType: item.mimeType,
            bytes: diskPath == null ? rawBytes : Uint8List(0),
            filePath: diskPath,
            byteLength: rawBytes.length,
            cameraModel: item.exif?.model ?? cam.cameraModel,
            exposureSummary: item.exif?.exposureSummary,
            filterName: null,
          ),
        );
        continue;
      }

      final preview = await cam.fetchInstantPreview(item);
      if (preview == null) continue;

      // Anti-fake-4K check (Carbon §2.1): inspect decoded JPEG SOF dimensions
      // instead of a brittle byte-size heuristic so 4K / Hotspot HD mode pulls
      // the full original JPEG whenever the preview's long edge is below target.
      var sourceBytes = preview.jpegBytes;
      var effectiveExif = ExifParser.merge(preview.exif, item.exif);
      if (quality == GuestDropQuality.hd4k &&
          !item.isRaw &&
          cam.connectionKind != CameraConnectionKind.simulator) {
        final previewDims = RawPreviewExtractor.readJpegDimensions(sourceBytes);
        final previewLongEdge = previewDims == null
            ? 0
            : math.max(previewDims.width, previewDims.height);
        final hdMinLongEdge = targetMaxEdge >= 4096 ? 3200 : targetMaxEdge;
        final needsFullJpeg = previewLongEdge < hdMinLongEdge;
        if (needsFullJpeg &&
            item.sizeBytes > sourceBytes.length &&
            item.sizeBytes <= 45 * 1024 * 1024) {
          Uint8List? fullJpeg;
          Object? fetchError;
          if (cam.isConnected) {
            try {
              fullJpeg = await cam.readOriginalMediaBytes(item);
            } on Object catch (e) {
              fetchError = e;
              debugPrint(
                'ShutterDrop 4K full JPEG fetch failed for ${item.filename}: $e',
              );
            }
          }
          if (fullJpeg != null && fullJpeg.isNotEmpty) {
            final fullDims = RawPreviewExtractor.readJpegDimensions(fullJpeg);
            final fullLongEdge = fullDims == null
                ? 0
                : math.max(fullDims.width, fullDims.height);
            if (fullLongEdge > previewLongEdge ||
                (fullLongEdge == 0 && fullJpeg.length > sourceBytes.length)) {
              sourceBytes = fullJpeg;
              effectiveExif = ExifParser.merge(
                ExifParser.parse(fullJpeg),
                effectiveExif,
              );
            }
          } else if (previewLongEdge > 0 && previewLongEdge < 640) {
            final detail = fetchError != null ? '：$fetchError' : '';
            throw StateError(
              '无法从相机读取 4K 原图（当前仅有 ${previewDims!.width}×${previewDims.height} 缩略图）$detail',
            );
          }
        }
      }

      if (cancelToken?.isCancelled == true) {
        throw const CloudDropUploadException(
          '已取消生成取图码',
          reason: CloudDropFailureReason.cancelled,
        );
      }

      // Pre-resize BEFORE LUT/watermark (Carbon §2.1): caps 61–100MP decode to
      // targetMaxEdge so RGBA peak drops from ~1 GB to ~11 MB (2K) / ~45 MB (4K).
      final renderedBytes = await ExifWatermarkRenderer.renderCompositePng(
        sourceImageBytes: sourceBytes,
        style: appliedStyle,
        brand: cam.activeBrand,
        filename: item.filename,
        exif: effectiveExif,
        filterPreset: appliedFilter,
        filterIntensity: appliedIntensity,
        crossBrandMatch: filters.crossBrandMatch,
        photographerCard: effectivePhotographerCard,
        maxEdge: targetMaxEdge,
      );

      final hasCompositePng =
          appliedStyle != WatermarkStyle.none || filterLabel != null;
      var deliveryBytes = renderedBytes;
      var isPngOutput = hasCompositePng;
      var encodedViaNative = false;

      // Fast native JPEG compression + GPS strip + safe EXIF preservation.
      if (!kIsWeb) {
        final shouldOptimizeForCloud = _mode == GuestDropMode.cloudRelay;
        final shouldConvertLanPng =
            _mode == GuestDropMode.lanHotspot && hasCompositePng;
        if (shouldOptimizeForCloud || shouldConvertLanPng) {
          final encodeMaxEdge = appliedStyle != WatermarkStyle.none
              ? (targetMaxEdge * 1.35).round()
              : targetMaxEdge;
          try {
            final compressed = await _native.encodeJpeg(
              bytes: renderedBytes,
              maxEdge: encodeMaxEdge,
              quality: targetJpegQuality,
              skipReencodeMaxBytes: skipMaxBytes,
              stripGps: true,
              preserveSafeExif: true,
            );
            if (compressed != null && compressed.isNotEmpty) {
              deliveryBytes = compressed;
              isPngOutput = false;
              encodedViaNative = true;
            }
          } on Object catch (e) {
            debugPrint('ShutterDrop native encodeJpeg fallback: $e');
          }
        }
      }

      final baseName = item.filename.contains('.')
          ? item.filename.substring(0, item.filename.lastIndexOf('.'))
          : item.filename;
      final outName = isPngOutput
          ? '${baseName}_drop.png'
          : (hasCompositePng ? '${baseName}_drop.jpg' : '$baseName.jpg');
      final diskPath = !kIsWeb
          ? await writeGuestDropSessionFile(
              sessionId: sessionId,
              filename: '${i + 1}_$outName',
              bytes: deliveryBytes,
            )
          : null;

      // Ensure non-original Guest Drop JPEGs ALWAYS strip GPS metadata (including
      // LAN Hotspot hd4k direct-pass JPEGs) and restore safe camera EXIF onto
      // graded/watermarked JPEGs whose intermediate dart:ui PNG carried no EXIF.
      if (!kIsWeb && !isPngOutput) {
        if (diskPath != null) {
          final needsGpsStrip = !encodedViaNative;
          final needsSafeExifStamp = hasCompositePng;
          if (needsGpsStrip || needsSafeExifStamp) {
            final captureDate = effectiveExif?.dateTaken ?? item.captureDate;
            try {
              final stamped = await stampJpegExifMetadata(
                filePath: diskPath,
                dateTimeOriginal: needsSafeExifStamp && captureDate != null
                    ? _formatExifDateTime(captureDate)
                    : null,
                make: needsSafeExifStamp
                    ? (effectiveExif?.make ?? cam.activeBrand.englishName)
                    : null,
                model: needsSafeExifStamp
                    ? (effectiveExif?.model ?? cam.cameraModel)
                    : null,
                lensModel: needsSafeExifStamp ? effectiveExif?.lensModel : null,
                focalLength:
                    needsSafeExifStamp ? effectiveExif?.focalLength : null,
                aperture: needsSafeExifStamp ? effectiveExif?.aperture : null,
                shutterSpeed:
                    needsSafeExifStamp ? effectiveExif?.shutterSpeed : null,
                iso: needsSafeExifStamp ? effectiveExif?.iso : null,
                stripGps: true,
              );
              if (stamped && deliveryBytes.length <= 2 * 1024 * 1024) {
                final updated = await readLocalFileBytes(diskPath);
                if (updated != null && updated.isNotEmpty) {
                  deliveryBytes = updated;
                }
              }
            } on Object catch (e) {
              debugPrint('ShutterDrop guest drop EXIF/GPS stamp failed: $e');
            }
          }
        } else if (!encodedViaNative) {
          try {
            final stripped = await _native.encodeJpeg(
              bytes: deliveryBytes,
              maxEdge: targetMaxEdge,
              quality: targetJpegQuality,
              skipReencodeMaxBytes: 0,
              stripGps: true,
              preserveSafeExif: true,
            );
            if (stripped != null && stripped.isNotEmpty) {
              deliveryBytes = stripped;
            }
          } on Object catch (e) {
            debugPrint('ShutterDrop LAN GPS strip encodeJpeg fallback: $e');
          }
        }
      }

      prepared.add(
        GuestDropPhoto(
          id: 'p${i + 1}',
          filename: outName,
          mimeType: isPngOutput ? 'image/png' : 'image/jpeg',
          bytes: deliveryBytes.length <= 2 * 1024 * 1024 || diskPath == null
              ? deliveryBytes
              : Uint8List(0),
          filePath: diskPath,
          byteLength: deliveryBytes.length,
          cameraModel: effectiveExif?.model ?? cam.cameraModel,
          exposureSummary: effectiveExif?.exposureSummary,
          filterName: filterLabel,
        ),
      );
    }

    if (prepared.isEmpty) {
      throw StateError('无法提取所选照片的预览或成片数据');
    }
    _activeDiskSessionId = sessionId;
    return prepared;
  }

  /// Prepares filtered + watermarked delivery images from camera media and
  /// starts the Guest Drop share session.
  Future<bool> startDropFromMedia({
    required List<CameraMediaItem> items,
    required CameraSessionController cam,
    required FilterLibraryController filters,
    WatermarkStyle? watermarkStyleOverride,
  }) async {
    if (items.isEmpty) {
      _lastError = '请先在相册选择或标记至少 1 张照片';
      notifyListeners();
      return false;
    }

    _activeCancelToken?.cancel();
    await destroySession(preserveSessionOverrides: true);
    final cancelToken = CloudDropCancelToken();
    _activeCancelToken = cancelToken;

    _isBusy = true;
    _stage = GuestDropStage.preparing;
    _uploadCompletedCount = 0;
    _uploadTotalCount = items.length;
    _uploadedBytes = 0;
    _totalUploadBytes = 0;
    _lastError = null;
    _lastFailureReason = null;
    _isOver5gOriginalLimitError = false;
    _viaProxyFallbackWarning = false;
    _hotspotFallbackReason = null;
    _hotspotStoppedUnexpectedly = false;
    _vpnActiveOnFailure = false;
    _statusNote = null;
    notifyListeners();

    try {
      // Guard huge original batches over 5G cloud relay before pulling full bytes (Opus v0.5.2 §1).
      if (_mode == GuestDropMode.cloudRelay &&
          effectiveQuality == GuestDropQuality.original &&
          exceeds5gOriginalLimit(items)) {
        _lastFailureReason = CloudDropFailureReason.unknown;
        _isOver5gOriginalLimitError = true;
        _lastError = format5gOverLimitMessage(items);
        return false;
      }

      // 1. Fetch & optimize ALL selected photos to disk while camera Wi-Fi stays active.
      final prepared = await _preparePhotosFromMedia(
        items: items,
        cam: cam,
        filters: filters,
        watermarkStyleOverride: watermarkStyleOverride,
        cancelToken: cancelToken,
      );

      if (cancelToken.isCancelled) {
        return false;
      }

      // Fix Carbon §3.1: Sony/Canon Wi-Fi cameras use `wifiHttp`, Nikon/Fuji use `wifiPtpIp`.
      final isOnCameraWifi =
          cam.connectionKind == CameraConnectionKind.wifiPtpIp ||
              cam.connectionKind == CameraConnectionKind.wifiHttp ||
              (!kIsWeb && await _native.isCameraWifiBound());

      if (_mode == GuestDropMode.lanHotspot) {
        _pendingFallbackPhotos = prepared;
        // 6-step LocalOnlyHotspot state machine (Carbon §4.3 + Opus §2):
        // Step 2: Gracefully send PTP CloseSession before dropping camera Wi-Fi.
        if (isOnCameraWifi && cam.isConnected) {
          _wasCameraConnectedBeforeHotspot = true;
          try {
            await cam.disconnect().timeout(const Duration(milliseconds: 800));
          } catch (_) {}
        }
        // Step 3-4: Unbind camera Wi-Fi & wait for radio release barrier.
        if (isOnCameraWifi && !kIsWeb) {
          await _native.unbindCameraWifiAndWait();
        }
        return await _startHotspotWithPreparedPhotos(
          prepared,
          cancelToken: cancelToken,
        );
      }

      return await startDropFromPhotos(
        prepared,
        requireCellularRoute: isOnCameraWifi,
        cancelToken: cancelToken,
      );
    } on CloudDropUploadException catch (e) {
      if (e.reason == CloudDropFailureReason.cancelled) {
        _lastError = null;
        _lastFailureReason = null;
        return false;
      }
      _lastError = e.message;
      _lastFailureReason = e.reason;
      if (e.reason == CloudDropFailureReason.tlsOrProxyBlocked && !kIsWeb) {
        try {
          _vpnActiveOnFailure = await _native.isVpnActive();
        } on Object {
          _vpnActiveOnFailure = false;
        }
      }
      return false;
    } catch (e) {
      _lastError = '生成现场送图码失败: $e';
      _lastFailureReason = CloudDropFailureReason.unknown;
      return false;
    } finally {
      if (identical(_activeCancelToken, cancelToken)) {
        _activeCancelToken = null;
      }
      _isBusy = false;
      if (_stage != GuestDropStage.needsHotspotPermission) {
        _stage = hasActiveSession ? GuestDropStage.ready : GuestDropStage.idle;
      }
      _preparingIndex = 0;
      _preparingTotal = 0;
      _safeNotify();
    }
  }

  /// Renders selected photos and invokes OS Nearby Share / Quick Share / System Share
  /// without needing Wi-Fi hotspot or internet access.
  Future<bool> shareViaSystemNearby({
    required List<CameraMediaItem> items,
    required CameraSessionController cam,
    required FilterLibraryController filters,
    WatermarkStyle? watermarkStyleOverride,
  }) async {
    if (items.isEmpty) {
      _lastError = '请先在相册选择或标记至少 1 张照片';
      notifyListeners();
      return false;
    }

    _isBusy = true;
    _lastError = null;
    _statusNote = null;
    notifyListeners();

    try {
      final prepared = await _preparePhotosFromMedia(
        items: items,
        cam: cam,
        filters: filters,
        watermarkStyleOverride: watermarkStyleOverride,
      );

      // Multi-file Android Nearby Share / Quick Share via Intent.ACTION_SEND_MULTIPLE (Carbon §5.2).
      final diskPaths = <String>[];
      for (final p in prepared) {
        if (p.hasDiskFile) {
          diskPaths.add(p.filePath!);
        } else {
          final target = await openDiskStreamTarget(p.filename);
          if (target != null) {
            await target.addChunk(p.bytes);
            await target.finish();
            diskPaths.add(target.path);
          }
        }
      }

      if (!kIsWeb && diskPaths.isNotEmpty) {
        final shared = await _native.shareFiles(
          filePaths: diskPaths,
          mimeType: diskPaths.length == 1
              ? prepared.first.mimeType
              : (prepared.every((p) => p.mimeType.startsWith('image/'))
                  ? 'image/*'
                  : '*/*'),
          text: diskPaths.length == 1
              ? 'ShutterDrop 现场原图分享'
              : 'ShutterDrop 现场原图分享（${diskPaths.length} 张）',
        );
        if (shared) {
          _statusNote = diskPaths.length == 1
              ? '已调起系统分享 / 附近互传：${prepared.first.filename}'
              : '已调起系统分享 / 附近互传（共 ${diskPaths.length} 张）';
          return true;
        }
      }

      final first = prepared.first;
      final fallbackBytes = first.bytes.isNotEmpty
          ? first.bytes
          : (first.hasDiskFile
              ? (await readLocalFileBytes(first.filePath!) ?? Uint8List(0))
              : Uint8List(0));
      if (fallbackBytes.isEmpty) {
        _lastError = '未能读取待分享的照片数据';
        return false;
      }
      final feedback = await saveAndShareMediaBytes(
        bytes: fallbackBytes,
        filename: first.filename,
        mimeType: first.mimeType,
        shareText: 'ShutterDrop 现场原图分享',
      );
      _statusNote = feedback;
      return true;
    } catch (e) {
      _lastError = '调起附近互传 / 系统分享失败: $e';
      return false;
    } finally {
      _isBusy = false;
      _preparingIndex = 0;
      _preparingTotal = 0;
      _safeNotify();
    }
  }

  /// Shares the currently active Guest Drop photo via OS share sheet without
  /// re-fetching from camera.
  Future<bool> shareActiveSessionViaSystem() async {
    if (_activePhotos.isEmpty) return false;
    final targetIndex = _activePhotoLinkIndex.clamp(0, _activePhotos.length - 1);
    final photo = _activePhotos[targetIndex];
    final slotUrl = (targetIndex >= 0 && targetIndex < _photoSlots.length)
        ? _photoSlots[targetIndex].shareUrl
        : null;
    final shareUrl = (slotUrl != null && slotUrl.isNotEmpty)
        ? slotUrl
        : _activeShareUrl;
    final caption = shareUrl != null
        ? 'ShutterDrop 取图链接：$shareUrl'
        : 'ShutterDrop 原图分享';
    try {
      if (!kIsWeb && photo.hasDiskFile) {
        final shared = await _native.shareFile(
          filePath: photo.filePath!,
          mimeType: photo.mimeType,
          text: caption,
        );
        _statusNote = shared
            ? '已调起系统分享：${photo.filename}'
            : '本地照片已就绪：${photo.filename}';
        _safeNotify();
        return shared;
      }
      if (photo.bytes.isEmpty) {
        _lastError = '当前照片数据不可用，请重新生成取图码';
        _safeNotify();
        return false;
      }
      final feedback = await saveAndShareMediaBytes(
        bytes: photo.bytes,
        filename: photo.filename,
        mimeType: photo.mimeType,
        shareText: caption,
      );
      _statusNote = feedback;
      _safeNotify();
      return true;
    } catch (e) {
      _lastError = '系统分享失败: $e';
      _safeNotify();
      return false;
    }
  }

  /// Requests Android `NEARBY_WIFI_DEVICES` / Location permission and immediately
  /// resumes starting LocalOnlyHotspot using cached prepared photos (Opus §2.1).
  Future<bool> requestHotspotPermissionAndResume() async {
    final granted = await _native.requestHotspotPermission();
    if (!granted) {
      _stage = GuestDropStage.idle;
      _hotspotFallbackReason = 'permission_denied';
      _lastError = '系统未允许自动开热点';
      _safeNotify();
      return false;
    }
    if (_pendingFallbackPhotos.isEmpty) {
      _stage = GuestDropStage.idle;
      _safeNotify();
      return false;
    }
    return _startHotspotWithPreparedPhotos(
      List<GuestDropPhoto>.from(_pendingFallbackPhotos),
    );
  }

  /// Called when returning from Android system Hotspot Settings so cached photos
  /// immediately bind to the detected manual hotspot gateway IP (Opus §2.2).
  Future<bool> resumeManualHotspotFromCachedPhotos() async {
    if (_pendingFallbackPhotos.isEmpty) return false;
    String? detectedIp;
    if (!kIsWeb) {
      detectedIp = await _native.detectHotspotGatewayIp() ??
          await _native.getLocalIpAddress();
    }
    _lastError = null;
    _hotspotFallbackReason = null;
    return startDropFromPhotos(
      List<GuestDropPhoto>.from(_pendingFallbackPhotos),
      advertisedIp: detectedIp,
    );
  }

  /// Steps 5–6 of the LocalOnlyHotspot state machine (Carbon §4.3 + Opus §2):
  /// tries Android native one-tap LOHS first; falls back cleanly to manual hotspot.
  Future<bool> _startHotspotWithPreparedPhotos(
    List<GuestDropPhoto> prepared, {
    CloudDropCancelToken? cancelToken,
  }) async {
    // Unit tests with custom lanServerStarter or Web bypass Android LOHS.
    if (kIsWeb || _hasCustomLanStarter) {
      String? freshIp;
      if (!kIsWeb) {
        try {
          freshIp = await _native.detectHotspotGatewayIp() ??
              await _native.getLocalIpAddress();
        } catch (_) {}
      }
      return startDropFromPhotos(
        prepared,
        advertisedIp: freshIp,
        cancelToken: cancelToken,
      );
    }

    // If LOHS was previously marked unsupported on this Android SDK, jump straight
    // to checking whether a manual hotspot is already active, avoiding 8s wait!
    final permStatus = await _native.hasHotspotPermission();
    _currentAndroidSdk = permStatus.sdkInt;
    _lohsNeedsLocationService = !permStatus.locationEnabled;

    if (isLohsMarkedUnsupported) {
      final manualIp = await _native.detectHotspotGatewayIp();
      if (manualIp != null && manualIp.isNotEmpty) {
        return startDropFromPhotos(
          prepared,
          advertisedIp: manualIp,
          cancelToken: cancelToken,
        );
      }
      _pendingFallbackPhotos = prepared;
      _hotspotFallbackReason = 'remembered_unsupported';
      _lastError = '系统未允许自动开热点';
      _stage = GuestDropStage.idle;
      _safeNotify();
      return false;
    }

    if (!permStatus.granted && permStatus.sdkInt >= 26) {
      _pendingFallbackPhotos = prepared;
      _stage = GuestDropStage.needsHotspotPermission;
      _lastError = null;
      _safeNotify();
      return false;
    }

    _stage = GuestDropStage.openingHotspot;
    _isBusy = true;
    _safeNotify();

    final lohs = await _native.startLocalOnlyHotspot();
    if (cancelToken?.isCancelled == true) {
      unawaited(_native.stopLocalOnlyHotspot());
      return false;
    }
    if (lohs.sdkInt > 0) {
      _currentAndroidSdk = lohs.sdkInt;
    }

    if (lohs.ok && lohs.ip != null && lohs.ip!.isNotEmpty) {
      _isUsingLocalOnlyHotspot = !lohs.reusedExisting;
      _activeHotspotSsid = lohs.ssid;
      _activeHotspotPassphrase = lohs.passphrase;
      _hotspotFallbackReason = null;
      _lohsNeedsLocationService = false;
      unawaited(_native.setKeepScreenOn(true));
      return startDropFromPhotos(
        prepared,
        advertisedIp: lohs.ip,
        cancelToken: cancelToken,
        preserveLohsReservation: true,
      );
    }

    // Only persist LOHS as unsupported for deterministic platform-unsupported
    // reasons; never brick hotspot on transient radio/location/timeout errors.
    const deterministicUnsupportedReasons = <String>{
      'unsupported_sdk',
      'wifi_service_unavailable',
    };
    if (!lohs.needsLocationService &&
        lohs.sdkInt > 0 &&
        deterministicUnsupportedReasons.contains(lohs.reason)) {
      _lohsUnsupportedSdk = lohs.sdkInt;
      unawaited(_persistSettings());
    }
    _lohsNeedsLocationService = lohs.needsLocationService;
    _hotspotFallbackReason = lohs.reason ?? 'lohs_failed';
    _pendingFallbackPhotos = prepared;
    _lastError = '系统未允许自动开热点';
    _isBusy = false;
    _stage = GuestDropStage.idle;
    _safeNotify();
    return false;
  }

  /// Restarts the active session (e.g. after switching 5G/Hotspot, TTL, or
  /// photographer card) using already-prepared [_activePhotos] without
  /// requiring the camera Wi-Fi connection to remain open.
  Future<bool> restartWithActivePhotos() async {
    if (_activePhotos.isEmpty) return false;
    final photos = List<GuestDropPhoto>.from(_activePhotos);
    if (_mode == GuestDropMode.lanHotspot) {
      if (_isUsingLocalOnlyHotspot) {
        String? gatewayIp;
        if (!kIsWeb) {
          gatewayIp = await _native.detectHotspotGatewayIp() ??
              await _native.getLocalIpAddress();
        }
        return startDropFromPhotos(
          photos,
          advertisedIp: gatewayIp,
          preserveLohsReservation: true,
        );
      }
      if (hasActiveSession) {
        await destroySession(
          keepDiskSession: true,
          preserveSessionOverrides: true,
        );
      }
      return _startHotspotWithPreparedPhotos(photos);
    }
    return startDropFromPhotos(photos);
  }

  /// Starts the LAN HTTP server or uploads to 5G cloud relay for prepared photos.
  Future<bool> startDropFromPhotos(
    List<GuestDropPhoto> photos, {
    String? advertisedIp,
    bool requireCellularRoute = false,
    CloudDropCancelToken? cancelToken,
    bool preserveLohsReservation = false,
  }) async {
    if (photos.isEmpty) return false;
    final preparedCopy = List<GuestDropPhoto>.from(photos);
    await destroySession(
      keepLocalOnlyHotspot: preserveLohsReservation,
      keepDiskSession: true,
      preserveSessionOverrides: true,
    );

    final ownToken = cancelToken == null;
    final effectiveToken = cancelToken ?? CloudDropCancelToken();
    if (ownToken) {
      _activeCancelToken?.cancel();
      _activeCancelToken = effectiveToken;
    }

    _isBusy = true;
    _uploadStartedAt = DateTime.now();
    _lastRequireCellularRoute = requireCellularRoute;
    _stage = _mode == GuestDropMode.cloudRelay
        ? (requireCellularRoute
            ? GuestDropStage.switchingNetwork
            : GuestDropStage.uploading)
        : GuestDropStage.preparing;
    _uploadCompletedCount = 0;
    _uploadTotalCount = preparedCopy.length;
    _uploadedBytes = 0;
    _totalUploadBytes = preparedCopy.fold<int>(
      0,
      (sum, p) => sum + p.effectiveByteLength,
    );
    _photoSlots = List<GuestDropPhotoSlot>.generate(
      preparedCopy.length,
      (i) => GuestDropPhotoSlot(
        index: i,
        filename: preparedCopy[i].filename,
        photo: preparedCopy[i],
        status: _mode == GuestDropMode.cloudRelay
            ? GuestDropPhotoUploadStatus.uploading
            : GuestDropPhotoUploadStatus.pending,
      ),
    );
    _lastError = null;
    _lastFailureReason = null;
    _vpnActiveOnFailure = false;
    notifyListeners();

    try {
      _activePhotos = preparedCopy;
      _activePhotoLinks = const <GuestDropShareLink>[];
      _activePhotoLinkIndex = 0;
      _visitorCount = 0;
      _showWifiQr = false;

      if (_mode == GuestDropMode.lanHotspot) {
        final freshNativeIp = await _native.getLocalIpAddress();
        final ip = (freshNativeIp != null && freshNativeIp.trim().isNotEmpty)
            ? freshNativeIp.trim()
            : (advertisedIp != null && advertisedIp.trim().isNotEmpty
                ? advertisedIp.trim()
                : null);

        final handle = await _lanServerStarter(
          photos: _activePhotos,
          photographerCard: effectivePhotographerCard,
          ttlMinutes: _ttlMinutes,
          advertisedIp: ip,
        );
        _lanServer = handle;
        _activeSessionMode = GuestDropMode.lanHotspot;
        _activeToken = handle.token;
        _activeShareUrl = handle.shareUrl;
        _expiresAt = handle.expiresAt;
        // Start Hotspot flow on Step 1 (Wi-Fi QR) whenever an ephemeral LOHS
        // SSID or manual hotspot SSID is available (or in manual mode without SSID
        // so user sees Step 1 instruction card).
        _showWifiQr = !kIsWeb;
        _photoSlots = List<GuestDropPhotoSlot>.generate(
          preparedCopy.length,
          (i) => GuestDropPhotoSlot(
            index: i,
            filename: preparedCopy[i].filename,
            photo: preparedCopy[i],
            status: GuestDropPhotoUploadStatus.ready,
            progress: 1.0,
            shareUrl: handle.shareUrl,
          ),
        );
        _stage = GuestDropStage.ready;
        _statusNote = kIsWeb
            ? 'Web 沙盒已生成模拟取图口令（真机 Android/iOS 将开启真实局域网服务）'
            : '离线取图服务已就绪：路人连接你的热点或同一 Wi-Fi 后扫码即可保存原图';

        _serverSub = handle.events.listen((event) {
          switch (event.type) {
            case GuestDropServerEventType.pageVisited:
              _visitorCount++;
              // Auto-advance from Step 1 (Wi-Fi QR) to Step 2 (Pickup QR) once guest joins!
              if (_showWifiQr) {
                _showWifiQr = false;
              }
              _safeNotify();
            case GuestDropServerEventType.photoDownloaded:
              for (final p in _activePhotos) {
                if (p.id == event.photoId) {
                  p.downloadCount++;
                  break;
                }
              }
              _safeNotify();
            case GuestDropServerEventType.expired:
              _statusNote = '取图链接已到时自动关闭';
              _stage = GuestDropStage.idle;
              _safeNotify();
          }
        });
      } else {
        final totalBytes = _activePhotos.fold<int>(
          0,
          (sum, p) => sum + p.effectiveByteLength,
        );
        if (totalBytes > maxCellularCloudDropBytes) {
          _isOver5gOriginalLimitError = true;
          throw CloudDropUploadException(
            '所选 ${_activePhotos.length} 张原片约 ${(totalBytes / (1024 * 1024)).round()} MB，超过 5G 单次 60 MB 上限',
            reason: CloudDropFailureReason.unknown,
          );
        }

        // Dynamic concurrency scaled by quality tier (Carbon §2.1):
        // 2K -> 3 concurrent; 4K -> 2 concurrent; original RAW -> 1 serial.
        final uploadConcurrency = switch (effectiveQuality) {
          GuestDropQuality.fast2k => 3,
          GuestDropQuality.hd4k => 2,
          GuestDropQuality.original => 1,
        };

        // When using built-in 5G relay with disk-backed files on Android,
        // NativeMultipartUploader binds ONLY the upload socket to cellular via
        // `cellularNetwork.openConnection(url)`, keeping camera Wi-Fi intact!
        // Only fall back to process-wide `bindToCellularInternet` for custom relays
        // or in-memory uploads without disk files.
        final usePerSocketNativeCellular = !kIsWeb &&
            requireCellularRoute &&
            isBuiltInCloudRelay &&
            _customCloudUploader == null &&
            _progressiveCloudUploader == null &&
            _activePhotos.every((p) => p.hasDiskFile);

        var cellularBound = false;
        if (!kIsWeb && requireCellularRoute && !usePerSocketNativeCellular) {
          _stage = GuestDropStage.switchingNetwork;
          _safeNotify();
          try {
            cellularBound = await _native.bindToCellularInternet();
          } on Object catch (e) {
            debugPrint('ShutterDrop bindToCellularInternet failed: $e');
          }
          if (effectiveToken.isCancelled) {
            if (cellularBound) {
              unawaited(_native.unbindCellularInternet());
            }
            throw const CloudDropUploadException(
              '已取消生成取图码',
              reason: CloudDropFailureReason.cancelled,
            );
          }
          if (!cellularBound) {
            throw const CloudDropUploadException(
              '当前连着无外网的相机 Wi-Fi，且未检测到可用的 5G / 蜂窝移动网络，无法经 5G 快传。请改用离线热点或系统分享。',
              reason: CloudDropFailureReason.noCellularOrInternet,
            );
          }
        }

        _stage = GuestDropStage.uploading;
        _safeNotify();

        late final CloudDropUploadResult relayRes;
        try {
          final customUploader = _customCloudUploader;
          final progressiveUploader = _progressiveCloudUploader;
          if (customUploader != null) {
            relayRes = await customUploader(
              relayBaseUrl: _cloudRelayUrl,
              photos: _activePhotos,
              photographerCard: effectivePhotographerCard,
              ttlMinutes: _ttlMinutes,
            );
          } else if (progressiveUploader != null) {
            relayRes = await progressiveUploader(
              relayBaseUrl: _cloudRelayUrl,
              photos: _activePhotos,
              photographerCard: effectivePhotographerCard,
              ttlMinutes: _ttlMinutes,
              cancelToken: effectiveToken,
              onPhotoProgress: (idx, frac) {
                if (idx >= 0 && idx < _photoSlots.length) {
                  _photoSlots[idx] = _photoSlots[idx].copyWith(
                    status: GuestDropPhotoUploadStatus.uploading,
                    progress: frac,
                  );
                  _safeNotify();
                }
              },
              onPhotoReady: (idx, link, providerLabel, ttlMin) {
                _handleProgressivePhotoReady(idx, link, providerLabel, ttlMin);
              },
              onPhotoFailed: (idx, err) {
                if (idx >= 0 && idx < _photoSlots.length) {
                  final prev = _photoSlots[idx];
                  _photoSlots[idx] = GuestDropPhotoSlot(
                    index: prev.index,
                    filename: prev.filename,
                    photo: prev.photo,
                    status: GuestDropPhotoUploadStatus.failed,
                    progress: 0.0,
                    shareUrl: null,
                    errorMessage: err.message,
                  );
                  _safeNotify();
                }
              },
              onProgress: (progress) {
                _uploadCompletedCount = progress.completedPhotos;
                _uploadTotalCount = progress.totalPhotos;
                _uploadedBytes = progress.uploadedBytes;
                _totalUploadBytes = progress.totalBytes;
                _safeNotify();
              },
            );
          } else {
            relayRes = await uploadGuestDropToRelay(
              relayBaseUrl: _cloudRelayUrl,
              photos: _activePhotos,
              photographerCard: effectivePhotographerCard,
              ttlMinutes: _ttlMinutes,
              cancelToken: effectiveToken,
              preferCellular: usePerSocketNativeCellular,
              maxConcurrentUploads: uploadConcurrency,
              onPhotoProgress: (idx, frac) {
                if (idx >= 0 && idx < _photoSlots.length) {
                  _photoSlots[idx] = _photoSlots[idx].copyWith(
                    status: GuestDropPhotoUploadStatus.uploading,
                    progress: frac,
                  );
                  _safeNotify();
                }
              },
              onPhotoReady: (idx, link, providerLabel, ttlMin) {
                _handleProgressivePhotoReady(idx, link, providerLabel, ttlMin);
              },
              onPhotoFailed: (idx, err) {
                if (idx >= 0 && idx < _photoSlots.length) {
                  final prev = _photoSlots[idx];
                  _photoSlots[idx] = GuestDropPhotoSlot(
                    index: prev.index,
                    filename: prev.filename,
                    photo: prev.photo,
                    status: GuestDropPhotoUploadStatus.failed,
                    progress: 0.0,
                    shareUrl: null,
                    errorMessage: err.message,
                  );
                  _safeNotify();
                }
              },
              onProgress: (progress) {
                _uploadCompletedCount = progress.completedPhotos;
                _uploadTotalCount = progress.totalPhotos;
                _uploadedBytes = progress.uploadedBytes;
                _totalUploadBytes = progress.totalBytes;
                _safeNotify();
              },
            );
          }
        } finally {
          if (!kIsWeb && cellularBound) {
            try {
              await _native.unbindCellularInternet();
            } on Object catch (e) {
              debugPrint('ShutterDrop unbindCellularInternet failed: $e');
            }
          }
        }
        _viaProxyFallbackWarning = relayRes.viaProxyFallback &&
            (!kIsWeb && await _native.isVpnActive());
        _cloudSession = relayRes;
        _activeSessionMode = GuestDropMode.cloudRelay;
        _activeToken = relayRes.token;
        _activeShareUrl = relayRes.shareUrl;
        if (_photoSlots.length == preparedCopy.length) {
          final hasExactLinkAlignment =
              relayRes.photoLinks.length == _photoSlots.length;
          final isSingleGalleryRelay = relayRes.photoLinks.isEmpty;
          for (var i = 0; i < _photoSlots.length; i++) {
            final slot = _photoSlots[i];
            if (slot.status == GuestDropPhotoUploadStatus.failed) {
              continue;
            }
            final existingUrl = slot.shareUrl;
            final String? urlForSlot;
            if (existingUrl != null && existingUrl.isNotEmpty) {
              urlForSlot = existingUrl;
            } else if (hasExactLinkAlignment) {
              urlForSlot = relayRes.photoLinks[i].url;
            } else if (isSingleGalleryRelay) {
              urlForSlot = relayRes.shareUrl;
            } else {
              urlForSlot = null;
            }
            if (urlForSlot != null && urlForSlot.isNotEmpty) {
              _photoSlots[i] = slot.copyWith(
                status: GuestDropPhotoUploadStatus.ready,
                progress: 1.0,
                shareUrl: urlForSlot,
                clearError: true,
              );
            } else {
              _photoSlots[i] = GuestDropPhotoSlot(
                index: slot.index,
                filename: slot.filename,
                photo: slot.photo,
                status: GuestDropPhotoUploadStatus.failed,
                progress: 0.0,
                shareUrl: null,
                errorMessage: slot.errorMessage ?? '该照片未生成有效取图链接，点击重试',
              );
            }
          }
          _activePhotoLinks = _photoSlots
              .where((s) => s.shareUrl != null && s.shareUrl!.isNotEmpty)
              .map(
                (s) => GuestDropShareLink(
                  filename: s.filename,
                  url: s.shareUrl!,
                ),
              )
              .toList(growable: false);
        } else {
          _activePhotoLinks = relayRes.photoLinks;
        }
        _expiresAt = relayRes.expiresAt;
        _stage = GuestDropStage.ready;
        if (relayRes.photoLinks.length > 1) {
          _statusNote =
              '${relayRes.providerLabel}已就绪：共 ${relayRes.photoLinks.length} 张，对方无需连热点，扫码即可在浏览器保存原图';
        } else if (relayRes.photoLinks.length == 1) {
          _statusNote =
              '${relayRes.providerLabel}已就绪：对方无需连热点，扫码即开网页下载原图';
        } else {
          _statusNote =
              '${relayRes.providerLabel}已生成：对方无需连热点，扫码即刻下载（$_ttlMinutes 分钟后自动失效）';
        }
      }

      _pendingFallbackPhotos = const <GuestDropPhoto>[];
      return true;
    } on CloudDropUploadException catch (e) {
      if (e.reason == CloudDropFailureReason.cancelled) {
        _lastError = null;
        _lastFailureReason = null;
        _activePhotos = const [];
        _photoSlots = const [];
        _activePhotoLinks = const [];
        _activePhotoLinkIndex = 0;
        _activeToken = null;
        _activeShareUrl = null;
        _expiresAt = null;
        return false;
      }
      _lastError = e.message;
      _lastFailureReason = e.reason;
      if (e.reason == CloudDropFailureReason.tlsOrProxyBlocked && !kIsWeb) {
        try {
          _vpnActiveOnFailure = await _native.isVpnActive();
        } on Object {
          _vpnActiveOnFailure = false;
        }
      }
      _pendingFallbackPhotos = preparedCopy;
      _activePhotos = const [];
      _photoSlots = const [];
      _activePhotoLinks = const [];
      _activePhotoLinkIndex = 0;
      _activeToken = null;
      _activeShareUrl = null;
      _expiresAt = null;
      return false;
    } catch (e) {
      _lastError = '$e';
      _lastFailureReason = CloudDropFailureReason.unknown;
      _pendingFallbackPhotos = preparedCopy;
      _activePhotos = const [];
      _photoSlots = const [];
      _activePhotoLinks = const [];
      _activePhotoLinkIndex = 0;
      _activeToken = null;
      _activeShareUrl = null;
      _expiresAt = null;
      return false;
    } finally {
      if (ownToken && identical(_activeCancelToken, effectiveToken)) {
        _activeCancelToken = null;
      }
      _isBusy = false;
      _stage = hasActiveSession ? GuestDropStage.ready : GuestDropStage.idle;
      _safeNotify();
    }
  }

  void _handleProgressivePhotoReady(
    int idx,
    GuestDropShareLink link,
    String providerLabel,
    int ttlMin,
  ) {
    if (idx >= 0 && idx < _photoSlots.length) {
      _photoSlots[idx] = _photoSlots[idx].copyWith(
        status: GuestDropPhotoUploadStatus.ready,
        progress: 1.0,
        shareUrl: link.url,
        clearError: true,
      );
    }
    if (_activeShareUrl == null) {
      final firstUri = Uri.tryParse(link.url);
      _activeToken = (firstUri != null && firstUri.pathSegments.isNotEmpty)
          ? firstUri.pathSegments.first
          : 'tmp_${DateTime.now().millisecondsSinceEpoch % 100000}';
      _activeShareUrl = link.url;
      _activeSessionMode = GuestDropMode.cloudRelay;
      _expiresAt = DateTime.now().add(Duration(minutes: ttlMin));
      _activePhotoLinkIndex = idx;
    }
    _activePhotoLinks = _photoSlots
        .where((s) => s.shareUrl != null && s.shareUrl!.isNotEmpty)
        .map(
          (s) => GuestDropShareLink(
            filename: s.filename,
            url: s.shareUrl!,
          ),
        )
        .toList(growable: false);
    _safeNotify();
  }

  /// Retries uploading a single failed photo in the 35mm film strip without
  /// disturbing already-ready QR codes (Opus v0.5.1 §5.2).
  Future<bool> retryPhotoSlot(int index) async {
    if (index < 0 || index >= _photoSlots.length) return false;
    final slot = _photoSlots[index];
    final photo = slot.photo;
    if (photo == null) return false;

    _photoSlots[index] = slot.copyWith(
      status: GuestDropPhotoUploadStatus.uploading,
      progress: 0.1,
      clearError: true,
    );
    _safeNotify();

    try {
      final link = await uploadSinglePhotoViaBuiltIn(
        photo: photo,
        index: index,
        preferCellular: !kIsWeb && _lastRequireCellularRoute && photo.hasDiskFile,
      );
      _photoSlots[index] = _photoSlots[index].copyWith(
        status: GuestDropPhotoUploadStatus.ready,
        progress: 1.0,
        shareUrl: link.url,
        clearError: true,
      );
      _activePhotoLinks = _photoSlots
          .where((s) => s.shareUrl != null && s.shareUrl!.isNotEmpty)
          .map(
            (s) => GuestDropShareLink(
              filename: s.filename,
              url: s.shareUrl!,
            ),
          )
          .toList(growable: false);
      _safeNotify();
      return true;
    } on Object catch (e) {
      final err = classifyCloudDropError(e);
      _photoSlots[index] = _photoSlots[index].copyWith(
        status: GuestDropPhotoUploadStatus.failed,
        errorMessage: err.message,
      );
      _safeNotify();
      return false;
    }
  }

  /// Simulates a stranger scanning the QR code and downloading photos.
  void simulateGuestPickup() {
    if (!hasActiveSession) return;
    _visitorCount++;
    for (final p in _activePhotos) {
      p.downloadCount++;
    }
    _statusNote = '已模拟 1 位路人扫码打开取图页并保存全部 ${_activePhotos.length} 张成片';
    notifyListeners();
  }

  String? buildSelfContainedPreviewHtml() {
    if (!hasActiveSession || _activeToken == null || _expiresAt == null) {
      return null;
    }
    final canEmbedDataUri = _activePhotos.isNotEmpty &&
        _activePhotos.every((p) => p.bytes.isNotEmpty);
    return GuestDropHtmlBuilder.buildPickupPageHtml(
      token: _activeToken!,
      photos: _activePhotos,
      expiresAt: _expiresAt!,
      photographerCard: _photographerCard,
      embeddedPreviewDataUri: canEmbedDataUri,
    );
  }

  static String _formatExifDateTime(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return '$y:$m:$d $hh:$mm:$ss';
  }

  Future<void> destroySession({
    bool keepLocalOnlyHotspot = false,
    bool keepDiskSession = false,
    bool preserveSessionOverrides = false,
  }) async {
    if (!preserveSessionOverrides) {
      clearSessionOverrides();
    }
    final sub = _serverSub;
    final lan = _lanServer;
    final cloud = _cloudSession;
    final diskSessionToClean = keepDiskSession ? null : _activeDiskSessionId;

    _serverSub = null;
    _lanServer = null;
    _cloudSession = null;
    if (!keepDiskSession) {
      _activeDiskSessionId = null;
    }

    _activePhotos = const [];
    if (!keepDiskSession) {
      _pendingFallbackPhotos = const [];
    }
    _photoSlots = const [];
    _activePhotoLinks = const [];
    _activePhotoLinkIndex = 0;
    _activeToken = null;
    _activeShareUrl = null;
    _expiresAt = null;
    _activeSessionMode = null;
    _visitorCount = 0;
    _showWifiQr = false;
    _uploadStartedAt = null;
    _viaProxyFallbackWarning = false;
    if (!keepLocalOnlyHotspot) {
      final hadLohs = _isUsingLocalOnlyHotspot;
      _isUsingLocalOnlyHotspot = false;
      _activeHotspotSsid = '';
      _activeHotspotPassphrase = '';
      _hotspotStoppedUnexpectedly = false;
      if (hadLohs && !kIsWeb) {
        unawaited(_native.stopLocalOnlyHotspot());
        unawaited(_native.setKeepScreenOn(false));
      }
    }
    if (!_isBusy) {
      _stage = GuestDropStage.idle;
    }
    _safeNotify();

    if (sub != null) {
      unawaited(sub.cancel());
    }
    if (lan != null) {
      await lan.close();
    }
    if (diskSessionToClean != null) {
      unawaited(deleteGuestDropSessionDir(diskSessionToClean));
    }
    if (cloud != null && _cloudRelayUrl.trim().isNotEmpty) {
      await deleteGuestDropFromRelay(
        relayBaseUrl: _cloudRelayUrl,
        token: cloud.token,
      );
    }
  }

  Future<void> _persistSettings() async {
    try {
      final jsonText = jsonEncode(<String, Object?>{
        'hotspotSsid': _hotspotSsid,
        'hotspotPassword': _hotspotPassword,
        'cloudRelayUrl': _cloudRelayUrl,
        'ttlMinutes': _ttlMinutes,
        'defaultQuality': _defaultQuality.id,
        'sendOriginalRaw': sendOriginalRaw,
        'hasShownCardSetupPrompt': _hasShownCardSetupPrompt,
        if (_lohsUnsupportedSdk != null)
          'lohsUnsupportedSdk': _lohsUnsupportedSdk,
        'photographerCard': _photographerCard.toJson(),
      });
      await _native.setStringList(_settingsKey, <String>[jsonText]);
    } catch (e) {
      debugPrint('ShutterDrop persist guest drop settings failed: $e');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_nativeEventSub?.cancel());
    _nativeEventSub = null;
    unawaited(destroySession());
    super.dispose();
  }
}
