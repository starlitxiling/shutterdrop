import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:nikon_ptp/nikon_ptp.dart';
import 'package:zbridge_native/zbridge_native.dart';

import 'platform_bridge.dart';
import 'transfer_ledger.dart';

enum ConnectionMode {
  disconnected,
  usb,
  wifiPtpIp,
  simulator,
}

enum MediaFilter {
  all,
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

class TransferTaskItem {
  TransferTaskItem({
    required this.item,
    this.status = TransferStatus.queued,
    this.bytesReceived = 0,
    this.speedBytesPerSec = 0,
    this.errorMessage,
    this.savedLocation,
  });

  final CameraMediaItem item;
  TransferStatus status;
  int bytesReceived;
  double speedBytesPerSec;
  String? errorMessage;
  String? savedLocation;
  final CancelToken cancelToken = CancelToken();

  double get progress => item.sizeBytes > 0
      ? (bytesReceived / item.sizeBytes).clamp(0.0, 1.0)
      : 0.0;
}

class CameraSessionController extends ChangeNotifier {
  CameraSessionController({
    TransferLedger? ledger,
    ZBridgeNative? native,
    Future<SimulatorHandle> Function()? simulatorStarter,
  })  : _ledger = ledger ?? TransferLedger(),
        _native = native ?? ZBridgeNative.instance,
        _simulatorStarter = simulatorStarter ?? startPlatformZ5Simulator;

  final TransferLedger _ledger;
  final ZBridgeNative _native;
  final Future<SimulatorHandle> Function() _simulatorStarter;

  ConnectionMode _mode = ConnectionMode.disconnected;
  bool _isConnecting = false;
  bool _isLoadingMedia = false;
  String? _statusError;
  String _cameraModel = '未连接相机';
  String _transportBadge = '离线';

  PtpEngine? _engine;
  SimulatorHandle? _simulatorHandle;
  StreamSubscription<NativeEvent>? _nativeSub;

  List<NativeUsbCamera> _usbCameras = const [];
  List<PtpStorageInfo> _storages = const [];
  List<CameraMediaItem> _allMedia = const [];
  final Map<int, Uint8List> _thumbCache = {};
  final Set<int> _thumbInFlight = {};
  final Map<int, Uint8List> _largePreviewCache = {};

  int? _selectedSlot; // null = all slots, 1 = Slot 1, 2 = Slot 2
  MediaFilter _mediaFilter = MediaFilter.all;
  final Set<int> _selectedHandles = {};

  final List<TransferTaskItem> _tasks = [];
  bool _processingQueue = false;
  int _totalTransferredBytes = 0;
  double _currentSpeedBytesPerSec = 0;

  ConnectionMode get mode => _mode;
  bool get isConnected => _mode != ConnectionMode.disconnected;
  bool get isConnecting => _isConnecting;
  bool get isLoadingMedia => _isLoadingMedia;
  String? get statusError => _statusError;
  String get cameraModel => _cameraModel;
  String get transportBadge => _transportBadge;

  List<NativeUsbCamera> get usbCameras => _usbCameras;
  List<PtpStorageInfo> get storages => _storages;
  int? get selectedSlot => _selectedSlot;
  MediaFilter get mediaFilter => _mediaFilter;
  Set<int> get selectedHandles => Set.unmodifiable(_selectedHandles);
  List<TransferTaskItem> get tasks => List.unmodifiable(_tasks);
  int get totalTransferredBytes => _totalTransferredBytes;
  double get currentSpeedMBps => _currentSpeedBytesPerSec / (1024 * 1024);

  int get activeTransferCount => _tasks
      .where((t) =>
          t.status == TransferStatus.queued ||
          t.status == TransferStatus.downloading)
      .length;

  int get completedTransferCount =>
      _tasks.where((t) => t.status == TransferStatus.completed).length;

  bool isTransferred(CameraMediaItem item) => _ledger.contains(item.dedupKey);

