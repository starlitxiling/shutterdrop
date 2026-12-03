import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../share/exif_watermark_renderer.dart';
import 'ble_gps_controller.dart';
import 'native_usb_session.dart';
import 'platform_bridge.dart';
import 'saved_camera_store.dart';
import 'transfer_ledger.dart';

enum MediaFilter {
  all,
  picked,
  jpeg,
  raw,
  video,
  untransferred,
}

enum TransferStatus {
  queued,
  downloading,
  completed,
  failed,
  cancelled,
}

enum WakeupPhase {
  idle,
  bleWaking,
  bindingWifi,
  connectingHighSpeed,
  ready,
}

class InstantPreviewData {
  const InstantPreviewData({
    required this.jpegBytes,
    required this.sourceLabel,
    this.exif,
  });

  final Uint8List jpegBytes;
  final String sourceLabel;
  final CameraExifInfo? exif;
}

class TransferTaskItem {
  TransferTaskItem({
    required this.item,
    this.status = TransferStatus.queued,
    this.bytesReceived = 0,
    this.speedBytesPerSec = 0,
    this.errorMessage,
    this.savedLocation,
    this.localFilePath,
    this.previewBytes,
  });

  final CameraMediaItem item;
  TransferStatus status;
  int bytesReceived;
  double speedBytesPerSec;
  String? errorMessage;
  String? savedLocation;
  String? localFilePath;
  Uint8List? previewBytes;
  final CancelToken cancelToken = CancelToken();

  double get progress => item.sizeBytes > 0
      ? (bytesReceived / item.sizeBytes).clamp(0.0, 1.0)
      : 0.0;
}

class CameraSessionController extends ChangeNotifier {
  CameraSessionController({
    TransferLedger? ledger,
    SavedCameraStore? savedCameras,
    ShutterDropNative? native,
    Future<CameraSession> Function(CameraBrand brand)? simulatorStarter,
    Future<FtpPushSession> Function()? ftpStarter,
  })  : _ledger = ledger ?? TransferLedger(native: native),
        _native = native ?? ShutterDropNative.instance,
        _savedCameras = savedCameras ?? SavedCameraStore(native: native),
        _ownsSavedCameras = savedCameras == null,
        _simulatorStarter = simulatorStarter ?? createSimulatorSession,
        _ftpStarter = ftpStarter ?? startPlatformFtpReceiver {
    _savedCameras.addListener(_safeNotify);
  }

  final TransferLedger _ledger;
  final ShutterDropNative _native;
  final SavedCameraStore _savedCameras;
  final bool _ownsSavedCameras;
  final Future<CameraSession> Function(CameraBrand brand) _simulatorStarter;
  final Future<FtpPushSession> Function() _ftpStarter;

  CameraSession? _session;
  StreamSubscription<NativeEvent>? _nativeSub;
  StreamSubscription<CameraSessionEvent>? _sessionSub;

  bool _isConnecting = false;
  bool _isLoadingMedia = false;
  bool _isSharing = false;
  bool _isPowerOffSession = false;
  int _connectGeneration = 0;
  WakeupPhase _wakeupPhase = WakeupPhase.idle;
  String? _wakeupStatusMessage;
  String? _smartConnectStepMessage;
  String? _statusError;
  String? _lastSleepNotice;
  String? _lastShareFeedback;
  String? _localIpAddress;

  List<NativeUsbCamera> _usbCameras = const [];
  List<CameraStorage> _storages = const [];
  List<CameraMediaItem> _allMedia = const [];
  final Map<String, Uint8List> _thumbCache = {};
  final Set<String> _thumbInFlight = {};
  final Map<String, InstantPreviewData> _largePreviewCache = {};

  String? _selectedStorageId;
  MediaFilter _mediaFilter = MediaFilter.all;
  final Set<String> _selectedIds = {};

  final List<TransferTaskItem> _tasks = [];
  bool _processingQueue = false;
  bool _disposed = false;
  int _totalTransferredBytes = 0;
  double _currentSpeedBytesPerSec = 0;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  SavedCameraStore get savedCameras => _savedCameras;
  bool get isConnected => _session?.isConnected == true;
  bool get isConnecting => _isConnecting;
  bool get isLoadingMedia => _isLoadingMedia;
  bool get isSharing => _isSharing;
  bool get isPowerOffSession => _isPowerOffSession;
  WakeupPhase get wakeupPhase => _wakeupPhase;
  String? get wakeupStatusMessage => _wakeupStatusMessage;
  String? get smartConnectStepMessage => _smartConnectStepMessage;
  String? get statusError => _statusError;
  String? get lastSleepNotice => _lastSleepNotice;
  String? get lastShareFeedback => _lastShareFeedback;
  String? get localIpAddress => _localIpAddress;

  CameraBrand get activeBrand => _session?.brand ?? CameraBrand.generic;
  CameraConnectionKind? get connectionKind => _session?.connectionKind;
  CameraCapabilities get capabilities =>
      _session?.capabilities ?? const CameraCapabilities();
  String get cameraModel => _session?.cameraModel ?? '未连接相机';
  String get transportBadge => _session?.transportLabel ?? '离线';

  List<NativeUsbCamera> get usbCameras => _usbCameras;
  List<CameraStorage> get storages => _storages;
  String? get selectedStorageId => _selectedStorageId;
  MediaFilter get mediaFilter => _mediaFilter;
  Set<String> get selectedIds => Set.unmodifiable(_selectedIds);
  List<TransferTaskItem> get tasks => List.unmodifiable(_tasks);
  int get totalTransferredBytes => _totalTransferredBytes;
  double get currentSpeedMBps => _currentSpeedBytesPerSec / (1024 * 1024);

  int get activeTransferCount => _tasks
      .where(
        (t) =>
            t.status == TransferStatus.queued ||
            t.status == TransferStatus.downloading,
      )
      .length;

  int get completedTransferCount =>
      _tasks.where((t) => t.status == TransferStatus.completed).length;

  int get pickedCount => _allMedia.where(isPicked).length;

  bool isTransferred(CameraMediaItem item) => _ledger.contains(item.dedupKey);
  bool isPicked(CameraMediaItem item) => _ledger.isPicked(item.dedupKey);

  void clearStatusError() {
    if (_statusError == null) return;
    _statusError = null;
    _safeNotify();
  }

  void clearSleepNotice() {
    if (_lastSleepNotice == null) return;
    _lastSleepNotice = null;
    _safeNotify();
  }

