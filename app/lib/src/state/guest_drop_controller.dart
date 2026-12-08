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

/// Orchestrates zero-WeChat face-to-face Guest Drop sharing over either:
/// 1. Zero-config 5G Ephemeral HTTPS Relay (`GuestDropMode.cloudRelay`, default)
/// 2. Offline LAN / Phone Hotspot HTTP direct pickup (`GuestDropMode.lanHotspot`)
class GuestDropController extends ChangeNotifier {
  GuestDropController({
    ShutterDropNative? native,
    GuestDropLanStarter? lanServerStarter,
    CloudDropUploader? cloudUploader,
  })  : _native = native ?? ShutterDropNative.instance,
        _lanServerStarter = lanServerStarter ?? startPlatformGuestDropServer,
        _cloudUploader = cloudUploader ?? uploadGuestDropToRelay;

  static const _settingsKey = 'shutterdrop_guest_drop_settings_v1';
  static const int maxCellularCloudDropBytes = 60 * 1024 * 1024;

  final ShutterDropNative _native;
  final GuestDropLanStarter _lanServerStarter;
  final CloudDropUploader _cloudUploader;

  GuestDropMode _mode = GuestDropMode.cloudRelay;
  int _ttlMinutes = 15;
  WatermarkStyle _watermarkStyle = WatermarkStyle.none;
  bool _sendOriginalRaw = false;
  PhotographerCard _photographerCard = const PhotographerCard();
  String _hotspotSsid = 'ShutterDrop_AP';
  String _hotspotPassword = '';
  String _cloudRelayUrl = '';

  bool _isBusy = false;
  int _preparingIndex = 0;
  int _preparingTotal = 0;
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
  PhotographerCard get photographerCard => _photographerCard;
  String get hotspotSsid => _hotspotSsid;
  String get hotspotPassword => _hotspotPassword;
  String get cloudRelayUrl => _cloudRelayUrl;

