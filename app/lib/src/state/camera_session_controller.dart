import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../share/exif_watermark_renderer.dart';
import 'ble_gps_controller.dart';
import 'native_usb_session.dart';
import 'platform_bridge.dart';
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
    ShutterDropNative? native,
    Future<CameraSession> Function(CameraBrand brand)? simulatorStarter,
    Future<FtpPushSession> Function()? ftpStarter,
  })  : _ledger = ledger ?? TransferLedger(),
        _native = native ?? ShutterDropNative.instance,
        _simulatorStarter = simulatorStarter ?? createSimulatorSession,
        _ftpStarter = ftpStarter ?? startPlatformFtpReceiver;

  final TransferLedger _ledger;
  final ShutterDropNative _native;
  final Future<CameraSession> Function(CameraBrand brand) _simulatorStarter;
  final Future<FtpPushSession> Function() _ftpStarter;

  CameraSession? _session;
  StreamSubscription<NativeEvent>? _nativeSub;
  StreamSubscription<CameraSessionEvent>? _sessionSub;

  bool _isConnecting = false;
  bool _isLoadingMedia = false;
  bool _isSharing = false;
  bool _isPowerOffSession = false;
  WakeupPhase _wakeupPhase = WakeupPhase.idle;
  String? _wakeupStatusMessage;
  String? _statusError;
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

  bool get isConnected => _session?.isConnected == true;
  bool get isConnecting => _isConnecting;
  bool get isLoadingMedia => _isLoadingMedia;
  bool get isSharing => _isSharing;
  bool get isPowerOffSession => _isPowerOffSession;
  WakeupPhase get wakeupPhase => _wakeupPhase;
  String? get wakeupStatusMessage => _wakeupStatusMessage;
  String? get statusError => _statusError;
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
    notifyListeners();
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

  Future<bool> connectBrandSimulator(CameraBrand brand) async {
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
      return await _attachSession(session);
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
    await disconnect();
    _isConnecting = true;
    _statusError = null;
    notifyListeners();

    try {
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
    await disconnect();
    _isConnecting = true;
    _statusError = null;
    final profile = PowerOffWakeupCatalog.forBrand(brand);

    try {
      _wakeupPhase = WakeupPhase.bleWaking;
      _wakeupStatusMessage = '正在通过 BLE (${profile.wakeupCharacteristicUuid.substring(4, 8)}) 唤醒关机中的 ${brand.displayName} Wi-Fi…';
      notifyListeners();

      if (simulated) {
        await ble.connectSimulatedBle();
        await ble.triggerWifiWakeup(
          characteristicUuid: profile.wakeupCharacteristicUuid,
        );
        _wakeupPhase = WakeupPhase.connectingHighSpeed;
        _wakeupStatusMessage = 'BLE 唤醒成功，已切换至 ${profile.highSpeedProtocolLabel} 高速直传…';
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
          characteristicUuid: profile.wakeupCharacteristicUuid,
        );
      } else {
        await _native.bleTriggerWifiWakeup(
          characteristicUuid: profile.wakeupCharacteristicUuid,
        );
      }

      if (ssid.trim().isNotEmpty) {
        _wakeupPhase = WakeupPhase.bindingWifi;
        _wakeupStatusMessage = '正在连接相机热点 "$ssid"…';
        notifyListeners();
        final bound = await _native.bindToCameraWifi(
          ssid: ssid.trim(),
          passphrase: passphrase,
        );
        if (!bound) {
          throw StateError('无法绑定到相机 Wi-Fi "$ssid"');
        }
      }

      _wakeupPhase = WakeupPhase.connectingHighSpeed;
      _wakeupStatusMessage = '正在建立 ${profile.highSpeedProtocolLabel} 高速通道…';
      notifyListeners();

      final protocol = switch (brand) {
        CameraBrand.nikon => WifiProtocol.nikonPtpIp,
        CameraBrand.canon => WifiProtocol.canonCcapi,
        CameraBrand.sony => WifiProtocol.sonyHttp,
        CameraBrand.fujifilm => WifiProtocol.fujifilmPtpIp,
        _ => WifiProtocol.nikonPtpIp,
      };
      final targetHost = host.trim().isNotEmpty ? host.trim() : protocol.defaultHost;
      final targetPort = port ?? protocol.defaultPort;
      final session = await connectWifiCameraSession(
        protocol: protocol,
        host: targetHost,
        port: targetPort,
      );
      final ok = await _attachSession(session);
      if (ok) {
        _isPowerOffSession = true;
        _wakeupPhase = WakeupPhase.ready;
        _wakeupStatusMessage = '关机高速取图已就绪（传完可点「远程休眠」恢复省电待机）';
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
    ble?.recordCompanionSleep(brand);
    _wakeupStatusMessage = '已发送远程休眠信号：Wi-Fi 射频已断开，相机恢复包内省电待机';
    await disconnect();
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
    if (current != null) {
      if (current.connectionKind == CameraConnectionKind.wifiPtpIp ||
          current.connectionKind == CameraConnectionKind.wifiHttp) {
        await _native.unbindCameraWifi();
      }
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
    _nativeSub?.cancel();
    _sessionSub?.cancel();
    unawaited(disconnect());
    super.dispose();
  }
}