  bool _isConnectCancelled(int generation) =>
      _disposed || generation != _connectGeneration;

  Future<void> _unbindCameraWifiSafely() async {
    try {
      await _native.unbindCameraWifi();
    } catch (e) {
      debugPrint('ShutterDrop unbindCameraWifi error: $e');
    }
  }

  Future<void> cancelSmartConnect() async {
    _connectGeneration++;
    _isConnecting = false;
    _smartConnectStepMessage = null;
    _wakeupPhase = WakeupPhase.idle;
    _wakeupStatusMessage = null;
    _statusError = '已取消连接';
    _safeNotify();
    try {
      await _native.cancelWifiBind();
    } catch (e) {
      debugPrint('ShutterDrop cancelWifiBind error: $e');
    }
    await _unbindCameraWifiSafely();
  }

  Future<String?> refreshLocalIpAddress() async {
    final ip = await _native.getLocalIpAddress();
    if (ip != null && ip.trim().isNotEmpty) {
      _localIpAddress = ip.trim();
      _safeNotify();
    }
    return _localIpAddress;
  }

  void _setSmartConnectStep(String? message) {
    _smartConnectStepMessage = message;
    _safeNotify();
  }

  static WifiProtocol _protocolForBrand(CameraBrand brand) {
    return switch (brand) {
      CameraBrand.nikon => WifiProtocol.nikonPtpIp,
      CameraBrand.canon => WifiProtocol.canonCcapi,
      CameraBrand.sony => WifiProtocol.sonyHttp,
      CameraBrand.fujifilm => WifiProtocol.fujifilmPtpIp,
      CameraBrand.hasselblad || CameraBrand.generic => WifiProtocol.nikonPtpIp,
    };
  }

  static String _shortBrandLabel(CameraBrand brand) {
    return switch (brand) {
      CameraBrand.nikon => '尼康',
      CameraBrand.hasselblad => '哈苏',
      CameraBrand.sony => '索尼',
      CameraBrand.canon => '佳能',
      CameraBrand.fujifilm => '富士',
      CameraBrand.generic => '相机',
    };
  }

  Future<void> _ensureSavedCamerasLoaded() async {
    if (!_savedCameras.isLoaded) {
      await _savedCameras.load();
    }
  }

  Future<void> _rememberConnectedCamera({
    required CameraBrand brand,
    String wifiSsid = '',
    String wifiPassphrase = '',
    String gatewayHost = '',
    BleGpsController? ble,
    bool overwriteEmptyPassphrase = false,
  }) async {
    if (brand == CameraBrand.generic) return;
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    final resolvedHost = gatewayHost.trim().isNotEmpty
        ? gatewayHost.trim()
        : profile.defaultGatewayHost;
    await _savedCameras.rememberCamera(
      SavedCameraProfile(
        brand: brand,
        displayName: _session?.cameraModel ?? brand.displayName,
        wifiSsid: wifiSsid.trim(),
        wifiPassphrase: wifiPassphrase,
        lastGatewayHost: resolvedHost,
        bleDeviceId: ble?.connectedDeviceId,
        bleDeviceName: ble?.connectedDeviceName,
        lastConnectedAt: DateTime.now(),
      ),
      overwriteEmptyPassphrase: overwriteEmptyPassphrase,
    );
  }

