import 'dart:async';
import 'dart:convert';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../share/cloud_drop_uploader.dart';
import '../share/exif_watermark_renderer.dart';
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
        _customCloudUploader = cloudUploader,
        _progressiveCloudUploader = progressiveCloudUploader;

  static const _settingsKey = 'shutterdrop_guest_drop_settings_v1';
  static const int maxCellularCloudDropBytes = 60 * 1024 * 1024;
  static const int cloudDeliveryMaxEdgePx = 2048;
  static const int cloudDeliveryJpegQuality = 88;
  static const int cloudSkipReencodeMaxBytes = 550 * 1024;

  final ShutterDropNative _native;
  final GuestDropLanStarter _lanServerStarter;
  final CloudDropUploader? _customCloudUploader;
  final ProgressiveCloudDropUploader? _progressiveCloudUploader;

  GuestDropMode _mode = GuestDropMode.cloudRelay;
  int _ttlMinutes = 30;
  WatermarkStyle _watermarkStyle = WatermarkStyle.none;
  bool _sendOriginalRaw = false;
  PhotographerCard _photographerCard = const PhotographerCard();
  String _hotspotSsid = 'ShutterDrop_AP';
  String _hotspotPassword = '';
  String _cloudRelayUrl = '';
  bool _hasShownCardSetupPrompt = false;

  // Per-session overrides (Opus §4.3 & §5.1 — affect ONLY this drop, never overwrite defaults)
  bool? _sessionIncludeCardOverride;
  bool? _sessionSendOriginalRawOverride;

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
  CloudDropCancelToken? _activeCancelToken;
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
  bool get sendOriginalRaw => _sendOriginalRaw;
  bool get effectiveSendOriginalRaw =>
      _sessionSendOriginalRawOverride ?? _sendOriginalRaw;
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
      _mode == GuestDropMode.cloudRelay && _cloudRelayUrl.trim().isEmpty;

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
    final total = _activePhotos.fold<int>(0, (sum, p) => sum + p.bytes.length);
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

  String get wifiJoinPayload => QrCodeMatrix.buildWifiPayload(
        ssid: _hotspotSsid.trim().isEmpty ? 'ShutterDrop_AP' : _hotspotSsid.trim(),
        password: _hotspotPassword,
        authType: _hotspotPassword.isEmpty ? 'nopass' : 'WPA',
      );

  String? get activeQrPayload {
    if (!hasActiveSession) return null;
    if (_activeSessionMode == GuestDropMode.lanHotspot && _showWifiQr) {
      return wifiJoinPayload;
    }
    if (_photoSlots.isNotEmpty &&
        _activePhotoLinkIndex >= 0 &&
        _activePhotoLinkIndex < _photoSlots.length) {
      final slotUrl = _photoSlots[_activePhotoLinkIndex].shareUrl;
      if (slotUrl != null && slotUrl.isNotEmpty) {
        return slotUrl;
      }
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
    try {
      final rawList = await _native.getStringList(_settingsKey);
      if (rawList.isNotEmpty) {
        final decoded = jsonDecode(rawList.first);
        if (decoded is Map<String, Object?> || decoded is Map) {
          final map = Map<String, Object?>.from(decoded as Map);
          if (map['hotspotSsid'] != null) {
            _hotspotSsid = map['hotspotSsid'].toString();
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
          if (map['sendOriginalRaw'] is bool) {
            _sendOriginalRaw = map['sendOriginalRaw'] as bool;
          }
          if (map['hasShownCardSetupPrompt'] is bool) {
            _hasShownCardSetupPrompt = map['hasShownCardSetupPrompt'] as bool;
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
    _mode = mode;
    if (mode == GuestDropMode.cloudRelay) {
      _showWifiQr = false;
      _pendingFallbackPhotos = const <GuestDropPhoto>[];
    }
    _lastError = null;
    _lastFailureReason = null;
    _vpnActiveOnFailure = false;
    notifyListeners();
  }

  Future<bool> disconnectCameraWifiAndSwitchToHotspot() async {
    final preserved = List<GuestDropPhoto>.from(_pendingFallbackPhotos);
    try {
      await _native.unbindCameraWifi();
    } on Object catch (e) {
      debugPrint('ShutterDrop unbindCameraWifi on hotspot fallback failed: $e');
    }
    _mode = GuestDropMode.lanHotspot;
    _lastError = null;
    _lastFailureReason = null;
    _vpnActiveOnFailure = false;
    await refreshNetworkHealth(isOnCameraWifi: false);

    if (preserved.isNotEmpty) {
      String? freshIp;
      if (!kIsWeb) {
        try {
          freshIp = await _native.getLocalIpAddress();
        } on Object {
          freshIp = null;
        }
      }
      return startDropFromPhotos(preserved, advertisedIp: freshIp);
    }

    _statusNote = '已断开相机 Wi-Fi，已切换为「离线热点直传」：请打开手机个人热点后点击「生成取图码」';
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
    _watermarkStyle = style;
    notifyListeners();
  }

  void setSendOriginalRaw(bool value, {bool persist = true}) {
    if (_sendOriginalRaw == value) return;
    _sendOriginalRaw = value;
    notifyListeners();
    if (persist) {
      unawaited(_persistSettings());
    }
  }

  void setSessionOverrides({
    bool? includeCard,
    bool? sendOriginalRaw,
  }) {
    _sessionIncludeCardOverride = includeCard;
    _sessionSendOriginalRawOverride = sendOriginalRaw;
    notifyListeners();
  }

  void clearSessionOverrides() {
    _sessionIncludeCardOverride = null;
    _sessionSendOriginalRawOverride = null;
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
    _hotspotSsid = ssid;
    _hotspotPassword = password;
    notifyListeners();
    await _persistSettings();
  }

  Future<void> updateCloudRelayUrl(String url) async {
    _cloudRelayUrl = url.trim();
    notifyListeners();
    await _persistSettings();
  }

  Future<void> updatePhotographerCard(PhotographerCard card) async {
    _photographerCard = card;
    notifyListeners();
    await _persistSettings();
  }

  Future<List<GuestDropPhoto>> _preparePhotosFromMedia({
    required List<CameraMediaItem> items,
    required CameraSessionController cam,
    required FilterLibraryController filters,
    WatermarkStyle? watermarkStyleOverride,
    CloudDropCancelToken? cancelToken,
  }) async {
    final appliedStyle = watermarkStyleOverride ?? _watermarkStyle;
    final appliedFilter = filters.exportPreset;
    final appliedIntensity = filters.intensity;
    final filterLabel = (appliedFilter != null &&
            !appliedFilter.isIdentity &&
            appliedIntensity > 0.001)
        ? appliedFilter.name
        : null;

    final prepared = <GuestDropPhoto>[];
    _stage = GuestDropStage.preparing;
    _preparingTotal = items.length;
    _preparingIndex = 0;
    _safeNotify();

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
      final useRaw = effectiveSendOriginalRaw;
      if (useRaw && item.isRaw) {
        final rawBytes = await cam.readOriginalMediaBytes(item);
        if (rawBytes == null || rawBytes.isEmpty) {
          throw StateError('无法读取原始 RAW 原片：${item.filename}');
        }
        prepared.add(
          GuestDropPhoto(
            id: 'p${i + 1}',
            filename: item.filename,
            mimeType: item.mimeType,
            bytes: rawBytes,
            cameraModel: item.exif?.model ?? cam.cameraModel,
            exposureSummary: item.exif?.exposureSummary,
            filterName: null,
          ),
        );
        continue;
      }

      final preview = await cam.fetchInstantPreview(item);
      if (preview == null) continue;

      if (cancelToken?.isCancelled == true) {
        throw const CloudDropUploadException(
          '已取消生成取图码',
          reason: CloudDropFailureReason.cancelled,
        );
      }

      final renderedBytes = await ExifWatermarkRenderer.renderCompositePng(
        sourceImageBytes: preview.jpegBytes,
        style: appliedStyle,
        brand: cam.activeBrand,
        filename: item.filename,
        exif: preview.exif ?? item.exif,
        filterPreset: appliedFilter,
        filterIntensity: appliedIntensity,
        crossBrandMatch: filters.crossBrandMatch,
        photographerCard: effectivePhotographerCard,
      );

      final hasCompositePng =
          appliedStyle != WatermarkStyle.none || filterLabel != null;
      var deliveryBytes = renderedBytes;
      var isPngOutput = hasCompositePng;

      // Fast native JPEG compression turns 6–15 MB rendered PNGs or oversized
      // 24MP JPEGs into crisp ~300–450 KB JPEGs (~25ms on Android), slashing
      // 5G QR generation time by 10x–20x.
      if (!kIsWeb && !useRaw) {
        final shouldOptimizeForCloud = _mode == GuestDropMode.cloudRelay;
        final shouldConvertLanPng =
            _mode == GuestDropMode.lanHotspot && hasCompositePng;
        if (shouldOptimizeForCloud || shouldConvertLanPng) {
          try {
            final compressed = await _native.encodeJpeg(
              bytes: renderedBytes,
              maxEdge: shouldOptimizeForCloud ? cloudDeliveryMaxEdgePx : 4096,
              quality: shouldOptimizeForCloud ? cloudDeliveryJpegQuality : 92,
              skipReencodeMaxBytes:
                  shouldOptimizeForCloud ? cloudSkipReencodeMaxBytes : 0,
            );
            if (compressed != null && compressed.isNotEmpty) {
              deliveryBytes = compressed;
              isPngOutput = false;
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

      prepared.add(
        GuestDropPhoto(
          id: 'p${i + 1}',
          filename: outName,
          mimeType: isPngOutput ? 'image/png' : 'image/jpeg',
          bytes: deliveryBytes,
          cameraModel: preview.exif?.model ?? cam.cameraModel,
          exposureSummary: preview.exif?.exposureSummary,
          filterName: filterLabel,
        ),
      );
    }

    if (prepared.isEmpty) {
      throw StateError('无法提取所选照片的预览或成片数据');
    }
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
    _vpnActiveOnFailure = false;
    _statusNote = null;
    notifyListeners();

    try {
      // Guard huge RAW batches over 5G cloud relay before pulling full RAW bytes.
      if (_mode == GuestDropMode.cloudRelay && effectiveSendOriginalRaw) {
        final rawItems = items.where((m) => m.isRaw).toList(growable: false);
        final estimatedRawBytes =
            rawItems.fold<int>(0, (sum, m) => sum + m.sizeBytes);
        if (estimatedRawBytes > maxCellularCloudDropBytes) {
          _lastFailureReason = CloudDropFailureReason.unknown;
          _lastError =
              '所选原始 RAW 总计 ${(estimatedRawBytes / (1024 * 1024)).toStringAsFixed(1)} MB，超过 5G 云快传 60 MB 建议上限。大体积原片请改用「离线热点直传」或「附近互传 / 系统分享」。';
          return false;
        }
      }

      // 1. Fetch & optimize ALL selected photos while camera Wi-Fi stays bound.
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

      final freshIp = _mode == GuestDropMode.lanHotspot
          ? await cam.refreshLocalIpAddress()
          : null;
      return await startDropFromPhotos(
        prepared,
        advertisedIp: freshIp,
        requireCellularRoute:
            cam.connectionKind == CameraConnectionKind.wifiPtpIp,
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
      _stage = hasActiveSession ? GuestDropStage.ready : GuestDropStage.idle;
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

      final first = prepared.first;
      var extraSaved = 0;
      for (var i = 1; i < prepared.length; i++) {
        final photo = prepared[i];
        try {
          final target = await openDiskStreamTarget(photo.filename);
          if (target != null) {
            target.addChunk(photo.bytes);
            await target.finish();
            await publishFileToGallery(
              filePath: target.path,
              filename: photo.filename,
              mimeType: photo.mimeType,
            );
            extraSaved++;
          }
        } on Object catch (e) {
          debugPrint('ShutterDrop save extra nearby photo failed: $e');
        }
      }

      final feedback = await saveAndShareMediaBytes(
        bytes: first.bytes,
        filename: first.filename,
        mimeType: first.mimeType,
        shareText: 'ShutterDrop 现场原图分享',
      );
      _statusNote = extraSaved > 0
          ? '$feedback（其余 $extraSaved 张已同步存入相册）'
          : feedback;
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
    try {
      final feedback = await saveAndShareMediaBytes(
        bytes: photo.bytes,
        filename: photo.filename,
        mimeType: photo.mimeType,
        shareText: _activeShareUrl != null
            ? 'ShutterDrop 取图链接：$_activeShareUrl'
            : 'ShutterDrop 原图分享',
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

  /// Starts the LAN HTTP server or uploads to 5G cloud relay for prepared photos.
  Future<bool> startDropFromPhotos(
    List<GuestDropPhoto> photos, {
    String? advertisedIp,
    bool requireCellularRoute = false,
    CloudDropCancelToken? cancelToken,
  }) async {
    if (photos.isEmpty) return false;
    final preparedCopy = List<GuestDropPhoto>.from(photos);
    await destroySession();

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
    _totalUploadBytes =
        preparedCopy.fold<int>(0, (sum, p) => sum + p.bytes.length);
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
        // Start Hotspot flow on Step 1 (Wi-Fi QR) when hotspot SSID is set,
        // or Step 2 pickup QR directly if already on shared LAN.
        _showWifiQr = _hotspotSsid.trim().isNotEmpty && !kIsWeb;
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
          (sum, p) => sum + p.bytes.length,
        );
        if (totalBytes > maxCellularCloudDropBytes) {
          throw CloudDropUploadException(
            '所选文件总计 ${(totalBytes / (1024 * 1024)).toStringAsFixed(1)} MB，超过 5G 云快传 60 MB 建议上限。大体积原片请改用「离线热点直传」或「附近互传 / 系统分享」。',
            reason: CloudDropFailureReason.unknown,
          );
        }

        // Only bind to cellular when the process is locked onto a no-internet
        // camera Wi-Fi AP; otherwise let Android use the active Wi-Fi/5G route
        // directly (avoids a 4s cellular bind stall on normal networks).
        var cellularBound = false;
        if (!kIsWeb && requireCellularRoute) {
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
              '当前设备连接着无外网的相机 Wi-Fi，且未检测到可用的 5G / 蜂窝移动网络，无法经 5G 云快传。请改用「附近互传 / 系统分享」，或「断开相机 Wi-Fi，改开热点扫码」。',
              reason: CloudDropFailureReason.noCellularOrInternet,
            );
          }
        }

        _stage = GuestDropStage.uploading;
        _safeNotify();

        late final CloudDropUploadResult relayRes;
        try {
          final customUploader = _customCloudUploader;
          if (customUploader != null) {
            relayRes = await customUploader(
              relayBaseUrl: _cloudRelayUrl,
              photos: _activePhotos,
              photographerCard: effectivePhotographerCard,
              ttlMinutes: _ttlMinutes,
            );
          } else {
            final uploaderFn =
                _progressiveCloudUploader ?? uploadGuestDropToRelay;
            relayRes = await uploaderFn(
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
                if (idx >= 0 && idx < _photoSlots.length) {
                  _photoSlots[idx] = _photoSlots[idx].copyWith(
                    status: GuestDropPhotoUploadStatus.ready,
                    progress: 1.0,
                    shareUrl: link.url,
                    clearError: true,
                  );
                }
                // Progressive QR (Opus §5.2): as soon as photo #1 is ready,
                // surface the active session & QR immediately while #2..N keep uploading!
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
              },
              onPhotoFailed: (idx, err) {
                if (idx >= 0 && idx < _photoSlots.length) {
                  _photoSlots[idx] = _photoSlots[idx].copyWith(
                    status: GuestDropPhotoUploadStatus.failed,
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
        _cloudSession = relayRes;
        _activeSessionMode = GuestDropMode.cloudRelay;
        _activeToken = relayRes.token;
        _activeShareUrl = relayRes.shareUrl;
        _activePhotoLinks = relayRes.photoLinks;
        if (_photoSlots.length == preparedCopy.length) {
          for (var i = 0; i < _photoSlots.length; i++) {
            if (_photoSlots[i].status != GuestDropPhotoUploadStatus.failed) {
              final urlForSlot = i < relayRes.photoLinks.length
                  ? relayRes.photoLinks[i].url
                  : relayRes.shareUrl;
              _photoSlots[i] = _photoSlots[i].copyWith(
                status: GuestDropPhotoUploadStatus.ready,
                progress: 1.0,
                shareUrl: urlForSlot,
                clearError: true,
              );
            }
          }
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

    var cellularBound = false;
    try {
      if (!kIsWeb && _lastRequireCellularRoute) {
        cellularBound = await _native.bindToCellularInternet();
      }
      final link = await uploadSinglePhotoViaBuiltIn(
        photo: photo,
        index: index,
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
    } finally {
      if (!kIsWeb && cellularBound) {
        unawaited(_native.unbindCellularInternet());
      }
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
    return GuestDropHtmlBuilder.buildPickupPageHtml(
      token: _activeToken!,
      photos: _activePhotos,
      expiresAt: _expiresAt!,
      photographerCard: _photographerCard,
      embeddedPreviewDataUri: true,
    );
  }

  Future<void> destroySession() async {
    final sub = _serverSub;
    final lan = _lanServer;
    final cloud = _cloudSession;

    _serverSub = null;
    _lanServer = null;
    _cloudSession = null;

    _activePhotos = const [];
    _pendingFallbackPhotos = const [];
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
        'sendOriginalRaw': _sendOriginalRaw,
        'hasShownCardSetupPrompt': _hasShownCardSetupPrompt,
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
    unawaited(destroySession());
    super.dispose();
  }
}