  List<CameraMediaItem> get filteredMedia {
    return _allMedia.where((item) {
      if (_selectedSlot != null && item.slotNumber != _selectedSlot) {
        return false;
      }
      return switch (_mediaFilter) {
        MediaFilter.all => true,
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
  }

  void _onNativeEvent(NativeEvent event) {
    if (event.type == 'usb_attached' || event.type == 'usb_detached') {
      unawaited(refreshUsbCameras());
    } else if (event.type == 'usb_transfer_progress') {
      final handle = (event.payload['handle'] as num?)?.toInt();
      final bytes = (event.payload['bytesReceived'] as num?)?.toInt();
      if (handle != null && bytes != null) {
        for (final t in _tasks) {
          if (t.item.handle == handle &&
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

  Future<bool> connectSimulator() async {
    await disconnect();
    _isConnecting = true;
    _statusError = null;
    notifyListeners();

    try {
      final handle = await _simulatorStarter();
      _simulatorHandle = handle;
      final engine = PtpEngine(handle.transport);
      final info = await engine.connectAndOpenSession();
      _engine = engine;
      _mode = ConnectionMode.simulator;
      _cameraModel = '${info.manufacturer.split(' ').first} ${info.model}';
      _transportBadge = 'Z5 虚拟相机';
      _storages = await engine.getStorages();
      await reloadMedia();
      return true;
    } catch (e) {
      _statusError = '启动虚拟相机失败: $e';
      await disconnect();
      return false;
    } finally {
      _isConnecting = false;
      notifyListeners();
    }
  }

  Future<bool> connectWifi({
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

      final transport = await createTcpPtpIpTransport(host: host, port: port);
      final engine = PtpEngine(transport);
      final info = await engine.connectAndOpenSession();
      _engine = engine;
      _mode = ConnectionMode.wifiPtpIp;
      _cameraModel = '${info.manufacturer.split(' ').first} ${info.model}';
      _transportBadge = 'Wi-Fi PTP/IP · $host';
      _storages = await engine.getStorages();
      await reloadMedia();
      return true;
    } catch (e) {
      _statusError = 'Wi-Fi 连接失败: $e';
      await disconnect();
      return false;
    } finally {
      _isConnecting = false;
      notifyListeners();
    }
  }

  Future<bool> connectUsb([String? deviceId]) async {
    await disconnect();
    _isConnecting = true;
    _statusError = null;
    notifyListeners();

    try {
      final targetId = deviceId ??
          (_usbCameras.isNotEmpty ? _usbCameras.first.deviceId : '');
      final opened = await _native.openUsbSession(targetId);
      if (!opened) {
        throw StateError('未检测到可用 USB-C 相机或未授予 USB 权限');
      }
      _mode = ConnectionMode.usb;
      _cameraModel = 'Nikon Z 5 (USB-C)';
      _transportBadge = 'USB-C 有线直连';
      _storages = const [
        PtpStorageInfo(
          storageId: NikonConstants.z5Slot1StorageId,
          storageType: 4,
          filesystemType: 2,
          accessCapability: 0,
          maxCapacityBytes: 0,
          freeSpaceBytes: 0,
          freeSpaceInImages: 0,
          storageDescription: 'USB Storage',
          volumeLabel: 'Z5_USB',
        ),
      ];
      await reloadMedia();
      return true;
    } catch (e) {
      _statusError = 'USB 连接失败: $e';
      await disconnect();
      return false;
    } finally {
      _isConnecting = false;
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
    _allMedia = const [];
    _storages = const [];
    _thumbCache.clear();
    _thumbInFlight.clear();
    _largePreviewCache.clear();
    _selectedHandles.clear();
    _selectedSlot = null;

    if (_mode == ConnectionMode.usb) {
      await _native.closeUsbSession();
    } else if (_mode == ConnectionMode.wifiPtpIp) {
      await _native.unbindCameraWifi();
    }
    if (_engine != null) {
      await _engine!.disconnectAndClose();
      _engine = null;
    }
    if (_simulatorHandle != null) {
      await _simulatorHandle!.stop();
      _simulatorHandle = null;
    }

    _mode = ConnectionMode.disconnected;
    _cameraModel = '未连接相机';
    _transportBadge = '离线';
    notifyListeners();
  }

  Future<void> reloadMedia() async {
    if (!isConnected) return;
    _isLoadingMedia = true;
    notifyListeners();
    try {
      if (_mode == ConnectionMode.usb) {
        final entries = await _native.usbListMedia(limit: 120);
        _allMedia = entries
            .map(
              (e) => CameraMediaItem(
                handle: e.handle,
                storageId: e.storageId,
                filename: e.filename,
                formatCode: e.formatCode,
                sizeBytes: e.sizeBytes,
                width: e.width,
                height: e.height,
                captureDate: e.captureTimestampMs != null
                    ? DateTime.fromMillisecondsSinceEpoch(e.captureTimestampMs!)
                    : null,
              ),
            )
            .toList(growable: false);
      } else if (_engine != null) {
        _allMedia = await _engine!.listMediaPage(limit: 120, newestFirst: true);
      }
    } catch (e) {
      _statusError = '读取照片列表失败: $e';
    } finally {
      _isLoadingMedia = false;
      notifyListeners();
    }
  }

  void setSlotFilter(int? slot) {
    _selectedSlot = slot;
    notifyListeners();
  }

  void setMediaFilter(MediaFilter filter) {
    _mediaFilter = filter;
    notifyListeners();
  }

  void toggleSelection(int handle) {
    if (_selectedHandles.contains(handle)) {
      _selectedHandles.remove(handle);
    } else {
      _selectedHandles.add(handle);
    }
    notifyListeners();
  }

  void selectAllUntransferred() {
    for (final item in filteredMedia) {
      if (!isTransferred(item)) {
        _selectedHandles.add(item.handle);
      }
    }
    notifyListeners();
  }

  void clearSelection() {
    _selectedHandles.clear();
    notifyListeners();
  }

  Uint8List? cachedThumbnail(int handle) => _thumbCache[handle];

  Future<Uint8List?> ensureThumbnail(int handle) async {
    final existing = _thumbCache[handle];
    if (existing != null) return existing;
    if (_thumbInFlight.contains(handle)) return null;
    _thumbInFlight.add(handle);

    try {
      Uint8List? data;
      if (_mode == ConnectionMode.usb) {
        data = await _native.usbGetThumbnail(handle);
      } else if (_engine != null) {
        data = await _engine!.getThumbnail(handle);
      }
      if (data != null && data.isNotEmpty) {
        _thumbCache[handle] = data;
        notifyListeners();
      }
      return data;
    } catch (_) {
      return null;
    } finally {
      _thumbInFlight.remove(handle);
    }
  }

  Future<Uint8List?> fetchLargePreview(int handle) async {
    final cached = _largePreviewCache[handle];
    if (cached != null) return cached;
    try {
      Uint8List? data;
      if (_mode == ConnectionMode.usb) {
        data = await _native.usbGetLargePreview(handle);
      } else if (_engine != null) {
        data = await _engine!.getLargePreview(handle);
      }
      if (data != null && data.isNotEmpty) {
        _largePreviewCache[handle] = data;
      }
      return data;
    } catch (_) {
      return _thumbCache[handle];
    }
  }

  void enqueueSelected() {
    final items = _allMedia
        .where((m) => _selectedHandles.contains(m.handle))
        .toList(growable: false);
    _selectedHandles.clear();
    enqueueItems(items);
  }

  void enqueueItems(List<CameraMediaItem> items) {
    for (final item in items) {
      final alreadyQueued = _tasks.any(
        (t) =>
            t.item.handle == item.handle &&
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

    task.status = TransferStatus.downloading;
    task.errorMessage = null;
    notifyListeners();

    try {
      if (_mode == ConnectionMode.usb) {
        final path = await resolveTempFilePath(task.item.filename);
        if (path == null) {
          throw StateError('无法分配本地临时文件');
        }
        final sw = Stopwatch()..start();
        final ok = await _native.usbDownloadToFile(
          handle: task.item.handle,
          targetPath: path,
        );
        if (!ok) {
          throw StateError('USB 读取对象失败');
        }
        await _native.saveToGallery(
          filePath: path,
          filename: task.item.filename,
          mimeType: task.item.mimeType,
        );
        final elapsed = sw.elapsedMicroseconds / 1e6;
        task.bytesReceived = task.item.sizeBytes;
        task.speedBytesPerSec =
            elapsed > 0 ? task.item.sizeBytes / elapsed : 0.0;
        task.savedLocation = '相册 / Z-Bridge';
      } else if (_engine != null) {
        final bytes = await _engine!.downloadObjectBytes(
          task.item.handle,
          expectedSize: task.item.sizeBytes,
          cancelToken: task.cancelToken,
          onProgress: (p) {
            task.bytesReceived = p.bytesReceived;
            task.speedBytesPerSec = p.bytesPerSecond;
            _currentSpeedBytesPerSec = p.bytesPerSecond;
            notifyListeners();
          },
        );
        final savedPath = await saveBytesToTempAndGallery(
          bytes: bytes,
          filename: task.item.filename,
          mimeType: task.item.mimeType,
        );
        task.bytesReceived = bytes.length;
        task.savedLocation =
            savedPath != null ? '相册 / Z-Bridge' : '内存校验通过 (${bytes.length} B)';
      } else {
        throw StateError('相机未连接');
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
    _tasks.removeWhere((t) =>
        t.status == TransferStatus.completed ||
        t.status == TransferStatus.cancelled);
    notifyListeners();
  }

  @override
  void dispose() {
    _nativeSub?.cancel();
    unawaited(disconnect());
    super.dispose();
  }
}