  Future<CameraSession?> _tryConnectWifiProtocol({
    required WifiProtocol protocol,
    required String host,
    required int port,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final trimmedHost = host.trim();
    if (trimmedHost.isEmpty) return null;
    try {
      return await connectWifiCameraSession(
        protocol: protocol,
        host: trimmedHost,
        port: port,
      ).timeout(timeout);
    } on TimeoutException {
      return null;
    } on UnsupportedError {
      return null;
    } catch (_) {
      return null;
    }
  }

  List<CameraMediaItem> get filteredMedia {
    return _allMedia.where((item) {
      if (_selectedStorageId != null && item.storageId != _selectedStorageId) {
        return false;
      }
      return switch (_mediaFilter) {
        MediaFilter.all => true,
        MediaFilter.picked => isPicked(item),
        MediaFilter.jpeg => item.mediaKind == MediaKind.jpeg,
        MediaFilter.raw => item.mediaKind == MediaKind.raw,
        MediaFilter.video => item.mediaKind == MediaKind.video,
        MediaFilter.untransferred => !isTransferred(item),
      };
    }).toList(growable: false);
  }

  Future<void> init() async {
    await _ledger.load();
    await _ensureSavedCamerasLoaded();
    _nativeSub ??= _native.nativeEvents.listen(_onNativeEvent);
    await refreshUsbCameras();
    _localIpAddress = await _native.getLocalIpAddress();
  }

  void _onNativeEvent(NativeEvent event) {
    if (event.type == 'usb_attached' || event.type == 'usb_detached') {
      unawaited(refreshUsbCameras());
    } else if (event.type == 'usb_transfer_progress') {
      final handleNum = (event.payload['handle'] as num?)?.toInt();
      final bytes = (event.payload['bytesReceived'] as num?)?.toInt();
      if (handleNum != null && bytes != null) {
        final targetId = PtpEngine.formatHandleId(handleNum);
        for (final t in _tasks) {
          if (t.item.id == targetId &&
              t.status == TransferStatus.downloading) {
            t.bytesReceived = bytes;
            notifyListeners();
            break;
          }
        }
      }
    }
  }

  Future<void> refreshUsbCameras() async {
    _usbCameras = await _native.listUsbCameras();
    _safeNotify();
  }

  Future<bool> _attachSession(CameraSession session) async {
    _session = session;
    _sessionSub = session.events.listen(_onSessionEvent);
    _storages = await session.listStorages();
    await reloadMedia();
    return true;
  }

  void _onSessionEvent(CameraSessionEvent event) {
    if (event is MediaAddedEvent) {
      if (event.item != null) {
        _allMedia = [event.item!, ..._allMedia];
        _tasks.insert(
          0,
          TransferTaskItem(
            item: event.item!,
            status: TransferStatus.completed,
            bytesReceived: event.item!.sizeBytes,
            savedLocation: 'FTP 实时入库',
          ),
        );
        _totalTransferredBytes += event.item!.sizeBytes;
        unawaited(_ledger.markTransferred(event.item!.dedupKey));
        notifyListeners();
      } else {
        unawaited(reloadMedia());
      }
    }
  }

  /// Runs the 5-level SnapBridge-style auto-connect waterfall:
  /// 1) USB-C direct camera check
  /// 2) Already joined camera Wi-Fi (auto gateway discovery)
  /// 3) BLE wakeup + remembered camera hotspot credentials
  /// 4) Brand-prefix Android Wi-Fi picker (no SSID memorization needed)
  /// 5) Direct default gateway fallback + calm actionable guidance
  Future<bool> smartDownloadConnect({
    required CameraBrand brand,
    required BleGpsController ble,
    String? overrideHost,
    int? overridePort,
    String? overrideSsid,
    String? overridePassphrase,
  }) async {
    final gen = ++_connectGeneration;
    _lastSleepNotice = null;
    await _ensureSavedCamerasLoaded();
    if (_isConnectCancelled(gen)) return false;
    await disconnect();
    if (_isConnectCancelled(gen)) return false;

    _isConnecting = true;
    _statusError = null;
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    final protocol = _protocolForBrand(brand);
    final saved = _savedCameras.forBrand(brand);
    final brandLabel = _shortBrandLabel(brand);
    final targetPort = overridePort ?? protocol.defaultPort;
    final cleanOverrideHost = overrideHost?.trim() ?? '';
    final cleanOverrideSsid = overrideSsid?.trim() ?? '';
    final cleanOverridePass = overridePassphrase ?? '';
    final preferredPass = cleanOverridePass.isNotEmpty
        ? cleanOverridePass
        : (saved?.wifiPassphrase ?? '');
    var usbAttemptFailed = false;
    var skippedPrefixDueToEmptyPass = false;

    _safeNotify();

    try {
      // Level 1: USB-C Wired (fastest, zero Wi-Fi friction)
      _setSmartConnectStep('正在检测数据线相机…');
      await refreshUsbCameras();
      if (_isConnectCancelled(gen)) return false;
      if (_usbCameras.isNotEmpty) {
        final device = _usbCameras.first;
        _setSmartConnectStep('已检测到 ${device.productName}，正在建立高速数据线连接…');
        try {
          final usbSession = NativeUsbCameraSession(
            device: device,
            native: _native,
          );
          await usbSession.connect();
          if (_isConnectCancelled(gen)) {
            await usbSession.disconnect();
            return false;
          }
          final ok = await _attachSession(usbSession);
          if (_isConnectCancelled(gen)) {
            await disconnect();
            return false;
          }
          if (ok) {
            await _rememberConnectedCamera(
              brand: usbSession.brand != CameraBrand.generic
                  ? usbSession.brand
                  : brand,
              ble: ble,
            );
            return true;
          }
        } catch (_) {
          usbAttemptFailed = true;
        }
      }

      if (_isConnectCancelled(gen)) return false;

      // Level 2: Already on camera Wi-Fi
      _setSmartConnectStep('正在检测当前相机 Wi-Fi…');
      final currentBind = await _native.bindToCurrentCameraWifi();
      if (_isConnectCancelled(gen)) {
        if (currentBind.bound) {
          await _unbindCameraWifiSafely();
        }
        return false;
      }
      if (currentBind.bound) {
        final candidateHosts = <String>{
          if (cleanOverrideHost.isNotEmpty) cleanOverrideHost,
          if (currentBind.gatewayIp != null &&
              currentBind.gatewayIp!.trim().isNotEmpty)
            currentBind.gatewayIp!.trim(),
          if (saved != null && saved.lastGatewayHost.trim().isNotEmpty)
            saved.lastGatewayHost.trim(),
          profile.defaultGatewayHost,
        }.toList(growable: false);

        for (final host in candidateHosts) {
          if (_isConnectCancelled(gen)) {
            await _unbindCameraWifiSafely();
            return false;
          }
          _setSmartConnectStep('已连上相机 Wi-Fi，正在连接$brandLabel机身…');
          final session = await _tryConnectWifiProtocol(
            protocol: protocol,
            host: host,
            port: targetPort,
            timeout: const Duration(seconds: 5),
          );
          if (_isConnectCancelled(gen)) {
            await session?.disconnect();
            await _unbindCameraWifiSafely();
            return false;
          }
          if (session != null && await _attachSession(session)) {
            if (_isConnectCancelled(gen)) {
              await disconnect();
              return false;
            }
            await _rememberConnectedCamera(
              brand: brand,
              wifiSsid: currentBind.ssid ?? saved?.wifiSsid ?? '',
              wifiPassphrase: preferredPass,
              gatewayHost: host,
              ble: ble,
            );
            return true;
          }
        }
        // Protocol probing failed after Wi-Fi bind: unbind immediately so the
        // process is never left stuck on an unreachable Wi-Fi network.
        await _unbindCameraWifiSafely();
      }

      if (_isConnectCancelled(gen)) return false;

      // Level 3: BLE wakeup + remembered Wi-Fi
      var bleWakeTriggered = false;
      if (ble.isConnected || (saved?.hasBleDevice ?? false)) {
        _setSmartConnectStep('正在通过蓝牙唤醒$brandLabel相机…');
        _wakeupPhase = WakeupPhase.bleWaking;
        _safeNotify();

        if (!ble.isConnected && saved?.bleDeviceId != null) {
          await ble.connectByDeviceId(
            saved!.bleDeviceId!,
            deviceName: saved.bleDeviceName,
            serviceUuid: profile.bleServiceUuid,
          );
          if (_isConnectCancelled(gen)) return false;
        }

        if (ble.isConnected) {
          bleWakeTriggered = await ble.triggerWifiWakeup(
            serviceUuid: profile.bleServiceUuid,
            characteristicUuid: profile.wakeupCharacteristicUuid,
            payloadBytes: profile.wakeupPayloadBytes,
          );
          if (_isConnectCancelled(gen)) return false;
          if (bleWakeTriggered) {
            await Future<void>.delayed(
              Duration(milliseconds: ble.isSimulatedBle ? 100 : 2800),
            );
            if (_isConnectCancelled(gen)) return false;
          }
        }

        final knownSsid = cleanOverrideSsid.isNotEmpty
            ? cleanOverrideSsid
            : (saved?.wifiSsid.trim() ?? '');
        if (knownSsid.isNotEmpty) {
          _wakeupPhase = WakeupPhase.bindingWifi;
          _setSmartConnectStep('正在接入已记住的相机热点「$knownSsid」…');
          final bound = await _native.bindToCameraWifi(
            ssid: knownSsid,
            passphrase: preferredPass,
          );
          if (_isConnectCancelled(gen)) {
            if (bound) {
              await _unbindCameraWifiSafely();
            }
            return false;
          }
          if (bound) {
            _wakeupPhase = WakeupPhase.connectingHighSpeed;
            _setSmartConnectStep('热点已接入，正在建立高速通道…');
            final hosts = <String>{
              if (cleanOverrideHost.isNotEmpty) cleanOverrideHost,
              if (saved != null && saved.lastGatewayHost.trim().isNotEmpty)
                saved.lastGatewayHost.trim(),
              profile.defaultGatewayHost,
            }.toList(growable: false);

            for (final host in hosts) {
              if (_isConnectCancelled(gen)) {
                await _unbindCameraWifiSafely();
                return false;
              }
              final session = await _tryConnectWifiProtocol(
                protocol: protocol,
                host: host,
                port: targetPort,
                timeout: const Duration(seconds: 6),
              );
              if (_isConnectCancelled(gen)) {
                await session?.disconnect();
                await _unbindCameraWifiSafely();
                return false;
              }
              if (session != null && await _attachSession(session)) {
                if (_isConnectCancelled(gen)) {
                  await disconnect();
                  return false;
                }
                if (bleWakeTriggered) {
                  _isPowerOffSession = true;
                  _wakeupPhase = WakeupPhase.ready;
                  _wakeupStatusMessage =
                      '关机高速取图已就绪（传完可点「远程休眠」恢复省电待机）';
                }
                await _rememberConnectedCamera(
                  brand: brand,
                  wifiSsid: knownSsid,
                  wifiPassphrase: preferredPass,
                  gatewayHost: host,
                  ble: ble,
                );
                return true;
              }
            }
            await _unbindCameraWifiSafely();
          }
        }
      }

      if (_isConnectCancelled(gen)) return false;

      // Level 4: Brand-prefix auto Wi-Fi picker (only when passphrase is known
      // so WPA2 camera hotspots never cause a guaranteed 25-45s dead hang)
      if (preferredPass.isNotEmpty) {
        final prefixes = profile.wifiSsidPrefixes.isNotEmpty
            ? profile.wifiSsidPrefixes
            : <String>[brand.englishName];
        for (final prefix in prefixes) {
          if (_isConnectCancelled(gen)) return false;
          _setSmartConnectStep('正在搜索附近$brandLabel相机热点（$prefix）…');
          final prefixBind = await _native.bindToCameraWifiByPrefix(
            ssidPrefix: prefix,
            passphrase: preferredPass,
          );
          if (_isConnectCancelled(gen)) {
            if (prefixBind.bound) {
              await _unbindCameraWifiSafely();
            }
            return false;
          }
          if (prefixBind.bound) {
            _setSmartConnectStep('已接入相机热点，正在建立高速通道…');
            final host = cleanOverrideHost.isNotEmpty
                ? cleanOverrideHost
                : (prefixBind.gatewayIp != null &&
                        prefixBind.gatewayIp!.trim().isNotEmpty
                    ? prefixBind.gatewayIp!.trim()
                    : profile.defaultGatewayHost);
            final session = await _tryConnectWifiProtocol(
              protocol: protocol,
              host: host,
              port: targetPort,
              timeout: const Duration(seconds: 6),
            );
            if (_isConnectCancelled(gen)) {
              await session?.disconnect();
              await _unbindCameraWifiSafely();
              return false;
            }
            if (session != null && await _attachSession(session)) {
              if (_isConnectCancelled(gen)) {
                await disconnect();
                return false;
              }
              if (bleWakeTriggered) {
                _isPowerOffSession = true;
                _wakeupPhase = WakeupPhase.ready;
                _wakeupStatusMessage = '关机高速取图已就绪（传完可点「远程休眠」恢复省电待机）';
              }
              await _rememberConnectedCamera(
                brand: brand,
                wifiSsid: prefixBind.ssid ?? saved?.wifiSsid ?? '',
                wifiPassphrase: preferredPass,
                gatewayHost: host,
                ble: ble,
              );
              return true;
            }
            await _unbindCameraWifiSafely();
            break;
          }
        }
      } else {
        skippedPrefixDueToEmptyPass = true;
      }

      if (_isConnectCancelled(gen)) return false;

      // Level 5: Direct default host fallback + calm guidance
      final fallbackHost = cleanOverrideHost.isNotEmpty
          ? cleanOverrideHost
          : (saved != null && saved.lastGatewayHost.trim().isNotEmpty
              ? saved.lastGatewayHost.trim()
              : profile.defaultGatewayHost);
      _setSmartConnectStep('正在尝试直连$brandLabel默认地址…');
      final directSession = await _tryConnectWifiProtocol(
        protocol: protocol,
        host: fallbackHost,
        port: targetPort,
        timeout: const Duration(seconds: 3),
      );
      if (_isConnectCancelled(gen)) {
        await directSession?.disconnect();
        await _unbindCameraWifiSafely();
        return false;
      }
      if (directSession != null && await _attachSession(directSession)) {
        if (_isConnectCancelled(gen)) {
          await disconnect();
          return false;
        }
        await _rememberConnectedCamera(
          brand: brand,
          wifiSsid: saved?.wifiSsid ?? '',
          wifiPassphrase: preferredPass,
          gatewayHost: fallbackHost,
          ble: ble,
        );
        return true;
      }

      if (_isConnectCancelled(gen)) return false;

      _wakeupPhase = WakeupPhase.idle;
      _statusError = usbAttemptFailed
          ? '数据线授权未完成，且未发现$brandLabel相机热点。请重新插拔数据线并点“允许”，或点击下方「相机二维码 / 热点配网」/「打开系统 Wi-Fi 面板」。'
          : skippedPrefixDueToEmptyPass
              ? '未检测到已连接的$brandLabel相机热点。WPA2 加密热点请先点击「打开系统 Wi-Fi 面板」连入相机热点，或通过「相机二维码 / 热点配网」输入热点与密码。'
              : '未自动发现$brandLabel相机。请先打开相机 Wi-Fi 或插上数据线，也可以点击下方「相机二维码 / 热点配网」或「打开系统 Wi-Fi 面板」。';
      await disconnect();
      return false;
    } catch (_) {
      if (_isConnectCancelled(gen)) return false;
      _wakeupPhase = WakeupPhase.idle;
      _statusError =
          '连接$brandLabel相机时未能完成握手。请点击下方「相机二维码 / 热点配网」或「打开系统 Wi-Fi 面板」后再试。';
      await disconnect();
      return false;
    } finally {
      if (!_disposed && gen == _connectGeneration) {
        _isConnecting = false;
        _smartConnectStepMessage = null;
        _safeNotify();
      }
    }
  }

  /// Connects directly from parsed camera-screen Wi-Fi QR credentials and
  /// saves the camera profile so subsequent 1-tap "下载照片" calls reconnect
  /// automatically.
  Future<bool> connectFromWifiQr(
    CameraWifiCredentials creds, {
    required CameraBrand fallbackBrand,
  }) async {
    _lastSleepNotice = null;
    await _ensureSavedCamerasLoaded();
    await disconnect();

    final ssid = creds.ssid.trim();
    if (ssid.isEmpty) {
      _statusError = '未读取到相机 Wi-Fi 名称，请重新扫描或手动填写热点名称。';
      _safeNotify();
      return false;
    }

    final brand = creds.brandHint ??
        CameraWifiQrParser.inferBrandFromSsid(ssid) ??
        fallbackBrand;
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    final protocol = _protocolForBrand(brand);
    final brandLabel = _shortBrandLabel(brand);
    final host = (creds.hostHint != null && creds.hostHint!.trim().isNotEmpty)
        ? creds.hostHint!.trim()
        : profile.defaultGatewayHost;

    _isConnecting = true;
    _statusError = null;
    _setSmartConnectStep('正在接入相机热点「$ssid」…');

    try {
      final bound = await _native.bindToCameraWifi(
        ssid: ssid,
        passphrase: creds.passphrase,
      );
      if (!bound) {
        _statusError =
            '未能接入相机热点「$ssid」。请确认相机仍停留在 Wi-Fi 二维码界面，或先点「打开系统 Wi-Fi 面板」切换热点。';
        await disconnect();
        return false;
      }

      _setSmartConnectStep('热点已连上，正在连接$brandLabel相机…');
      final session = await _tryConnectWifiProtocol(
        protocol: protocol,
        host: host,
        port: protocol.defaultPort,
        timeout: const Duration(seconds: 7),
      );
      if (session == null || !await _attachSession(session)) {
        _statusError =
            '已接入「$ssid」，但$brandLabel相机未响应传输握手。请确认相机处于手机连接待机状态后重试。';
        await disconnect();
        return false;
      }

      await _rememberConnectedCamera(
        brand: brand,
        wifiSsid: ssid,
        wifiPassphrase: creds.passphrase,
        gatewayHost: host,
        overwriteEmptyPassphrase: true,
      );
      return true;
    } catch (_) {
      _statusError =
          '扫码连接「$ssid」未成功。请核对相机屏幕热点与密码，或通过「打开系统 Wi-Fi 面板」手动连接。';
      await disconnect();
      return false;
    } finally {
      _isConnecting = false;
      _smartConnectStepMessage = null;
      _safeNotify();
    }
  }

  Future<bool> connectBrandSimulator(CameraBrand brand) async {
    _lastSleepNotice = null;
    await disconnect();
    _isConnecting = true;
    _statusError = null;
    notifyListeners();

    try {
      final session = await _simulatorStarter(brand);
      return await _attachSession(session);
    } catch (e) {
      _statusError = '启动 ${brand.displayName} 虚拟相机失败: $e';
      await disconnect();
      return false;
    } finally {
      _isConnecting = false;
      notifyListeners();
    }
  }

  Future<bool> connectWifi({
    required WifiProtocol protocol,
    required String host,
    required int port,
    String ssid = '',
    String passphrase = '',
    bool bindOsWifi = false,
  }) async {
    _lastSleepNotice = null;
    await _ensureSavedCamerasLoaded();
    await disconnect();
    _isConnecting = true;
    _statusError = null;
    notifyListeners();

    try {
      if (bindOsWifi && ssid.trim().isNotEmpty) {
        final bound = await _native.bindToCameraWifi(
          ssid: ssid.trim(),
          passphrase: passphrase,
        );
        if (!bound) {
          throw StateError('无法绑定到相机 Wi-Fi "$ssid"');
        }
      }

      final session = await connectWifiCameraSession(
        protocol: protocol,
        host: host.trim(),
        port: port,
      );
      final ok = await _attachSession(session);
      if (ok) {
        await _rememberConnectedCamera(
          brand: protocol.brand,
          wifiSsid: ssid.trim(),
          wifiPassphrase: passphrase,
          gatewayHost: host.trim(),
          overwriteEmptyPassphrase: true,
        );
      }
      return ok;
    } catch (e) {
      _statusError = 'Wi-Fi 连接失败: $e';
      await disconnect();
      return false;
    } finally {
      _isConnecting = false;
      notifyListeners();
    }
  }

  Future<bool> connectUsb([NativeUsbCamera? explicitDevice]) async {
    _lastSleepNotice = null;
    await disconnect();
    _isConnecting = true;
    _statusError = null;
    notifyListeners();

    try {
      final device = explicitDevice ?? _usbCameras.firstOrNull;
      if (device == null) {
        throw StateError('未检测到 USB-C 相机，请确认 OTG 连接线并授予权限');
      }
      final usbSession = NativeUsbCameraSession(device: device, native: _native);
      await usbSession.connect();
      return await _attachSession(usbSession);
    } catch (e) {
      _statusError = 'USB 连接失败: $e';
      await disconnect();
      return false;
    } finally {
      _isConnecting = false;
      notifyListeners();
    }
  }

  Future<bool> startFtpReceiver() async {
    _lastSleepNotice = null;
    await disconnect();
    _isConnecting = true;
    _statusError = null;
    notifyListeners();

    try {
      await refreshLocalIpAddress();
      final ftpSession = await _ftpStarter();
      _localIpAddress ??= ftpSession.listenHost;
      return await _attachSession(ftpSession);
    } catch (e) {
      _statusError = '启动 FTP 接收端失败: $e';
      await disconnect();
      return false;
    } finally {
      _isConnecting = false;
      notifyListeners();
    }
  }

  Future<CameraMediaItem?> simulateFtpPush({
    CameraBrand senderBrand = CameraBrand.sony,
  }) async {
    if (_session is! FtpPushSession) {
      final started = await startFtpReceiver();
      if (!started) return null;
    }
    final ftp = _session;
    if (ftp is! FtpPushSession) return null;
    final item = await ftp.simulateCameraPush(senderBrand: senderBrand);
    _safeNotify();
    return item;
  }

  /// Sends a BLE wakeup pulse to a powered-off camera, then immediately establishes
  /// a high-speed Wi-Fi TCP session (avoiding slow BLE 2MP transfer).
  Future<bool> wakePowerOffCameraAndConnect({
    required CameraBrand brand,
    required BleGpsController ble,
    String host = '',
    int? port,
    String ssid = '',
    String passphrase = '',
    bool simulated = false,
  }) async {
    _lastSleepNotice = null;
    await _ensureSavedCamerasLoaded();
    await disconnect();
    _isConnecting = true;
    _statusError = null;
    final profile = PowerOffWakeupCatalog.forBrand(brand);

    try {
      _wakeupPhase = WakeupPhase.bleWaking;
      final shortUuid = profile.wakeupCharacteristicUuid.length >= 8
          ? profile.wakeupCharacteristicUuid.substring(4, 8)
          : profile.wakeupCharacteristicUuid;
      _wakeupStatusMessage =
          '正在通过 BLE ($shortUuid) 唤醒关机中的 ${brand.displayName} Wi-Fi…';
      notifyListeners();

      if (simulated) {
        await ble.connectSimulatedBle();
        await ble.triggerWifiWakeup(
          serviceUuid: profile.bleServiceUuid,
          characteristicUuid: profile.wakeupCharacteristicUuid,
          payloadBytes: profile.wakeupPayloadBytes,
        );
        _wakeupPhase = WakeupPhase.connectingHighSpeed;
        _wakeupStatusMessage =
            'BLE 唤醒成功，已切换至 ${profile.highSpeedProtocolLabel} 高速直传…';
        notifyListeners();

        final session = await _simulatorStarter(brand);
        final ok = await _attachSession(session);
        if (ok) {
          _isPowerOffSession = true;
          _wakeupPhase = WakeupPhase.ready;
          _wakeupStatusMessage = '关机高速取图已就绪（传完可点「远程休眠」恢复省电待机）';
        }
        return ok;
      }

      if (ble.isConnected) {
        await ble.triggerWifiWakeup(
          serviceUuid: profile.bleServiceUuid,
          characteristicUuid: profile.wakeupCharacteristicUuid,
          payloadBytes: profile.wakeupPayloadBytes,
        );
      } else {
        await _native.bleTriggerWifiWakeup(
          characteristicUuid: profile.wakeupCharacteristicUuid,
        );
      }

      // Give the camera Wi-Fi radio time to come up after the BLE wakeup write.
      await Future<void>.delayed(const Duration(milliseconds: 2500));

      final saved = _savedCameras.forBrand(brand);
      final targetSsid =
          ssid.trim().isNotEmpty ? ssid.trim() : (saved?.wifiSsid.trim() ?? '');
      final targetPass =
          passphrase.isNotEmpty ? passphrase : (saved?.wifiPassphrase ?? '');
      var resolvedGatewayHost =
          host.trim().isNotEmpty ? host.trim() : profile.defaultGatewayHost;

      if (targetSsid.isNotEmpty) {
        _wakeupPhase = WakeupPhase.bindingWifi;
        _wakeupStatusMessage = '正在连接相机热点 "$targetSsid"…';
        notifyListeners();
        final bound = await _native.bindToCameraWifi(
          ssid: targetSsid,
          passphrase: targetPass,
        );
        if (!bound) {
          throw StateError('无法绑定到相机 Wi-Fi "$targetSsid"');
        }
      } else if (profile.wifiSsidPrefixes.isNotEmpty && targetPass.isNotEmpty) {
        _wakeupPhase = WakeupPhase.bindingWifi;
        _wakeupStatusMessage =
            '正在搜索附近${_shortBrandLabel(brand)}相机热点…';
        notifyListeners();
        final prefixBind = await _native.bindToCameraWifiByPrefix(
          ssidPrefix: profile.wifiSsidPrefixes.first,
          passphrase: targetPass,
        );
        if (prefixBind.bound &&
            prefixBind.gatewayIp != null &&
            prefixBind.gatewayIp!.trim().isNotEmpty &&
            host.trim().isEmpty) {
          resolvedGatewayHost = prefixBind.gatewayIp!.trim();
        }
      } else {
        final currentBind = await _native.bindToCurrentCameraWifi();
        if (currentBind.bound &&
            currentBind.gatewayIp != null &&
            currentBind.gatewayIp!.trim().isNotEmpty &&
            host.trim().isEmpty) {
          resolvedGatewayHost = currentBind.gatewayIp!.trim();
        }
      }

      _wakeupPhase = WakeupPhase.connectingHighSpeed;
      _wakeupStatusMessage = '正在建立 ${profile.highSpeedProtocolLabel} 高速通道…';
      notifyListeners();

      final protocol = _protocolForBrand(brand);
      final targetPort = port ?? protocol.defaultPort;
      final session = await connectWifiCameraSession(
        protocol: protocol,
        host: resolvedGatewayHost,
        port: targetPort,
      );
      final ok = await _attachSession(session);
      if (ok) {
        _isPowerOffSession = true;
        _wakeupPhase = WakeupPhase.ready;
        _wakeupStatusMessage = '关机高速取图已就绪（传完可点「远程休眠」恢复省电待机）';
        await _rememberConnectedCamera(
          brand: brand,
          wifiSsid: targetSsid,
          wifiPassphrase: targetPass,
          gatewayHost: resolvedGatewayHost,
          ble: ble,
        );
      }
      return ok;
    } catch (e) {
      _wakeupPhase = WakeupPhase.idle;
      _wakeupStatusMessage = null;
      _statusError = '关机 BLE 唤醒连接失败: $e';
      await disconnect();
      return false;
    } finally {
      _isConnecting = false;
      notifyListeners();
    }
  }

  /// Cuts the Wi-Fi link after finishing a powered-off transfer so the camera
  /// drops Wi-Fi radio power and returns to low-energy BLE standby.
  Future<void> sleepBackAndDisconnect({BleGpsController? ble}) async {
    final brand = activeBrand;
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    if (ble != null && ble.isConnected) {
      await ble.triggerRemoteSleep(
        serviceUuid: profile.bleServiceUuid,
        characteristicUuid: profile.wakeupCharacteristicUuid,
        payloadBytes: profile.sleepPayloadBytes,
      );
    } else {
      ble?.recordCompanionSleep(brand);
    }
    _wakeupStatusMessage = '已发送远程休眠信号：Wi-Fi 射频已断开，相机恢复包内省电待机';
    await disconnect();
    _lastSleepNotice = '已发送远程休眠指令，相机已断开';
    _safeNotify();
  }

  Future<void> disconnect() async {
    _allMedia = const [];
    _storages = const [];
    _thumbCache.clear();
    _thumbInFlight.clear();
    _largePreviewCache.clear();
    _selectedIds.clear();
    _selectedStorageId = null;
    _isPowerOffSession = false;
    _wakeupPhase = WakeupPhase.idle;

    final sub = _sessionSub;
    _sessionSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }

    final current = _session;
    _session = null;
    // Always unbind camera Wi-Fi unconditionally so a failed protocol
    // handshake after Wi-Fi bind never traps the process on a no-internet AP.
    await _unbindCameraWifiSafely();
    if (current != null) {
      await current.disconnect();
    }
    _safeNotify();
  }

