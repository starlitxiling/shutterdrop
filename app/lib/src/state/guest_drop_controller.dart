import 'dart:async';
import 'dart:convert';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../share/cloud_drop_uploader.dart';
import '../share/exif_watermark_renderer.dart';
import '../share/guest_drop_server.dart';
import 'camera_session_controller.dart';
import 'filter_library_controller.dart';

typedef GuestDropLanStarter = Future<GuestDropServerHandle> Function({
  required List<GuestDropPhoto> photos,
  required PhotographerCard photographerCard,
  required int ttlMinutes,
  String? advertisedIp,
});

/// Orchestrates zero-WeChat face-to-face Guest Drop sharing over either:
/// 1. Offline LAN / Phone Hotspot HTTP direct pickup (`GuestDropMode.lanHotspot`)
/// 2. 5G Ephemeral Cloud Relay (`GuestDropMode.cloudRelay`)
class GuestDropController extends ChangeNotifier {
  GuestDropController({
    ShutterDropNative? native,
    GuestDropLanStarter? lanServerStarter,
  })  : _native = native ?? ShutterDropNative.instance,
        _lanServerStarter = lanServerStarter ?? startPlatformGuestDropServer;

  static const _settingsKey = 'shutterdrop_guest_drop_settings_v1';

  final ShutterDropNative _native;
  final GuestDropLanStarter _lanServerStarter;

  GuestDropMode _mode = GuestDropMode.lanHotspot;
  int _ttlMinutes = 15;
  WatermarkStyle _watermarkStyle = WatermarkStyle.classicWhite;
  PhotographerCard _photographerCard = const PhotographerCard();
  String _hotspotSsid = 'ShutterDrop_AP';
  String _hotspotPassword = '';
  String _cloudRelayUrl = '';

  bool _isBusy = false;
  bool _loaded = false;
  bool _disposed = false;
  bool _showWifiQr = false;
  String? _lastError;
  String? _statusNote;

  GuestDropServerHandle? _lanServer;
  StreamSubscription<GuestDropServerEvent>? _serverSub;
  CloudDropUploadResult? _cloudSession;

  List<GuestDropPhoto> _activePhotos = const <GuestDropPhoto>[];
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
  PhotographerCard get photographerCard => _photographerCard;
  String get hotspotSsid => _hotspotSsid;
  String get hotspotPassword => _hotspotPassword;
  String get cloudRelayUrl => _cloudRelayUrl;

  bool get isBusy => _isBusy;
  bool get hasActiveSession =>
      _activeShareUrl != null &&
      _expiresAt != null &&
      DateTime.now().isBefore(_expiresAt!);
  bool get showWifiQr => _showWifiQr;
  String? get lastError => _lastError;
  String? get statusNote => _statusNote;

  List<GuestDropPhoto> get activePhotos =>
      List<GuestDropPhoto>.unmodifiable(_activePhotos);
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
    return _activeShareUrl;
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
    }
    _lastError = null;
    notifyListeners();
  }

  void setTtlMinutes(int minutes) {
    _ttlMinutes = minutes.clamp(1, 180);
    notifyListeners();
  }

  void setWatermarkStyle(WatermarkStyle style) {
    _watermarkStyle = style;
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
    _statusNote = null;
    notifyListeners();

    try {
      final appliedStyle = watermarkStyleOverride ?? _watermarkStyle;
      final appliedFilter = filters.exportPreset;
      final appliedIntensity = filters.intensity;
      final filterLabel = (appliedFilter != null &&
              !appliedFilter.isIdentity &&
              appliedIntensity > 0.001)
          ? appliedFilter.name
          : null;

      final prepared = <GuestDropPhoto>[];
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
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

        final needsPng = appliedStyle != WatermarkStyle.none ||
            filterLabel != null;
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

      final freshIp = await cam.refreshLocalIpAddress();
      return await startDropFromPhotos(
        prepared,
        advertisedIp: freshIp,
      );
    } catch (e) {
      _lastError = '生成现场送图码失败: $e';
      return false;
    } finally {
      _isBusy = false;
      _safeNotify();
    }
  }

  /// Starts the LAN HTTP server or uploads to 5G cloud relay for prepared photos.
  Future<bool> startDropFromPhotos(
    List<GuestDropPhoto> photos, {
    String? advertisedIp,
  }) async {
    if (photos.isEmpty) return false;
    await destroySession();

    _isBusy = true;
    _lastError = null;
    notifyListeners();

    try {
      final freshNativeIp = await _native.getLocalIpAddress();
      final ip = (freshNativeIp != null && freshNativeIp.trim().isNotEmpty)
          ? freshNativeIp.trim()
          : (advertisedIp != null && advertisedIp.trim().isNotEmpty
              ? advertisedIp.trim()
              : null);
      _activePhotos = List<GuestDropPhoto>.from(photos);
      _visitorCount = 0;
      _showWifiQr = false;

      if (_mode == GuestDropMode.lanHotspot) {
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
        final relayRes = await uploadGuestDropToRelay(
          relayBaseUrl: _cloudRelayUrl,
          photos: _activePhotos,
          photographerCard: _photographerCard,
          ttlMinutes: _ttlMinutes,
        );
        _cloudSession = relayRes;
        _activeSessionMode = GuestDropMode.cloudRelay;
        _activeToken = relayRes.token;
        _activeShareUrl = relayRes.shareUrl;
        _expiresAt = relayRes.expiresAt;
        _statusNote = '5G 临时快传已生成：对方无需连热点，扫码即刻下载（$_ttlMinutes 分钟后自动销毁）';
      }

      return true;
    } catch (e) {
      _lastError = '$e';
      _activePhotos = const [];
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
    if (cloud != null && _cloudRelayUrl.isNotEmpty) {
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