  bool get isBusy => _isBusy;
  int get preparingIndex => _preparingIndex;
  int get preparingTotal => _preparingTotal;
  bool get isPreparing => _isBusy && _preparingTotal > 0;
  bool get hasActiveSession =>
      _activeShareUrl != null &&
      _expiresAt != null &&
      DateTime.now().isBefore(_expiresAt!);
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
    if (_activePhotoLinks.length > 1 &&
        _activePhotoLinkIndex >= 0 &&
        _activePhotoLinkIndex < _activePhotoLinks.length) {
      return _activePhotoLinks[_activePhotoLinkIndex].url;
    }
    return _activeShareUrl;
  }

  void selectActivePhotoLink(int index) {
    if (_activePhotoLinks.isEmpty) return;
    final clamped = index.clamp(0, _activePhotoLinks.length - 1);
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

  void setTtlMinutes(int minutes) {
    _ttlMinutes = minutes.clamp(1, 180);
    notifyListeners();
  }

  void setWatermarkStyle(WatermarkStyle style) {
    _watermarkStyle = style;
    notifyListeners();
  }

  void setSendOriginalRaw(bool value) {
    if (_sendOriginalRaw == value) return;
    _sendOriginalRaw = value;
    notifyListeners();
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
    _preparingTotal = items.length;
    _preparingIndex = 0;
    _safeNotify();
    for (var i = 0; i < items.length; i++) {
      _preparingIndex = i + 1;
      _safeNotify();
      final item = items[i];
      if (_sendOriginalRaw && item.isRaw) {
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

      final renderedBytes = await ExifWatermarkRenderer.renderCompositePng(
        sourceImageBytes: preview.jpegBytes,
        style: appliedStyle,
        brand: cam.activeBrand,
        filename: item.filename,
        exif: preview.exif ?? item.exif,
        filterPreset: appliedFilter,
        filterIntensity: appliedIntensity,
        crossBrandMatch: filters.crossBrandMatch,
      );

      final needsPng =
          appliedStyle != WatermarkStyle.none || filterLabel != null;
      final baseName = item.filename.contains('.')
          ? item.filename.substring(0, item.filename.lastIndexOf('.'))
          : item.filename;
      final outName = needsPng ? '${baseName}_drop.png' : '$baseName.jpg';

      prepared.add(
        GuestDropPhoto(
          id: 'p${i + 1}',
          filename: outName,
          mimeType: needsPng ? 'image/png' : 'image/jpeg',
          bytes: renderedBytes,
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

    _isBusy = true;
    _lastError = null;
    _lastFailureReason = null;
    _vpnActiveOnFailure = false;
    _statusNote = null;
    notifyListeners();

    try {
      // Guard huge RAW batches over 5G cloud relay before pulling full RAW bytes.
      if (_mode == GuestDropMode.cloudRelay && _sendOriginalRaw) {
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

      // 1. Fetch & render ALL selected photos while camera Wi-Fi stays bound.
      final prepared = await _preparePhotosFromMedia(
        items: items,
        cam: cam,
        filters: filters,
        watermarkStyleOverride: watermarkStyleOverride,
      );

      final freshIp = _mode == GuestDropMode.lanHotspot
          ? await cam.refreshLocalIpAddress()
          : null;
      return await startDropFromPhotos(
        prepared,
        advertisedIp: freshIp,
        requireCellularRoute:
            cam.connectionKind == CameraConnectionKind.wifiPtpIp,
      );
    } on CloudDropUploadException catch (e) {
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
      _isBusy = false;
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
  }) async {
    if (photos.isEmpty) return false;
    final preparedCopy = List<GuestDropPhoto>.from(photos);
    await destroySession();

    _isBusy = true;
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
          photographerCard: _photographerCard,
          ttlMinutes: _ttlMinutes,
          advertisedIp: ip,
        );
        _lanServer = handle;
        _activeSessionMode = GuestDropMode.lanHotspot;
        _activeToken = handle.token;
        _activeShareUrl = handle.shareUrl;
        _expiresAt = handle.expiresAt;
        _statusNote = kIsWeb
            ? 'Web 沙盒已生成模拟取图口令（真机 Android/iOS 将开启真实局域网服务）'
            : '离线取图服务已就绪：路人连接你的热点或同一 Wi-Fi 后扫码即可保存原图';

        _serverSub = handle.events.listen((event) {
          switch (event.type) {
            case GuestDropServerEventType.pageVisited:
              _visitorCount++;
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
              _activeShareUrl = null;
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

        var cellularBound = false;
        if (!kIsWeb) {
          try {
            cellularBound = await _native.bindToCellularInternet();
          } on Object catch (e) {
            debugPrint('ShutterDrop bindToCellularInternet failed: $e');
          }
          if (!cellularBound && requireCellularRoute) {
            throw const CloudDropUploadException(
              '当前设备连接着无外网的相机 Wi-Fi，且未检测到可用的 5G / 蜂窝移动网络，无法经 5G 云快传。请改用「附近互传 / 系统分享」，或「断开相机 Wi-Fi，改开热点扫码」。',
              reason: CloudDropFailureReason.noCellularOrInternet,
            );
          }
        }
        late final CloudDropUploadResult relayRes;
        try {
          relayRes = await _cloudUploader(
            relayBaseUrl: _cloudRelayUrl,
            photos: _activePhotos,
            photographerCard: _photographerCard,
            ttlMinutes: _ttlMinutes,
          );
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
        _activePhotoLinkIndex = 0;
        _expiresAt = relayRes.expiresAt;
        if (relayRes.photoLinks.length > 1) {
          _statusNote =
              '${relayRes.providerLabel}已就绪：共 ${relayRes.photoLinks.length} 张，对方无需连热点，扫码即可在浏览器保存原图';
        } else if (relayRes.photoLinks.length == 1) {
          _statusNote =
              '${relayRes.providerLabel}已就绪：对方无需连热点，扫码即开网页下载原图';
        } else {
          _statusNote =
              '${relayRes.providerLabel}已生成：对方无需连热点，扫码即刻下载（$_ttlMinutes 分钟后自动销毁）';
        }
      }

      _pendingFallbackPhotos = const <GuestDropPhoto>[];
      return true;
    } on CloudDropUploadException catch (e) {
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
      _activePhotoLinks = const [];
      _activePhotoLinkIndex = 0;
      _activeToken = null;
      _activeShareUrl = null;
      _expiresAt = null;
      return false;
    } finally {
      _isBusy = false;
      _safeNotify();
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
    _activePhotoLinks = const [];
    _activePhotoLinkIndex = 0;
    _activeToken = null;
    _activeShareUrl = null;
    _expiresAt = null;
    _activeSessionMode = null;
    _visitorCount = 0;
    _showWifiQr = false;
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