  Future<void> reloadMedia() async {
    final session = _session;
    if (session == null || !session.isConnected) return;
    _isLoadingMedia = true;
    notifyListeners();
    try {
      _allMedia = await session.listMedia(limit: 120);
    } catch (e) {
      _statusError = '读取媒体列表失败: $e';
    } finally {
      _isLoadingMedia = false;
      notifyListeners();
    }
  }

  void setStorageFilter(String? storageId) {
    _selectedStorageId = storageId;
    notifyListeners();
  }

  void setMediaFilter(MediaFilter filter) {
    _mediaFilter = filter;
    notifyListeners();
  }

  void toggleSelection(String id) {
    if (_selectedIds.contains(id)) {
      _selectedIds.remove(id);
    } else {
      _selectedIds.add(id);
    }
    notifyListeners();
  }

  Future<void> togglePick(CameraMediaItem item) async {
    final next = !isPicked(item);
    await _ledger.setPicked(item.dedupKey, next);
    notifyListeners();
  }

  void selectAllUntransferred() {
    for (final item in filteredMedia) {
      if (!isTransferred(item)) {
        _selectedIds.add(item.id);
      }
    }
    notifyListeners();
  }

  void clearSelection() {
    _selectedIds.clear();
    notifyListeners();
  }

  Uint8List? cachedThumbnail(String id) => _thumbCache[id];

  Future<Uint8List?> ensureThumbnail(String id) async {
    final existing = _thumbCache[id];
    if (existing != null) return existing;
    if (_thumbInFlight.contains(id)) return null;
    final session = _session;
    if (session == null) return null;
    _thumbInFlight.add(id);

    try {
      final data = await session.getThumbnail(id);
      if (data != null && data.isNotEmpty) {
        _thumbCache[id] = data;
        notifyListeners();
      }
      return data;
    } catch (_) {
      return null;
    } finally {
      _thumbInFlight.remove(id);
    }
  }

  Future<InstantPreviewData?> fetchInstantPreview(CameraMediaItem item) async {
    final cached = _largePreviewCache[item.id];
    if (cached != null) return cached;
    final session = _session;
    if (session == null) return null;

    try {
      final raw = await session.getLargePreview(item.id) ??
          await session.getThumbnail(item.id);
      if (raw == null || raw.isEmpty) return null;
      final extracted = RawPreviewExtractor.extract(
        raw,
        filename: item.filename,
      );
      final data = InstantPreviewData(
        jpegBytes: extracted?.jpegBytes ?? raw,
        sourceLabel: item.isRaw
            ? '${item.formatTag} 内嵌高清预览'
            : (extracted?.sourceLabel ?? item.formatTag),
        exif: extracted?.exif ?? item.exif,
      );
      _largePreviewCache[item.id] = data;
      return data;
    } catch (_) {
      final thumb = _thumbCache[item.id];
      if (thumb == null) return null;
      return InstantPreviewData(
        jpegBytes: thumb,
        sourceLabel: item.formatTag,
        exif: item.exif,
      );
    }
  }

  Future<String> sharePreviewWithWatermark({
    required CameraMediaItem item,
    required WatermarkStyle style,
    ColorFilterPreset? filterPreset,
    double filterIntensity = 1.0,
    bool crossBrandMatch = true,
  }) async {
    _isSharing = true;
    _lastShareFeedback = null;
    notifyListeners();
    try {
      final preview = await fetchInstantPreview(item);
      if (preview == null) {
        throw StateError('无法提取可分享的预览图像');
      }
      final rendered = await ExifWatermarkRenderer.renderCompositePng(
        sourceImageBytes: preview.jpegBytes,
        style: style,
        brand: activeBrand,
        filename: item.filename,
        exif: preview.exif ?? item.exif,
        filterPreset: filterPreset,
        filterIntensity: filterIntensity,
        crossBrandMatch: crossBrandMatch,
      );
      final hasFilter = filterPreset != null &&
          !filterPreset.isIdentity &&
          filterIntensity > 0.001;
      final isPlainJpg = style == WatermarkStyle.none && !hasFilter;
      final baseName = item.filename.contains('.')
          ? item.filename.substring(0, item.filename.lastIndexOf('.'))
          : item.filename;
      final suffix = hasFilter ? '${filterPreset.id}_${style.name}' : style.name;
      final outName = isPlainJpg
          ? '${baseName}_share.jpg'
          : '${baseName}_$suffix.png';
      final feedback = await saveAndShareMediaBytes(
        bytes: rendered,
        filename: outName,
        mimeType: isPlainJpg ? 'image/jpeg' : 'image/png',
        shareText: 'Shot on ${preview.exif?.model ?? cameraModel} · ShutterDrop',
      );
      _lastShareFeedback = feedback;
      return feedback;
    } finally {
      _isSharing = false;
      notifyListeners();
    }
  }

  Future<String> saveFilteredExportToGallery({
    required CameraMediaItem item,
    required WatermarkStyle style,
    ColorFilterPreset? filterPreset,
    double filterIntensity = 1.0,
    bool crossBrandMatch = true,
  }) async {
    _isSharing = true;
    notifyListeners();
    try {
      final preview = await fetchInstantPreview(item);
      if (preview == null) {
        throw StateError('无法提取可导出的图像预览');
      }
      final rendered = await ExifWatermarkRenderer.renderCompositePng(
        sourceImageBytes: preview.jpegBytes,
        style: style,
        brand: activeBrand,
        filename: item.filename,
        exif: preview.exif ?? item.exif,
        filterPreset: filterPreset,
        filterIntensity: filterIntensity,
        crossBrandMatch: crossBrandMatch,
      );
      final hasFilter = filterPreset != null &&
          !filterPreset.isIdentity &&
          filterIntensity > 0.001;
      final isPlainJpg = style == WatermarkStyle.none && !hasFilter;
      final baseName = item.filename.contains('.')
          ? item.filename.substring(0, item.filename.lastIndexOf('.'))
          : item.filename;
      final outName = isPlainJpg
          ? '${baseName}_export.jpg'
          : '${baseName}_graded.png';
      final path = await resolveTempFilePath(outName);
      if (path == null) {
        final kb = (rendered.length / 1024).toStringAsFixed(0);
        _lastShareFeedback = '已合成滤镜成片 ($kb KB · $outName)';
        return _lastShareFeedback!;
      }
      final target = await openDiskStreamTarget(outName);
      if (target != null) {
        target.addChunk(rendered);
        await target.finish();
        final savedLocation = await publishFileToGallery(
          filePath: target.path,
          filename: outName,
          mimeType: isPlainJpg ? 'image/jpeg' : 'image/png',
        );
        _lastShareFeedback = '已导出到 $savedLocation ($outName)';
        return _lastShareFeedback!;
      }
      _lastShareFeedback = '已导出成片 $outName';
      return _lastShareFeedback!;
    } finally {
      _isSharing = false;
      notifyListeners();
    }
  }

  Future<String> shareCompletedTask(TransferTaskItem task) async {
    if (task.localFilePath != null && !task.item.isRaw) {
      final shared = await _native.shareFile(
        filePath: task.localFilePath!,
        mimeType: task.item.mimeType,
        text: 'Shot on $cameraModel · ShutterDrop',
      );
      if (shared) {
        _lastShareFeedback = '已调起系统分享：${task.item.filename}';
        notifyListeners();
        return _lastShareFeedback!;
      }
    }
    return sharePreviewWithWatermark(
      item: task.item,
      style: WatermarkStyle.classicWhite,
    );
  }

  void enqueueSelected() {
    final items = _allMedia
        .where((m) => _selectedIds.contains(m.id))
        .toList(growable: false);
    _selectedIds.clear();
    enqueueItems(items);
  }

  void enqueueItems(List<CameraMediaItem> items) {
    for (final item in items) {
      final alreadyQueued = _tasks.any(
        (t) =>
            t.item.id == item.id &&
            (t.status == TransferStatus.queued ||
                t.status == TransferStatus.downloading),
      );
      if (!alreadyQueued) {
        _tasks.insert(0, TransferTaskItem(item: item));
      }
    }
    notifyListeners();
    if (!_processingQueue) {
      unawaited(_drainQueue());
    }
  }

  Future<void> _drainQueue() async {
    _processingQueue = true;
    try {
      while (true) {
        final next = _tasks
            .where((t) => t.status == TransferStatus.queued)
            .toList()
            .lastOrNull;
        if (next == null) break;
        await _executeTask(next);
      }
    } finally {
      _processingQueue = false;
      _currentSpeedBytesPerSec = 0;
      notifyListeners();
    }
  }

  Future<void> _executeTask(TransferTaskItem task) async {
    if (task.cancelToken.isCancelled) {
      task.status = TransferStatus.cancelled;
      notifyListeners();
      return;
    }
    final session = _session;
    if (session == null) {
      task.status = TransferStatus.failed;
      task.errorMessage = '相机未连接';
      notifyListeners();
      return;
    }

    task.status = TransferStatus.downloading;
    task.errorMessage = null;
    notifyListeners();

    try {
      if (session is NativeUsbCameraSession) {
        final targetPath = await resolveTempFilePath(task.item.filename);
        if (targetPath == null) {
          throw StateError('无法分配本地临时文件');
        }
        final sw = Stopwatch()..start();
        final ok = await session.downloadDirectlyToFile(
          mediaId: task.item.id,
          targetPath: targetPath,
        );
        if (!ok) {
          throw StateError('USB 读取原文件失败');
        }
        final elapsed = sw.elapsedMicroseconds / 1e6;
        task.bytesReceived = task.item.sizeBytes;
        task.speedBytesPerSec =
            elapsed > 0 ? task.item.sizeBytes / elapsed : 0.0;
        task.localFilePath = targetPath;
        task.savedLocation = await publishFileToGallery(
          filePath: targetPath,
          filename: task.item.filename,
          mimeType: task.item.mimeType,
        );
      } else {
        // Stream chunks directly to disk on IO so 200MB .3FR never sits in RAM.
        final diskTarget = await openDiskStreamTarget(task.item.filename);
        var receivedBytes = 0;
        try {
          await session.downloadMedia(
            task.item.id,
            cancelToken: task.cancelToken,
            onChunk: (chunk) {
              receivedBytes += chunk.length;
              diskTarget?.addChunk(chunk);
            },
            onProgress: (p) {
              task.bytesReceived = p.bytesReceived;
              task.speedBytesPerSec = p.bytesPerSecond;
              _currentSpeedBytesPerSec = p.bytesPerSecond;
              notifyListeners();
            },
          );
          if (diskTarget != null) {
            await diskTarget.finish();
            task.localFilePath = diskTarget.path;
            task.savedLocation = await publishFileToGallery(
              filePath: diskTarget.path,
              filename: task.item.filename,
              mimeType: task.item.mimeType,
            );
          } else {
            task.savedLocation = '内存校验通过 ($receivedBytes B)';
          }
          task.bytesReceived = receivedBytes;
        } catch (e) {
          await diskTarget?.finish();
          rethrow;
        }
      }

      task.status = TransferStatus.completed;
      _totalTransferredBytes += task.item.sizeBytes;
      await _ledger.markTransferred(task.item.dedupKey);
    } catch (e) {
      if (task.cancelToken.isCancelled) {
        task.status = TransferStatus.cancelled;
      } else {
        task.status = TransferStatus.failed;
        task.errorMessage = e.toString();
      }
    }
    notifyListeners();
  }

  void cancelTask(TransferTaskItem task) {
    task.cancelToken.cancel();
    if (task.status == TransferStatus.queued) {
      task.status = TransferStatus.cancelled;
      notifyListeners();
    }
  }

  void retryTask(TransferTaskItem task) {
    _tasks.remove(task);
    enqueueItems([task.item]);
  }

  void clearCompletedTasks() {
    _tasks.removeWhere(
      (t) =>
          t.status == TransferStatus.completed ||
          t.status == TransferStatus.cancelled,
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _savedCameras.removeListener(_safeNotify);
    if (_ownsSavedCameras) {
      _savedCameras.dispose();
    }
    _nativeSub?.cancel();
    _sessionSub?.cancel();
    unawaited(disconnect());
    super.dispose();
  }
}
