import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../share/exif_watermark_renderer.dart';
import 'ble_gps_controller.dart';
import 'local_file_camera_session.dart';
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

enum ImportQualityMode {
  original,
  fast2k,
}

enum BatchExportQuality {
  fast2k,
  hd4k,
}

class BatchGradedExportResult {
  const BatchGradedExportResult({
    required this.exportedCount,
    required this.skippedVideoCount,
    required this.failedCount,
    required this.cancelled,
  });

  final int exportedCount;
  final int skippedVideoCount;
  final int failedCount;
  final bool cancelled;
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
    this.importMode = ImportQualityMode.original,
    this.status = TransferStatus.queued,
    this.bytesReceived = 0,
    this.speedBytesPerSec = 0,
    this.errorMessage,
    this.savedLocation,
    this.localFilePath,
    this.previewBytes,
    this.effectiveCapturedAtMillis,
    this.isPublishingToGallery = false,
    this.resumedFromPartial = false,
    this.resumableBytes = 0,
  });

  final CameraMediaItem item;
  final ImportQualityMode importMode;
  TransferStatus status;
  int bytesReceived;
  double speedBytesPerSec;
  String? errorMessage;
  String? savedLocation;
  String? localFilePath;
  Uint8List? previewBytes;
  int? effectiveCapturedAtMillis;
  bool isPublishingToGallery;
  bool resumedFromPartial;
  int resumableBytes;
  final CancelToken cancelToken = CancelToken();

  bool get isFast2kStill =>
      importMode == ImportQualityMode.fast2k &&
      item.mediaKind != MediaKind.video;

  double get progress {
    if (status == TransferStatus.completed) return 1.0;
    if (isFast2kStill) {
      if (isPublishingToGallery) return 0.92;
      return bytesReceived > 0 ? 0.65 : 0.0;
    }
    return item.sizeBytes > 0
        ? (bytesReceived / item.sizeBytes).clamp(0.0, 1.0)
        : 0.0;
  }
}

class TransferBatchSnapshot {
  const TransferBatchSnapshot({
    required this.batchId,
    required this.totalCount,
    required this.completedCount,
    required this.failedCount,
    required this.activeCount,
    required this.currentIndex,
    required this.currentTask,
    required this.totalBytes,
    required this.transferredBytes,
    required this.overallProgress,
    required this.speedBytesPerSec,
    required this.etaSeconds,
    required this.elapsed,
    required this.completedAt,
    required this.failureSummary,
  });

  static const TransferBatchSnapshot empty = TransferBatchSnapshot(
    batchId: 0,
    totalCount: 0,
    completedCount: 0,
    failedCount: 0,
    activeCount: 0,
    currentIndex: 0,
    currentTask: null,
    totalBytes: 0,
    transferredBytes: 0,
    overallProgress: 0.0,
    speedBytesPerSec: 0.0,
    etaSeconds: null,
    elapsed: Duration.zero,
    completedAt: null,
    failureSummary: null,
  );

  final int batchId;
  final int totalCount;
  final int completedCount;
  final int failedCount;
  final int activeCount;
  final int currentIndex;
  final TransferTaskItem? currentTask;
  final int totalBytes;
  final int transferredBytes;
  final double overallProgress;
  final double speedBytesPerSec;
  final int? etaSeconds;
  final Duration elapsed;
  final DateTime? completedAt;
  final String? failureSummary;

  bool get isEmpty => totalCount == 0;
  bool get isActive => activeCount > 0;
  bool get isCompleted =>
      !isActive && totalCount > 0 && completedCount > 0 && failedCount == 0;
  bool get hasPartialFailure => !isActive && failedCount > 0;
  int get remainingCount => activeCount;
  int get progressPercent => (overallProgress * 100).round().clamp(0, 100);
}

class CameraSessionController extends ChangeNotifier {
  static const int mediaPageSize = 36;

  CameraSessionController({
    TransferLedger? ledger,
    SavedCameraStore? savedCameras,
    ShutterDropNative? native,
    Future<CameraSession> Function(CameraBrand brand)? simulatorStarter,
    Future<FtpPushSession> Function()? ftpStarter,
    Future<PickedLocalFile?> Function()? localFilePicker,
    Future<PickedLocalFile?> Function({bool preferGallery})? localMediaPicker,
    Future<CameraSession> Function({
      required WifiProtocol protocol,
      required String host,
      required int port,
    })? wifiConnector,
    Duration thumbnailPacing = const Duration(milliseconds: 25),
    Duration postWakeupSettleDelay = const Duration(milliseconds: 4500),
    Duration postWakeupBindRetryDelay = const Duration(milliseconds: 2500),
    int postWakeupBindMaxAttempts = 2,
    Duration bleWakeupScanTimeout = const Duration(seconds: 8),
    Duration bleWakeupConnectTimeout = const Duration(seconds: 15),
    Duration bleDeepSleepWakeDelay = const Duration(milliseconds: 1200),
    Duration bleWakeupRetryDelay = const Duration(milliseconds: 1000),
    int nikonWakeupMaxAttempts = 5,
    List<Duration>? postWakeupWifiBackoffs,
  })  : _ledger = ledger ?? TransferLedger(native: native),
        _native = native ?? ShutterDropNative.instance,
        _savedCameras = savedCameras ?? SavedCameraStore(native: native),
        _ownsSavedCameras = savedCameras == null,
        _simulatorStarter = simulatorStarter ?? createSimulatorSession,
        _ftpStarter = ftpStarter ?? startPlatformFtpReceiver,
        _localFilePicker = localFilePicker,
        _localMediaPicker = localMediaPicker,
        _customWifiConnector = wifiConnector,
        _thumbnailPacing = thumbnailPacing,
        _postWakeupSettleDelay = postWakeupSettleDelay,
        _postWakeupBindRetryDelay = postWakeupBindRetryDelay,
        _postWakeupBindMaxAttempts = postWakeupBindMaxAttempts.clamp(1, 5),
        _bleWakeupScanTimeout = bleWakeupScanTimeout,
        _bleWakeupConnectTimeout = bleWakeupConnectTimeout,
        _bleDeepSleepWakeDelay = bleDeepSleepWakeDelay,
        _bleWakeupRetryDelay = bleWakeupRetryDelay,
        _nikonWakeupMaxAttempts = nikonWakeupMaxAttempts.clamp(1, 8),
        _postWakeupWifiBackoffs = postWakeupWifiBackoffs ??
            const <Duration>[
              Duration.zero,
              Duration(milliseconds: 1500),
              Duration(milliseconds: 2000),
              Duration(milliseconds: 2500),
              Duration(milliseconds: 3000),
              Duration(milliseconds: 3500),
            ] {
    _savedCameras.addListener(_safeNotify);
  }

  final TransferLedger _ledger;
  final ShutterDropNative _native;
  final SavedCameraStore _savedCameras;
  final bool _ownsSavedCameras;
  final Future<CameraSession> Function(CameraBrand brand) _simulatorStarter;
  final Future<FtpPushSession> Function() _ftpStarter;
  final Future<PickedLocalFile?> Function()? _localFilePicker;
  final Future<PickedLocalFile?> Function({bool preferGallery})?
      _localMediaPicker;
  final Future<CameraSession> Function({
    required WifiProtocol protocol,
    required String host,
    required int port,
  })? _customWifiConnector;
  final Duration _thumbnailPacing;
  final Duration _postWakeupSettleDelay;
  final Duration _postWakeupBindRetryDelay;
  final int _postWakeupBindMaxAttempts;
  final Duration _bleWakeupScanTimeout;
  final Duration _bleWakeupConnectTimeout;
  final Duration _bleDeepSleepWakeDelay;
  final Duration _bleWakeupRetryDelay;
  final int _nikonWakeupMaxAttempts;
  final List<Duration> _postWakeupWifiBackoffs;

  Future<CameraSession> _openWifiProtocolSession({
    required WifiProtocol protocol,
    required String host,
    required int port,
  }) async {
    final custom = _customWifiConnector;
    final CameraSession session;
    if (custom != null) {
      session = await custom(protocol: protocol, host: host, port: port);
    } else {
      final identity = await _savedCameras.getOrCreateClientIdentity();
      session = await connectWifiCameraSession(
        protocol: protocol,
        host: host,
        port: port,
        clientName: identity.clientName,
        clientGuid: identity.ptpIpGuid,
      );
    }
    _lastWifiProtocol = protocol;
    _lastWifiHost = host;
    _lastWifiPort = port;
    return session;
  }

  CameraSession? _session;
  StreamSubscription<NativeEvent>? _nativeSub;
  StreamSubscription<CameraSessionEvent>? _sessionSub;

  bool _isConnecting = false;
  bool _isLoadingMedia = false;
  bool _isLoadingMoreMedia = false;
  bool _hasMoreMedia = false;
  bool _isSharing = false;
  bool _isPowerOffSession = false;
  bool _vpnHijackDetected = false;
  int _connectGeneration = 0;
  WakeupPhase _wakeupPhase = WakeupPhase.idle;
  String? _wakeupStatusMessage;
  String? _smartConnectStepMessage;
  String? _statusError;
  String? _lastWifiProbeError;
  String? _lastSleepNotice;
  String? _lastShareFeedback;
  String? _localIpAddress;

  List<NativeUsbCamera> _usbCameras = const [];
  List<CameraStorage> _storages = const [];
  List<CameraMediaItem> _allMedia = const [];
  final Map<String, Uint8List> _thumbCache = {};
  final Set<String> _thumbInFlight = {};
  final Set<String> _thumbFailedIds = {};
  final Set<String> _deferredThumbIds = {};
  Future<void> _thumbQueue = Future<void>.value();
  final Map<String, InstantPreviewData> _largePreviewCache = {};

  static const MediaFilter defaultMediaFilter = MediaFilter.jpeg;
  static const int _minFilteredInitialFillCount = 12;

  String? _selectedStorageId;
  MediaFilter _mediaFilter = defaultMediaFilter;
  bool _userExplicitlyChoseMediaFilter = false;
  final Set<String> _selectedIds = {};
  final Set<String> _activeFullSelectedDays = {};
  final Set<String> _expandingDayKeys = {};
  final Set<String> _confirmedCompleteDayKeys = {};
  final Map<String, Future<void>> _dayExpansionFutures = {};
  final Map<String, int> _dayExpansionGeneration = {};
  Future<bool>? _inFlightPageLoad;
  int _daySelectionEpoch = 0;
  bool _isExpandingUntransferred = false;
  Future<void>? _untransferredExpansionFuture;
  bool _isScanningFilteredMedia = false;
  int _filterScanGeneration = 0;
  static const int _dayBoundaryConfirmCount = 12;
  static const int _untransferredStopTailCount = 72;
  static const int _maxDayAutoExpandPages = 30;
  static const int _ptpUnresolvedSizeSentinel = 0xFFFFFFFF;

  final List<TransferTaskItem> _tasks = [];
  final List<TransferTaskItem> _batchTasks = [];
  int _batchId = 0;
  DateTime? _batchStartedAt;
  DateTime? _batchEndedAt;
  bool _autoSleepOnClose = true;
  ImportQualityMode _importQualityMode = ImportQualityMode.original;
  static const String _importModePrefKey = 'shutterdrop_import_mode_v1';

  ImportQualityMode get importQualityMode => _importQualityMode;

  Future<void> setImportQualityMode(ImportQualityMode mode) async {
    if (_importQualityMode == mode) return;
    _importQualityMode = mode;
    _safeNotify();
    if (_mediaFilter == MediaFilter.untransferred &&
        _hasMoreMedia &&
        filteredMedia.length < _minFilteredInitialFillCount &&
        isConnected &&
        !_isLoadingMedia) {
      _filterScanGeneration++;
      unawaited(_scanFilteredMediaPages(_filterScanGeneration));
    }
    try {
      await _native.setStringList(_importModePrefKey, [mode.name]);
    } catch (_) {}
  }
  bool _processingQueue = false;
  Future<void> _publishChain = Future<void>.value();
  final Queue<Future<void>> _inFlightPublishes = Queue<Future<void>>();
  TransferTaskItem? _activeDownloadTask;
  final Map<int, int> _lastAssignedMillisBySecond = <int, int>{};
  int? _connectedWifiFrequencyMhz;
  int? _connectedWifiLinkSpeedMbps;
  WifiProtocol? _lastWifiProtocol;
  String? _lastWifiHost;
  int? _lastWifiPort;
  bool _keepScreenOnHeld = false;
  bool _disposed = false;
  int _totalTransferredBytes = 0;
  double _currentSpeedBytesPerSec = 0;
  Map<String, Object?> _devicePlatformInfo = const {};
  final Set<String> _activeResumablePaths = <String>{};
  final StreamController<CameraMediaItem> _liveCaptureController =
      StreamController<CameraMediaItem>.broadcast();
  final Set<String> _knownUsbHandles = <String>{};
  bool _usbHandlesSeeded = false;
  bool _usbPollInFlight = false;

  /// Emits newly captured [CameraMediaItem]s incrementally from PTP `0x4002`
  /// `ObjectAdded` events or USB handle-diff polling for Live Shoot Review.
  Stream<CameraMediaItem> get liveCaptureStream =>
      _liveCaptureController.stream;

  bool get isProcessingTransferQueue => _processingQueue;

  Map<String, Object?> get devicePlatformInfo => _devicePlatformInfo;

  /// True on vivo / iQOO / OPPO / OnePlus / Realme phones where the OS turns
  /// off USB OTG automatically after 5 minutes idle, so users testing USB-C
  /// benefit from a calm one-line OTG reminder when no USB camera is enumerated.
  bool get needsOtgToggleHint {
    if (_usbCameras.isNotEmpty) return false;
    final mfg = (_devicePlatformInfo['manufacturer'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    return mfg.contains('vivo') ||
        mfg.contains('iqoo') ||
        mfg.contains('oppo') ||
        mfg.contains('oneplus') ||
        mfg.contains('realme');
  }

  void _syncKeepScreenOn() {
    if (_disposed) return;
    final shouldKeepOn =
        isConnected || _processingQueue || activeTransferCount > 0;
    if (shouldKeepOn == _keepScreenOnHeld) return;
    _keepScreenOnHeld = shouldKeepOn;
    unawaited(_native.setKeepScreenOn(shouldKeepOn));
  }

  void _recordBoundWifiRadio(WifiBindResult res) {
    if (!res.bound) return;
    if (res.frequencyMhz != null && res.frequencyMhz! > 0) {
      _connectedWifiFrequencyMhz = res.frequencyMhz;
    }
    if (res.linkSpeedMbps != null && res.linkSpeedMbps! > 0) {
      _connectedWifiLinkSpeedMbps = res.linkSpeedMbps;
    }
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  SavedCameraStore get savedCameras => _savedCameras;
  bool get isConnected => _session?.isConnected == true;
  bool get isLocalFileSession => _session is LocalFileCameraSession;
  List<CameraMediaItem> get allMedia => List.unmodifiable(_allMedia);
  bool get isConnecting => _isConnecting;
  bool get isLoadingMedia => _isLoadingMedia;
  bool get isLoadingMoreMedia => _isLoadingMoreMedia;
  bool get hasMoreMedia => _hasMoreMedia;
  bool get isSharing => _isSharing;
  bool get isPowerOffSession => _isPowerOffSession;
  bool get vpnHijackDetected => _vpnHijackDetected;
  WakeupPhase get wakeupPhase => _wakeupPhase;
  String? get wakeupStatusMessage => _wakeupStatusMessage;
  String? get smartConnectStepMessage => _smartConnectStepMessage;
  String? get statusError => _statusError;
  String? get lastWifiProbeError => _lastWifiProbeError;
  String? get lastSleepNotice => _lastSleepNotice;
  String? get lastShareFeedback => _lastShareFeedback;
  String? get localIpAddress => _localIpAddress;
  int? get connectedWifiFrequencyMhz => _connectedWifiFrequencyMhz;
  int? get connectedWifiLinkSpeedMbps => _connectedWifiLinkSpeedMbps;
  bool get isConnectedWifi24Ghz =>
      _connectedWifiFrequencyMhz != null &&
      _connectedWifiFrequencyMhz! >= 2400 &&
      _connectedWifiFrequencyMhz! < 3000;
  bool get isConnectedWifi5Ghz =>
      _connectedWifiFrequencyMhz != null && _connectedWifiFrequencyMhz! >= 4900;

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
  bool get isExpandingDaySelection =>
      _expandingDayKeys.isNotEmpty || _isExpandingUntransferred;
  bool get isExpandingUntransferred => _isExpandingUntransferred;
  bool get isScanningFilteredMedia => _isScanningFilteredMedia;
  bool isDayExpanding(String dayKey) => _expandingDayKeys.contains(dayKey);

  static DateTime? _captureDateOf(CameraMediaItem item) =>
      item.captureDate ?? item.exif?.dateTaken;

  /// Canonical local capture-day key (`YYYY-MM-DD`, or `'unknown'`) shared by
  /// gallery per-day grouping and full-day selection across lazy pagination.
  static String captureDayKeyOf(CameraMediaItem item) {
    final dt = _captureDateOf(item)?.toLocal();
    if (dt == null) return 'unknown';
    return '${dt.year.toString().padLeft(4, '0')}-'
        '${dt.month.toString().padLeft(2, '0')}-'
        '${dt.day.toString().padLeft(2, '0')}';
  }

  /// Waits for any in-flight full-day or untransferred lazy expansion
  /// before starting batch import / graded export / guest drop.
  Future<void> waitForPendingDaySelections() async {
    while (!_disposed &&
        (_dayExpansionFutures.isNotEmpty ||
            _untransferredExpansionFuture != null)) {
      final pending = <Future<void>>[
        ..._dayExpansionFutures.values,
        if (_untransferredExpansionFuture != null)
          _untransferredExpansionFuture!,
      ];
      await Future.wait(pending);
    }
  }

  /// True once we know no unloaded items of [dayKey] remain at the tail of the
  /// newest-first media stream (either the entire catalog is loaded, or we have
  /// already loaded comfortably past [dayKey] into older dates).
  bool isDayFullyLoaded(String dayKey) {
    if (!_hasMoreMedia) return true;
    if (_confirmedCompleteDayKeys.contains(dayKey)) return true;
    return _hasLoadedPastDayBoundary(dayKey);
  }

  bool _hasLoadedPastDayBoundary(String dayKey) {
    if (dayKey == 'unknown' || _allMedia.isEmpty) return false;
    var lastTargetOrNewerIdx = -1;
    for (var i = 0; i < _allMedia.length; i++) {
      final k = captureDayKeyOf(_allMedia[i]);
      if (k != 'unknown' && k.compareTo(dayKey) >= 0) {
        lastTargetOrNewerIdx = i;
      }
    }
    if (lastTargetOrNewerIdx < 0) return false;
    var olderCount = 0;
    for (var i = lastTargetOrNewerIdx + 1; i < _allMedia.length; i++) {
      final k = captureDayKeyOf(_allMedia[i]);
      if (k != 'unknown' && k.compareTo(dayKey) < 0) {
        olderCount++;
        if (olderCount >= _dayBoundaryConfirmCount) {
          return true;
        }
      }
    }
    return false;
  }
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

  int get failedTransferCount =>
      _tasks.where((t) => t.status == TransferStatus.failed).length;

  bool get autoSleepOnClose => _autoSleepOnClose;

  static bool brandSupportsRemoteSleep(CameraBrand brand) {
    if (brand == CameraBrand.generic) return false;
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    return profile.isVerifiedHardwareProtocol &&
        profile.sleepPayloadBytes.isNotEmpty;
  }

  Future<void> setAutoSleepOnClose(
    bool enabled, {
    CameraBrand? brand,
  }) async {
    if (_autoSleepOnClose == enabled && brand == null) return;
    _autoSleepOnClose = enabled;
    _safeNotify();
    await _syncAutoSleepNativeConfig(brand: brand);
  }

  Future<void> _syncAutoSleepNativeConfig({CameraBrand? brand}) async {
    final targetBrand = brand ??
        (activeBrand != CameraBrand.generic
            ? activeBrand
            : (_savedCameras.mostRecent?.brand ?? CameraBrand.nikon));
    final profile = PowerOffWakeupCatalog.forBrand(targetBrand);
    final supports = brandSupportsRemoteSleep(targetBrand);
    try {
      await _native.setAutoSleepOnClose(
        enabled: _autoSleepOnClose,
        sleepCharacteristicUuid:
            supports ? profile.wakeupCharacteristicUuid : null,
        sleepPayload:
            supports ? Uint8List.fromList(profile.sleepPayloadBytes) : null,
      );
    } catch (e) {
      debugPrint('ShutterDrop setAutoSleepOnClose sync failed: $e');
    }
  }

  TransferBatchSnapshot get transferBatch {
    final liveTasks = _batchTasks
        .where((t) => t.status != TransferStatus.cancelled)
        .toList(growable: false);
    if (liveTasks.isEmpty) {
      return TransferBatchSnapshot.empty;
    }

    var completed = 0;
    var failed = 0;
    var active = 0;
    var totalBytes = 0;
    var transferredBytes = 0;
    TransferTaskItem? downloading;
    TransferTaskItem? publishing;
    TransferTaskItem? firstQueued;
    String? failureSummary;

    const estimatedFast2kBytes = 400 * 1024;
    for (final t in liveTasks) {
      final int size;
      if (t.isFast2kStill) {
        // Fast 2K downloads ~350–500 KB embedded previews, not 30 MB RAW files.
        size = t.status == TransferStatus.completed
            ? (t.bytesReceived > 0 ? t.bytesReceived : estimatedFast2kBytes)
            : (t.bytesReceived > estimatedFast2kBytes
                ? t.bytesReceived
                : estimatedFast2kBytes);
      } else {
        size = t.item.sizeBytes > 0 ? t.item.sizeBytes : 0;
      }
      totalBytes += size;
      switch (t.status) {
        case TransferStatus.completed:
          completed++;
          transferredBytes += size > 0 ? size : t.bytesReceived;
        case TransferStatus.failed:
          failed++;
          transferredBytes += t.bytesReceived.clamp(0, size > 0 ? size : t.bytesReceived);
          failureSummary ??= _summarizeTransferError(t.errorMessage);
        case TransferStatus.downloading:
          active++;
          if (t.isPublishingToGallery) {
            publishing ??= t;
          } else {
            downloading ??= t;
          }
          transferredBytes += size > 0
              ? t.bytesReceived.clamp(0, size)
              : t.bytesReceived;
        case TransferStatus.queued:
          active++;
          firstQueued ??= t;
        case TransferStatus.cancelled:
          break;
      }
    }

    final totalCount = liveTasks.length;
    final activeLive = _activeDownloadTask;
    final currentTask = (activeLive != null &&
            activeLive.status == TransferStatus.downloading &&
            !activeLive.isPublishingToGallery &&
            liveTasks.contains(activeLive))
        ? activeLive
        : (downloading ?? publishing ?? firstQueued);
    final currentPos = currentTask != null ? liveTasks.indexOf(currentTask) : -1;
    final currentIndex = active > 0
        ? (currentPos >= 0 ? currentPos + 1 : (completed + failed + 1))
            .clamp(1, totalCount)
        : completed;
    final double overallProgress;
    if (totalBytes > 0) {
      overallProgress = (transferredBytes / totalBytes).clamp(0.0, 1.0);
    } else if (totalCount > 0) {
      overallProgress = ((completed + (downloading?.progress ?? 0.0)) / totalCount)
          .clamp(0.0, 1.0);
    } else {
      overallProgress = 0.0;
    }

    final speed = _currentSpeedBytesPerSec > 0
        ? _currentSpeedBytesPerSec
        : (downloading?.speedBytesPerSec ?? 0.0);
    final remainingBytes = (totalBytes - transferredBytes).clamp(0, totalBytes);
    final int? etaSeconds = (active > 0 && speed > 1024 && remainingBytes > 0)
        ? (remainingBytes / speed).ceil()
        : null;
    final startedAt = _batchStartedAt;
    final elapsed = startedAt == null
        ? Duration.zero
        : (_batchEndedAt ?? DateTime.now()).difference(startedAt);

    return TransferBatchSnapshot(
      batchId: _batchId,
      totalCount: totalCount,
      completedCount: completed,
      failedCount: failed,
      activeCount: active,
      currentIndex: currentIndex,
      currentTask: currentTask,
      totalBytes: totalBytes,
      transferredBytes: transferredBytes,
      overallProgress: overallProgress,
      speedBytesPerSec: speed,
      etaSeconds: etaSeconds,
      elapsed: elapsed.isNegative ? Duration.zero : elapsed,
      completedAt: _batchEndedAt,
      failureSummary: failureSummary,
    );
  }

  static String _summarizeTransferError(String? raw) {
    final msg = (raw ?? '').trim();
    if (msg.isEmpty) return '相机 Wi-Fi 断开';
    final lower = msg.toLowerCase();
    if (lower.contains('not connected') ||
        lower.contains('socket') ||
        lower.contains('broken pipe') ||
        lower.contains('connection') ||
        lower.contains('未连接') ||
        lower.contains('已断开') ||
        lower.contains('closed')) {
      return '相机连接已断开';
    }
    if (lower.contains('timeout') || lower.contains('超时')) {
      return '传输超时，请靠近相机后重试';
    }
    if (lower.contains('no space') ||
        lower.contains('enospc') ||
        lower.contains('空间不足')) {
      return '手机存储空间不足';
    }
    return msg.length > 28 ? '${msg.substring(0, 28)}…' : msg;
  }

  static String _formatTransferError(
    Object error, {
    int receivedBytes = 0,
  }) {
    final progressTag = receivedBytes > 0
        ? (receivedBytes >= 1024 * 1024
            ? '已传 ${(receivedBytes / (1024 * 1024)).toStringAsFixed(1)} MB'
            : '已传 ${(receivedBytes / 1024).toStringAsFixed(0)} KB')
        : null;

    if (error is PtpException && error.responseCode != null) {
      final codeHex =
          '0x${error.responseCode!.toRadixString(16).padLeft(4, '0').toUpperCase()}';
      final opLabel =
          error.opcode != null ? PtpOpcodes.nameOf(error.opcode!) : 'PTP';
      final detail = progressTag != null
          ? '$opLabel $codeHex · $progressTag'
          : '$opLabel $codeHex';
      return '相机拒绝传输（$detail）';
    }

    final msg = error.toString().trim();
    final lower = msg.toLowerCase();
    if (lower.contains('not connected') ||
        lower.contains('socket closed') ||
        lower.contains('broken pipe') ||
        lower.contains('connection reset') ||
        lower.contains('connection aborted')) {
      final cause = lower.contains('event socket')
          ? '事件通道断开'
          : (lower.contains('reset')
              ? '连接被重置'
              : (lower.contains('socket closed') ? '相机主动断开' : '连接已断开'));
      final detail = progressTag != null ? '$progressTag · $cause' : cause;
      return '相机连接已断开（$detail），请重新连接后再重试';
    }
    if (error is TimeoutException || lower.contains('timed out')) {
      final detail = progressTag != null ? '（$progressTag）' : '';
      return '传输等待超时$detail，请靠近相机并保持亮屏后重试';
    }
    if (lower.contains('no space') || lower.contains('enospc')) {
      return '手机剩余存储空间不足，无法写入文件';
    }
    return progressTag != null ? '$msg（$progressTag）' : msg;
  }

  /// Sorts a batch of selected media items in chronological **oldest-first**
  /// order so older shots enter Android MediaStore / iOS Photos before newer
  /// shots. Combined with `DATE_TAKEN` / `creationDate`, this guarantees phone
  /// galleries (sorted newest-on-top by `DATE_ADDED` or `DATE_TAKEN`) display
  /// newer shots on top and older shots below — matching user intuition.
  static List<CameraMediaItem> sortItemsForChronologicalImport(
    List<CameraMediaItem> items, {
    List<CameraMediaItem> galleryOrder = const [],
  }) {
    if (items.length <= 1) return List<CameraMediaItem>.of(items);
    final galleryIndexById = <String, int>{
      for (var i = 0; i < galleryOrder.length; i++) galleryOrder[i].id: i,
    };
    final originalIndex = <String, int>{
      for (var i = 0; i < items.length; i++) items[i].id: i,
    };
    final sorted = List<CameraMediaItem>.of(items);
    sorted.sort((a, b) {
      final da = _captureDateOf(a);
      final db = _captureDateOf(b);
      if (da != null && db != null && da != db) {
        return da.compareTo(db);
      }
      final ga = galleryIndexById[a.id];
      final gb = galleryIndexById[b.id];
      if (ga != null && gb != null && ga != gb) {
        // Gallery is newest-first (index 0 = newest), so larger index = older.
        return gb.compareTo(ga);
      }
      final nameCmp =
          a.filename.toLowerCase().compareTo(b.filename.toLowerCase());
      if (nameCmp != 0) return nameCmp;
      final idCmp = a.id.compareTo(b.id);
      if (idCmp != 0) return idCmp;
      return (originalIndex[a.id] ?? 0).compareTo(originalIndex[b.id] ?? 0);
    });
    return sorted;
  }

  int get pickedCount => _allMedia.where(isPicked).length;

  bool isTransferred(CameraMediaItem item) => _ledger.contains(item.dedupKey);
  bool isPreview2kTransferred(CameraMediaItem item) =>
      _ledger.containsPreview2k(item.dedupKey);
  bool isPicked(CameraMediaItem item) => _ledger.isPicked(item.dedupKey);

  void clearStatusError() {
    if (_statusError == null && !_vpnHijackDetected) return;
    _statusError = null;
    _vpnHijackDetected = false;
    _safeNotify();
  }

  Future<bool> openVpnSettings() async {
    if (kIsWeb) return false;
    try {
      return await _native.openVpnSettings();
    } catch (e) {
      debugPrint('ShutterDrop openVpnSettings error: $e');
      return false;
    }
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
    String? wifiBssid,
    BleGpsController? ble,
    bool overwriteEmptyPassphrase = false,
  }) async {
    if (brand == CameraBrand.generic) return;
    final existing = _savedCameras.forBrand(brand);
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    final resolvedHost = gatewayHost.trim().isNotEmpty
        ? gatewayHost.trim()
        : (existing != null && existing.lastGatewayHost.trim().isNotEmpty
            ? existing.lastGatewayHost.trim()
            : profile.defaultGatewayHost);
    final resolvedDisplayName = _session?.cameraModel ??
        ((existing != null && existing.displayName.trim().isNotEmpty)
            ? existing.displayName
            : brand.displayName);
    final rawBleName = ble?.connectedDeviceName?.trim();
    final existingBleName = existing?.bleDeviceName?.trim();
    final preservedBleName = (rawBleName != null &&
            rawBleName.isNotEmpty &&
            !BleGpsController.isGenericCameraLabel(rawBleName))
        ? rawBleName
        : ((existingBleName != null && existingBleName.isNotEmpty)
            ? existingBleName
            : rawBleName);
    await _savedCameras.rememberCamera(
      SavedCameraProfile(
        brand: brand,
        displayName: resolvedDisplayName,
        wifiSsid: wifiSsid.trim(),
        wifiPassphrase: wifiPassphrase,
        lastGatewayHost: resolvedHost,
        wifiBssid: SavedCameraProfile.normalizeWifiBssid(wifiBssid),
        bleDeviceId: ble?.connectedDeviceId,
        bleDeviceName: preservedBleName,
        bleClientDeviceId: existing?.bleClientDeviceId,
        bleClientNonce: existing?.bleClientNonce,
        lastConnectedAt: DateTime.now(),
      ),
      overwriteEmptyPassphrase: overwriteEmptyPassphrase,
    );
  }

  Future<bool> _delayCancellable(Duration delay, int generation) async {
    if (delay <= Duration.zero) return !_isConnectCancelled(generation);
    const slice = Duration(milliseconds: 200);
    var remaining = delay;
    while (remaining > Duration.zero) {
      if (_isConnectCancelled(generation)) return false;
      final step = remaining > slice ? slice : remaining;
      await Future<void>.delayed(step);
      remaining -= step;
    }
    return !_isConnectCancelled(generation);
  }

  Future<bool> _ensurePhoneWifiReadyForConnect(int generation) async {
    if (_isConnectCancelled(generation)) return false;
    final alreadyOn = await _native.isWifiEnabled();
    if (_isConnectCancelled(generation)) return false;
    if (alreadyOn) return true;

    _setSmartConnectStep('手机 Wi-Fi 未开启，请在弹出面板中打开 Wi-Fi…');
    final turnedOn = await _native.ensureWifiEnabled(
      timeout: const Duration(seconds: 25),
    );
    if (_isConnectCancelled(generation)) return false;
    if (!turnedOn) {
      _wakeupPhase = WakeupPhase.idle;
      _statusError = '手机 Wi-Fi 未开启，请先打开手机 WLAN 后重试。';
      return false;
    }
    _setSmartConnectStep('Wi-Fi 已开启，正在连接相机热点…');
    return true;
  }

  Future<WifiBindResult> _bindCameraWifiWithWakeupRetry({
    required CameraBrand brand,
    required String ssid,
    required String passphrase,
    required String? savedBssid,
    required bool bleWakeTriggered,
    required int generation,
    required bool isSimulatedBle,
  }) async {
    final maxAttempts = bleWakeTriggered ? _postWakeupBindMaxAttempts : 1;
    final cleanSavedBssid = SavedCameraProfile.normalizeWifiBssid(savedBssid);
    WifiBindResult lastResult = const WifiBindResult(bound: false);
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (_isConnectCancelled(generation)) {
        return const WifiBindResult(bound: false);
      }
      if (attempt > 0) {
        _setSmartConnectStep(
          '相机热点仍在启动，正在重新切换至「$ssid」（第 ${attempt + 1}/$maxAttempts 次）…',
        );
        final wait = isSimulatedBle
            ? const Duration(milliseconds: 50)
            : _postWakeupBindRetryDelay;
        if (!await _delayCancellable(wait, generation)) {
          return const WifiBindResult(bound: false);
        }
      } else {
        _setSmartConnectStep('正在切换至相机热点「$ssid」（如弹出系统提示请点允许）…');
      }
      // On attempt 0, try saved BSSID (18s default timeout) and immediately
      // fall back to full 30s SSID-only if the BSSID changed (e.g. after
      // switching Z5 from 2.4 GHz to 5 GHz). Never pass a short 12s timeout to
      // SSID-only WifiNetworkSpecifier dialogs, which need 15-25s on HyperOS
      // for scan + user tap + WPA2 + DHCP.
      lastResult = await _bindCameraWifiWithBssidFallback(
        brand: brand,
        ssid: ssid,
        passphrase: passphrase,
        savedBssid: attempt == 0 ? cleanSavedBssid : null,
        generation: generation,
        allowBssidFallback: true,
      );
      if (_isConnectCancelled(generation)) {
        if (lastResult.bound) {
          await _unbindCameraWifiSafely();
        }
        return const WifiBindResult(bound: false);
      }
      if (lastResult.bound) {
        return lastResult;
      }
    }
    return lastResult;
  }

  Future<WifiBindResult> _bindCameraWifiWithBssidFallback({
    required CameraBrand brand,
    required String ssid,
    required String passphrase,
    required String? savedBssid,
    required int generation,
    bool allowBssidFallback = true,
    Duration? timeout,
  }) async {
    if (_isConnectCancelled(generation)) {
      return const WifiBindResult(bound: false);
    }
    final cleanBssid = SavedCameraProfile.normalizeWifiBssid(savedBssid);
    final firstResult = await _native.bindToCameraWifiDetailed(
      ssid: ssid,
      passphrase: passphrase,
      bssid: cleanBssid,
      timeout: timeout,
    );
    if (_isConnectCancelled(generation)) {
      if (firstResult.bound) {
        await _unbindCameraWifiSafely();
      }
      return const WifiBindResult(bound: false);
    }
    if (firstResult.bound) {
      return firstResult;
    }
    if (allowBssidFallback && cleanBssid != null) {
      final secondResult = await _native.bindToCameraWifiDetailed(
        ssid: ssid,
        passphrase: passphrase,
        timeout: timeout,
      );
      if (_isConnectCancelled(generation)) {
        if (secondResult.bound) {
          await _unbindCameraWifiSafely();
        }
        return const WifiBindResult(bound: false);
      }
      // Clear stale BSSID only after SSID-only connect actually succeeds
      // without reporting a replacement BSSID (never wipe on failure/cancel).
      if (secondResult.bound && secondResult.bssid == null) {
        await _savedCameras.clearWifiBssid(brand);
      }
      return secondResult;
    }
    return firstResult;
  }

  static const String _vpnHijackErrorMessage =
      '检测到代理 / VPN（如 FlClash）拦截了相机局域网连接：请暂时关闭代理，或在代理里打开「绕过局域网」（或将 ShutterDrop 加入绕过列表）后重试。';

  static String? _matchingSavedBssid(
    SavedCameraProfile? saved,
    String targetSsid,
  ) {
    if (saved == null) return null;
    final cleanTarget = targetSsid.trim();
    if (cleanTarget.isEmpty || saved.wifiSsid.trim() != cleanTarget) {
      return null;
    }
    return saved.wifiBssid;
  }

  static bool _isUnreachableRouteError(Object error) {
    final lower = error.toString().toLowerCase();
    return lower.contains('network is unreachable') ||
        lower.contains('no route to host') ||
        lower.contains('errno = 101') ||
        lower.contains('errno = 113') ||
        lower.contains('enetunreach') ||
        lower.contains('ehostunreach');
  }

  Future<bool> _detectVpnHijackOnFastReset(
    Duration elapsed,
    Object error,
  ) async {
    if (elapsed >= const Duration(milliseconds: 500) ||
        _isUnreachableRouteError(error)) {
      return false;
    }
    try {
      final active = await _native.isVpnActive();
      if (active) {
        _vpnHijackDetected = true;
        return true;
      }
    } catch (_) {
      // Ignore native probe errors.
    }
    return false;
  }

  Future<void> rememberBleCompanion({
    required CameraBrand brand,
    required String deviceId,
    required String deviceName,
  }) async {
    final cleanId = deviceId.trim();
    if (cleanId.isEmpty || brand == CameraBrand.generic) return;
    await _ensureSavedCamerasLoaded();
    final existing = _savedCameras.forBrand(brand);
    final rawName = deviceName.trim();
    final existingBleName = existing?.bleDeviceName?.trim();
    final cleanName = (rawName.isNotEmpty &&
            !BleGpsController.isGenericCameraLabel(rawName))
        ? rawName
        : ((existingBleName != null && existingBleName.isNotEmpty)
            ? existingBleName
            : (rawName.isNotEmpty ? rawName : cleanId));
    if (existing?.bleDeviceId == cleanId && existing?.bleDeviceName == cleanName) {
      return;
    }
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    await _savedCameras.rememberCamera(
      SavedCameraProfile(
        brand: brand,
        displayName: existing?.displayName ?? brand.displayName,
        wifiSsid: existing?.wifiSsid ?? '',
        wifiPassphrase: existing?.wifiPassphrase ?? '',
        lastGatewayHost: existing?.lastGatewayHost ?? profile.defaultGatewayHost,
        bleDeviceId: cleanId,
        bleDeviceName: cleanName,
        lastConnectedAt: DateTime.now(),
      ),
    );
  }

  static String _summarizeConnectError(Object error) {
    if (error is TimeoutException) {
      return '连接超时';
    }
    if (error is UnsupportedError) {
      return '当前平台不支持直连';
    }
    final raw = error.toString().trim();
    final lower = raw.toLowerCase();
    if (lower.contains('cancelled') || lower.contains('canceled')) {
      return '连接已取消';
    }
    if (lower.contains('connection refused') ||
        lower.contains('errno = 111') ||
        lower.contains('errno = 61')) {
      return '相机拒绝连接（请确认相机处于 Wi-Fi 连接界面）';
    }
    if (lower.contains('network is unreachable') ||
        lower.contains('no route to host') ||
        lower.contains('errno = 101') ||
        lower.contains('errno = 113')) {
      return '网络不可达（请确认已接入相机热点）';
    }
    if (lower.contains('initcommand') ||
        lower.contains('initevent') ||
        lower.contains('closed by camera')) {
      return '相机中断了 PTP/IP 握手';
    }
    if (raw.length > 72) {
      return '${raw.substring(0, 72)}…';
    }
    return raw.isEmpty ? '未知网络错误' : raw;
  }

  Duration _lastProbeElapsed = Duration.zero;

  Future<CameraSession?> _tryConnectWifiProtocol({
    required WifiProtocol protocol,
    required String host,
    required int port,
    Duration timeout = const Duration(seconds: 6),
    bool checkVpnOnFastFailure = false,
  }) async {
    final trimmedHost = host.trim();
    if (trimmedHost.isEmpty) return null;
    final sw = Stopwatch()..start();
    try {
      final session = await _openWifiProtocolSession(
        protocol: protocol,
        host: trimmedHost,
        port: port,
      ).timeout(timeout);
      _lastProbeElapsed = sw.elapsed;
      _lastWifiProbeError = null;
      return session;
    } on TimeoutException catch (e) {
      _lastProbeElapsed = sw.elapsed;
      _lastWifiProbeError = _summarizeConnectError(e);
      if (checkVpnOnFastFailure && await _native.isVpnActive()) {
        _vpnHijackDetected = true;
        _statusError = _vpnHijackErrorMessage;
      }
      return null;
    } on UnsupportedError catch (e) {
      _lastProbeElapsed = sw.elapsed;
      _lastWifiProbeError = _summarizeConnectError(e);
      return null;
    } catch (e) {
      _lastProbeElapsed = sw.elapsed;
      _lastWifiProbeError = _summarizeConnectError(e);
      if (checkVpnOnFastFailure) {
        await _detectVpnHijackOnFastReset(_lastProbeElapsed, e);
      }
      return null;
    }
  }

  Future<({CameraSession session, String host})?> _connectWifiWithRetry({
    required WifiProtocol protocol,
    required List<String> hosts,
    required int port,
    required int generation,
    Duration attemptTimeout = const Duration(seconds: 6),
    List<Duration> backoffs = const [
      Duration.zero,
      Duration(milliseconds: 900),
      Duration(milliseconds: 1800),
    ],
    String? stepPrefix,
    bool wifiBound = false,
  }) async {
    for (var attempt = 0; attempt < backoffs.length; attempt++) {
      if (_isConnectCancelled(generation)) return null;
      final delay = backoffs[attempt];
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
        if (_isConnectCancelled(generation)) return null;
      }
      if (stepPrefix != null) {
        _setSmartConnectStep(
          attempt == 0
              ? stepPrefix
              : '$stepPrefix（第 ${attempt + 1}/${backoffs.length} 次重试）',
        );
      }
      for (final host in hosts) {
        if (_isConnectCancelled(generation)) return null;
        final session = await _tryConnectWifiProtocol(
          protocol: protocol,
          host: host,
          port: port,
          timeout: attemptTimeout,
          checkVpnOnFastFailure: wifiBound,
        );
        if (_isConnectCancelled(generation)) {
          await session?.disconnect();
          return null;
        }
        if (session != null) {
          return (session: session, host: host);
        }
        if (wifiBound && _vpnHijackDetected) {
          return null;
        }
      }
    }
    return null;
  }

  bool isUntransferredForCurrentMode(CameraMediaItem item) {
    if (isTransferred(item)) return false;
    if (_importQualityMode == ImportQualityMode.fast2k &&
        item.mediaKind != MediaKind.video &&
        isPreview2kTransferred(item)) {
      return false;
    }
    return true;
  }

  static String _captureStemUpper(String filename) {
    final dot = filename.lastIndexOf('.');
    final base = dot > 0 ? filename.substring(0, dot) : filename;
    return base.trim().toUpperCase();
  }

  Set<String> _computeLoadedJpegStems() {
    final stems = <String>{};
    for (final m in _allMedia) {
      if (_selectedStorageId != null && m.storageId != _selectedStorageId) {
        continue;
      }
      if (m.mediaKind == MediaKind.jpeg) {
        final stem = _captureStemUpper(m.filename);
        if (stem.isNotEmpty) {
          stems.add(stem);
        }
      }
    }
    return stems;
  }

  bool _matchesActiveFilter(
    CameraMediaItem item, {
    Set<String>? loadedJpegStems,
  }) {
    if (_selectedStorageId != null && item.storageId != _selectedStorageId) {
      return false;
    }
    return switch (_mediaFilter) {
      MediaFilter.all => true,
      MediaFilter.picked => isPicked(item),
      MediaFilter.jpeg => item.mediaKind == MediaKind.jpeg,
      MediaFilter.raw => item.mediaKind == MediaKind.raw,
      MediaFilter.video => item.mediaKind == MediaKind.video,
      MediaFilter.untransferred => isUntransferredForCurrentMode(item) &&
          (item.mediaKind != MediaKind.raw ||
              !(loadedJpegStems ?? _computeLoadedJpegStems())
                  .contains(_captureStemUpper(item.filename))),
    };
  }

  List<CameraMediaItem> get filteredMedia {
    final jpegStems =
        _mediaFilter == MediaFilter.untransferred ? _computeLoadedJpegStems() : null;
    final matched = _allMedia
        .where((m) => _matchesActiveFilter(m, loadedJpegStems: jpegStems))
        .toList(growable: false);
    if (_mediaFilter != MediaFilter.all || matched.length <= 1) {
      return matched;
    }
    // In `全部` mode, keep contiguous capture-day groups intact while placing
    // non-RAW (JPEG / video) ahead of RAW within each capture day.
    final ordered = <CameraMediaItem>[];
    String? runDayKey;
    final runNonRaw = <CameraMediaItem>[];
    final runRaw = <CameraMediaItem>[];

    void flushRun() {
      if (runNonRaw.isEmpty && runRaw.isEmpty) return;
      ordered.addAll(runNonRaw);
      ordered.addAll(runRaw);
      runNonRaw.clear();
      runRaw.clear();
    }

    for (final item in matched) {
      final dayKey = captureDayKeyOf(item);
      if (runDayKey != dayKey) {
        flushRun();
        runDayKey = dayKey;
      }
      if (item.mediaKind == MediaKind.raw) {
        runRaw.add(item);
      } else {
        runNonRaw.add(item);
      }
    }
    flushRun();
    return List<CameraMediaItem>.unmodifiable(ordered);
  }

  Future<void> init() async {
    await _ledger.load();
    await _ensureSavedCamerasLoaded();
    try {
      _autoSleepOnClose = await _native.getAutoSleepOnClose();
    } catch (_) {
      _autoSleepOnClose = true;
    }
    try {
      final savedMode = await _native.getStringList(_importModePrefKey);
      if (savedMode.isNotEmpty && savedMode.first == ImportQualityMode.fast2k.name) {
        _importQualityMode = ImportQualityMode.fast2k;
      }
    } catch (_) {}
    unawaited(_syncAutoSleepNativeConfig());
    unawaited(cleanupOrphanShutterDropTempFiles());
    unawaited(cleanupStaleResumableParts());
    try {
      _devicePlatformInfo = await _native.getDevicePlatformInfo();
    } catch (_) {
      _devicePlatformInfo = const {};
    }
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
      final bps = (event.payload['bytesPerSecond'] as num?)?.toDouble();
      if (handleNum != null && bytes != null) {
        final targetId = PtpEngine.formatHandleId(handleNum);
        for (final t in _tasks) {
          if (t.item.id == targetId &&
              t.status == TransferStatus.downloading) {
            t.bytesReceived = bytes;
            if (bps != null && bps > 0) {
              t.speedBytesPerSec = bps;
              _currentSpeedBytesPerSec = bps;
            }
            _safeNotify();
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
    _knownUsbHandles.clear();
    _usbHandlesSeeded = false;
    if (session is PtpCameraSession) {
      session.preferredPartialChunkSize =
          isConnectedWifi5Ghz ? 8 * 1024 * 1024 : 4 * 1024 * 1024;
    }
    _syncKeepScreenOn();
    unawaited(_syncAutoSleepNativeConfig(brand: session.brand));
    _sessionSub = session.events.listen(_onSessionEvent);
    _storages = await session.listStorages();
    await reloadMedia();
    return true;
  }

  void _onSessionEvent(CameraSessionEvent event) {
    if (event is MediaAddedEvent) {
      if (event.item != null) {
        _prependUniqueMediaItem(event.item!);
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
        if (!_liveCaptureController.isClosed) {
          _liveCaptureController.add(event.item!);
        }
        _safeNotify();
      } else if (event.mediaId != null && event.mediaId!.isNotEmpty) {
        unawaited(_ingestIncrementalMediaAdded(event.mediaId!));
      } else {
        unawaited(reloadMedia());
      }
    } else if (event is DisconnectedEvent) {
      _syncKeepScreenOn();
      _safeNotify();
    }
  }

  void _prependUniqueMediaItem(CameraMediaItem item) {
    final existingIdx = _allMedia.indexWhere((m) => m.id == item.id);
    if (existingIdx >= 0) {
      final updated = List<CameraMediaItem>.from(_allMedia);
      updated[existingIdx] = item;
      _allMedia = updated;
    } else {
      _allMedia = [item, ..._allMedia];
    }
  }

  /// Incrementally fetches a single newly captured object on PTP `0x4002`
  /// `ObjectAdded` (~20ms) instead of triggering a full multi-hundred-item
  /// `reloadMedia()` catalog reload.
  Future<void> _ingestIncrementalMediaAdded(String mediaId) async {
    final session = _session;
    if (session == null || !session.isConnected || _disposed) return;
    if (session is CameraSingleItemFetcher) {
      try {
        final item = await (session as CameraSingleItemFetcher)
            .fetchMediaItem(mediaId);
        if (item == null || _disposed || !identical(_session, session)) return;
        _prependUniqueMediaItem(item);
        if (!_liveCaptureController.isClosed) {
          _liveCaptureController.add(item);
        }
        _safeNotify();
        return;
      } catch (_) {
        // Fall through to gentle catalog reload only if single-item fetch failed.
      }
    }
    if (!_processingQueue) {
      await reloadMedia();
    }
  }

  /// Lightweight USB handle-diff poll called every ~1.5s while the Live Shoot
  /// Review screen is open on a USB-C connection (avoids cross-body USB
  /// Interrupt URB quirks and skips polling while batch transfers are active).
  Future<void> pollUsbLiveCaptures() async {
    final session = _session;
    if (session is! NativeUsbCameraSession ||
        !session.isConnected ||
        _processingQueue ||
        _usbPollInFlight ||
        _disposed) {
      return;
    }
    _usbPollInFlight = true;
    try {
      final handles = await session.listObjectHandles();
      if (_disposed || !identical(_session, session)) return;
      final formatted = handles.map(PtpEngine.formatHandleId).toList(growable: false);
      if (!_usbHandlesSeeded) {
        _usbHandlesSeeded = true;
        _knownUsbHandles
          ..addAll(_allMedia.map((m) => m.id))
          ..addAll(formatted);
        return;
      }
      final newIds = formatted
          .where((id) => !_knownUsbHandles.contains(id))
          .toList(growable: false);
      if (newIds.isEmpty) return;
      // Fetch at most 4 handles per idle poll (oldest-first so prepending keeps
      // `_allMedia` newest-first) and mark each handle known ONLY after
      // `fetchMediaItem(id)` succeeds — remaining burst handles stay queued for
      // the next idle poll instead of vanishing or shifting pagination offsets.
      final batch = newIds.length > 4 ? newIds.sublist(0, 4) : newIds;
      var addedAny = false;
      for (final id in batch) {
        if (_disposed || _processingQueue || !session.isConnected) break;
        final item = await session.fetchMediaItem(id);
        if (_disposed || !identical(_session, session)) break;
        if (item != null) {
          _knownUsbHandles.add(id);
          _prependUniqueMediaItem(item);
          addedAny = true;
          if (!_liveCaptureController.isClosed) {
            _liveCaptureController.add(item);
          }
        }
      }
      if (addedAny) {
        _safeNotify();
      }
    } catch (_) {
    } finally {
      _usbPollInFlight = false;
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
    _vpnHijackDetected = false;
    _lastWifiProbeError = null;
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    final protocol = _protocolForBrand(brand);
    final saved = _savedCameras.forBrand(brand);
    final brandLabel = _shortBrandLabel(brand);
    final targetPort = overridePort ?? protocol.defaultPort;
    final cleanOverrideHost = overrideHost?.trim() ?? '';
    final cleanOverrideSsid = overrideSsid?.trim() ?? '';
    final cleanOverridePass = overridePassphrase ?? '';
    var preferredPass = cleanOverridePass.isNotEmpty
        ? cleanOverridePass
        : (saved?.wifiPassphrase ?? '');
    var knownSsid = cleanOverrideSsid.isNotEmpty
        ? cleanOverrideSsid
        : (saved?.wifiSsid.trim() ?? '');
    var usbAttemptFailed = false;
    var skippedPrefixDueToEmptyPass = false;

    // Persist user-entered SSID & passphrase immediately before attempting Wi-Fi
    // bind so users never have to retype credentials on transient failures.
    if (cleanOverrideSsid.isNotEmpty || cleanOverridePass.isNotEmpty) {
      await _rememberConnectedCamera(
        brand: brand,
        wifiSsid: knownSsid,
        wifiPassphrase: preferredPass,
        gatewayHost: cleanOverrideHost,
        ble: ble,
        overwriteEmptyPassphrase: false,
      );
      if (_isConnectCancelled(gen)) return false;
    }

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

      // Ensure phone Wi-Fi radio is ON before attempting any Wi-Fi probe or
      // camera hotspot switch (if OFF, opens Android Wi-Fi quick toggle panel
      // and waits seamlessly for the user to flip it ON).
      if (!await _ensurePhoneWifiReadyForConnect(gen)) {
        return false;
      }

      // Level 2: Already on camera Wi-Fi or already directly reachable (fixes
      // phones already joined to camera AP AND MuMu emulator TCP forwarding)
      _setSmartConnectStep('正在检测当前相机 Wi-Fi…');
      final currentBind = await _native.bindToCurrentCameraWifi();
      if (_isConnectCancelled(gen)) {
        if (currentBind.bound) {
          await _unbindCameraWifiSafely();
        }
        return false;
      }
      if (currentBind.bound) {
        _recordBoundWifiRadio(currentBind);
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
            checkVpnOnFastFailure: true,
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
              wifiSsid: currentBind.ssid ?? knownSsid,
              wifiPassphrase: preferredPass,
              gatewayHost: host,
              wifiBssid: currentBind.bssid,
              ble: ble,
            );
            return true;
          }
          if (_vpnHijackDetected) {
            await _unbindCameraWifiSafely();
            _wakeupPhase = WakeupPhase.idle;
            _statusError = _vpnHijackErrorMessage;
            await disconnect();
            return false;
          }
        }
        // Protocol probing failed after Wi-Fi bind: unbind immediately so the
        // process is never left stuck on an unreachable Wi-Fi network.
        await _unbindCameraWifiSafely();
      } else {
        // Quick direct probe before triggering Android bindToCameraWifi picker
        final quickHost = cleanOverrideHost.isNotEmpty
            ? cleanOverrideHost
            : (saved != null && saved.lastGatewayHost.trim().isNotEmpty
                ? saved.lastGatewayHost.trim()
                : profile.defaultGatewayHost);
        _setSmartConnectStep('正在快速探测相机直连通道…');
        final quickSession = await _tryConnectWifiProtocol(
          protocol: protocol,
          host: quickHost,
          port: targetPort,
          timeout: const Duration(seconds: 2),
        );
        if (_isConnectCancelled(gen)) {
          await quickSession?.disconnect();
          return false;
        }
        if (quickSession != null && await _attachSession(quickSession)) {
          if (_isConnectCancelled(gen)) {
            await disconnect();
            return false;
          }
          await _rememberConnectedCamera(
            brand: brand,
            wifiSsid: knownSsid,
            wifiPassphrase: preferredPass,
            gatewayHost: quickHost,
            ble: ble,
          );
          return true;
        }
      }

      if (_isConnectCancelled(gen)) return false;

      // Level 3a: Optional BLE wakeup (when BLE is paired/connected)
      var bleWakeTriggered = false;
      String? bleFailureDiagnostic;
      if (ble.isConnected || (saved?.hasBleDevice ?? false)) {
        _setWakeupProgressStep('正在通过蓝牙唤醒$brandLabel相机…');
        _wakeupPhase = WakeupPhase.bleWaking;
        _safeNotify();

        final wakeRes = await _wakeupSavedCamera(
          brand: brand,
          ble: ble,
          saved: saved,
          serviceUuid: profile.bleServiceUuid,
          generation: gen,
        );
        if (_isConnectCancelled(gen)) return false;

        final outcome = wakeRes.outcome;
        if (outcome != null) {
          bleWakeTriggered = outcome.succeeded;
          if (cleanOverrideSsid.isEmpty &&
              outcome.ssid != null &&
              outcome.ssid!.trim().isNotEmpty) {
            knownSsid = outcome.ssid!.trim();
          }
          if (cleanOverridePass.isEmpty &&
              outcome.passphrase != null &&
              outcome.passphrase!.isNotEmpty) {
            preferredPass = outcome.passphrase!;
          }
          if (bleWakeTriggered) {
            _setWakeupProgressStep('蓝牙已唤醒相机，等待相机启动 Wi-Fi 热点…');
            final settle = ble.isSimulatedBle
                ? const Duration(milliseconds: 100)
                : _postWakeupSettleDelay;
            if (!await _delayCancellable(settle, gen)) return false;
          }
        }
        if (!bleWakeTriggered) {
          bleFailureDiagnostic = wakeRes.diagnosticNote?.trim();
        }
      }

      // Level 3b: Bind remembered / user-entered camera SSID + BSSID fast join
      // (with post-BLE-wakeup AP boot retry) + PTP/IP retry
      if (knownSsid.isNotEmpty) {
        _wakeupPhase = WakeupPhase.bindingWifi;
        final bindRes = await _bindCameraWifiWithWakeupRetry(
          brand: brand,
          ssid: knownSsid,
          passphrase: preferredPass,
          savedBssid: _matchingSavedBssid(saved, knownSsid),
          bleWakeTriggered: bleWakeTriggered,
          generation: gen,
          isSimulatedBle: ble.isSimulatedBle,
        );
        if (_isConnectCancelled(gen)) {
          if (bindRes.bound) {
            await _unbindCameraWifiSafely();
          }
          return false;
        }
        if (bindRes.bound) {
          _recordBoundWifiRadio(bindRes);
          _wakeupPhase = WakeupPhase.connectingHighSpeed;
          final hosts = <String>{
            if (cleanOverrideHost.isNotEmpty) cleanOverrideHost,
            if (bindRes.gatewayIp != null &&
                bindRes.gatewayIp!.trim().isNotEmpty)
              bindRes.gatewayIp!.trim(),
            if (saved != null && saved.lastGatewayHost.trim().isNotEmpty)
              saved.lastGatewayHost.trim(),
            profile.defaultGatewayHost,
          }.toList(growable: false);

          final connected = await _connectWifiWithRetry(
            protocol: protocol,
            hosts: hosts,
            port: targetPort,
            generation: gen,
            attemptTimeout: bleWakeTriggered
                ? const Duration(seconds: 8)
                : const Duration(seconds: 6),
            backoffs: bleWakeTriggered
                ? _postWakeupWifiBackoffs
                : const [
                    Duration.zero,
                    Duration(milliseconds: 1000),
                    Duration(milliseconds: 1500),
                    Duration(milliseconds: 2000),
                  ],
            stepPrefix: '热点已接入，正在建立高速通道…',
            wifiBound: true,
          );
          if (_isConnectCancelled(gen)) {
            await connected?.session.disconnect();
            await _unbindCameraWifiSafely();
            return false;
          }
          if (connected != null && await _attachSession(connected.session)) {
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
              wifiSsid: bindRes.ssid ?? knownSsid,
              wifiPassphrase: preferredPass,
              gatewayHost: connected.host,
              wifiBssid: bindRes.bssid,
              ble: ble,
            );
            return true;
          }
          await _unbindCameraWifiSafely();
          if (_vpnHijackDetected) {
            _wakeupPhase = WakeupPhase.idle;
            _statusError = _vpnHijackErrorMessage;
            await disconnect();
            return false;
          }
        }
      }

      if (_isConnectCancelled(gen)) return false;

      // Level 4: Brand-prefix auto Wi-Fi picker — skip when an exact known SSID
      // already failed Level 3b so we never stack 3 extra 35s system Wi-Fi
      // pickers on top of a failed wakeup.
      if (preferredPass.isNotEmpty && knownSsid.isEmpty) {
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
            _recordBoundWifiRadio(prefixBind);
            final hosts = <String>{
              if (cleanOverrideHost.isNotEmpty) cleanOverrideHost,
              if (prefixBind.gatewayIp != null &&
                  prefixBind.gatewayIp!.trim().isNotEmpty)
                prefixBind.gatewayIp!.trim(),
              profile.defaultGatewayHost,
            }.toList(growable: false);
            final connected = await _connectWifiWithRetry(
              protocol: protocol,
              hosts: hosts,
              port: targetPort,
              generation: gen,
              attemptTimeout: const Duration(seconds: 6),
              stepPrefix: '已接入相机热点，正在建立高速通道…',
              wifiBound: true,
            );
            if (_isConnectCancelled(gen)) {
              await connected?.session.disconnect();
              await _unbindCameraWifiSafely();
              return false;
            }
            if (connected != null && await _attachSession(connected.session)) {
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
                wifiSsid: prefixBind.ssid ?? knownSsid,
                wifiPassphrase: preferredPass,
                gatewayHost: connected.host,
                wifiBssid: prefixBind.bssid,
                ble: ble,
              );
              return true;
            }
            await _unbindCameraWifiSafely();
            if (_vpnHijackDetected) {
              _wakeupPhase = WakeupPhase.idle;
              _statusError = _vpnHijackErrorMessage;
              await disconnect();
              return false;
            }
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
        timeout: const Duration(seconds: 6),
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
          wifiSsid: knownSsid,
          wifiPassphrase: preferredPass,
          gatewayHost: fallbackHost,
          ble: ble,
        );
        return true;
      }

      if (_isConnectCancelled(gen)) return false;

      _wakeupPhase = WakeupPhase.idle;
      final probeReason = _lastWifiProbeError != null
          ? '（原因：$_lastWifiProbeError）'
          : '';
      final blePrefix = (bleFailureDiagnostic != null &&
              bleFailureDiagnostic.isNotEmpty)
          ? '$bleFailureDiagnostic '
          : '';
      _statusError = usbAttemptFailed
          ? '数据线授权未完成，且未发现$brandLabel相机热点$probeReason。请重新插拔数据线并点“允许”，或先点击「添加相机」完成蓝牙配对。'
          : blePrefix.isNotEmpty
              ? '$blePrefix未能接入$brandLabel相机热点$probeReason。'
              : skippedPrefixDueToEmptyPass
                  ? '未检测到已连接的$brandLabel相机热点$probeReason。请先点击「添加相机」完成蓝牙一次配对，或在手机系统设置 → WLAN 手动连上相机 Wi-Fi 后重试。'
                  : '未自动发现$brandLabel相机$probeReason。请点击「添加相机」蓝牙配对唤醒，或确认手机系统 WLAN 已连上相机热点。';
      await disconnect();
      return false;
    } catch (e) {
      if (_isConnectCancelled(gen)) return false;
      _wakeupPhase = WakeupPhase.idle;
      _lastWifiProbeError ??= _summarizeConnectError(e);
      _statusError =
          '连接$brandLabel相机时未能完成握手（原因：$_lastWifiProbeError）。请确认相机 Wi-Fi 已开启后重试。';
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
  /// saves the camera profile immediately so subsequent 1-tap "下载照片" calls
  /// never require retyping SSID or passphrase.
  Future<bool> connectFromWifiQr(
    CameraWifiCredentials creds, {
    required CameraBrand fallbackBrand,
  }) async {
    final gen = ++_connectGeneration;
    _lastSleepNotice = null;
    await _ensureSavedCamerasLoaded();
    if (_isConnectCancelled(gen)) return false;
    await disconnect();
    if (_isConnectCancelled(gen)) return false;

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

    // Persist SSID & passphrase immediately before attempting Wi-Fi bind so
    // users never have to retype credentials like Z_5_8002847 / WNIKONZ5.
    await _rememberConnectedCamera(
      brand: brand,
      wifiSsid: ssid,
      wifiPassphrase: creds.passphrase,
      gatewayHost: host,
      overwriteEmptyPassphrase: true,
    );
    if (_isConnectCancelled(gen)) return false;

    _isConnecting = true;
    _statusError = null;
    _vpnHijackDetected = false;
    _lastWifiProbeError = null;
    _setSmartConnectStep('正在检测是否已连上相机热点「$ssid」…');

    try {
      if (!await _ensurePhoneWifiReadyForConnect(gen)) {
        return false;
      }
      final savedForBrand = _savedCameras.forBrand(brand);
      // 1) Probe if camera is already reachable via current camera Wi-Fi or
      // direct TCP (fixes phones already on camera AP AND MuMu emulator).
      final currentBind = await _native.bindToCurrentCameraWifi();
      if (_isConnectCancelled(gen)) {
        if (currentBind.bound) {
          await _unbindCameraWifiSafely();
        }
        return false;
      }
      if (currentBind.bound) {
        final alreadyHosts = <String>{
          host,
          if (currentBind.gatewayIp != null &&
              currentBind.gatewayIp!.trim().isNotEmpty)
            currentBind.gatewayIp!.trim(),
          profile.defaultGatewayHost,
        }.toList(growable: false);
        for (final candidate in alreadyHosts) {
          if (_isConnectCancelled(gen)) {
            await _unbindCameraWifiSafely();
            return false;
          }
          final existingSession = await _tryConnectWifiProtocol(
            protocol: protocol,
            host: candidate,
            port: protocol.defaultPort,
            timeout: const Duration(seconds: 4),
            checkVpnOnFastFailure: true,
          );
          if (_isConnectCancelled(gen)) {
            await existingSession?.disconnect();
            await _unbindCameraWifiSafely();
            return false;
          }
          if (existingSession != null && await _attachSession(existingSession)) {
            if (_isConnectCancelled(gen)) {
              await disconnect();
              return false;
            }
            await _rememberConnectedCamera(
              brand: brand,
              wifiSsid: ssid,
              wifiPassphrase: creds.passphrase,
              gatewayHost: candidate,
              wifiBssid: currentBind.bssid,
              overwriteEmptyPassphrase: true,
            );
            return true;
          }
          if (_vpnHijackDetected) {
            await _unbindCameraWifiSafely();
            _statusError = _vpnHijackErrorMessage;
            await disconnect();
            return false;
          }
        }
        await _unbindCameraWifiSafely();
      } else {
        final quickSession = await _tryConnectWifiProtocol(
          protocol: protocol,
          host: host,
          port: protocol.defaultPort,
          timeout: const Duration(seconds: 2),
        );
        if (_isConnectCancelled(gen)) {
          await quickSession?.disconnect();
          return false;
        }
        if (quickSession != null && await _attachSession(quickSession)) {
          if (_isConnectCancelled(gen)) {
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
        }
      }

      // 2) Bind OS Wi-Fi to the camera hotspot and retry PTP/IP with backoff.
      _setSmartConnectStep('正在接入相机热点「$ssid」…');
      final bindRes = await _bindCameraWifiWithBssidFallback(
        brand: brand,
        ssid: ssid,
        passphrase: creds.passphrase,
        savedBssid: _matchingSavedBssid(savedForBrand, ssid),
        generation: gen,
      );
      if (_isConnectCancelled(gen)) {
        if (bindRes.bound) {
          await _unbindCameraWifiSafely();
        }
        return false;
      }
      if (!bindRes.bound) {
        final reason = _lastWifiProbeError != null
            ? '（$_lastWifiProbeError）'
            : '';
        _statusError =
            '已记住热点「$ssid」，但系统未能自动接入$reason。请确认相机仍开启 Wi-Fi，或在系统设置 → WLAN 手动连上后再试。';
        await disconnect();
        return false;
      }
      _recordBoundWifiRadio(bindRes);

      final retryHosts = <String>{
        host,
        if (bindRes.gatewayIp != null && bindRes.gatewayIp!.trim().isNotEmpty)
          bindRes.gatewayIp!.trim(),
        profile.defaultGatewayHost,
      }.toList(growable: false);
      final connected = await _connectWifiWithRetry(
        protocol: protocol,
        hosts: retryHosts,
        port: protocol.defaultPort,
        generation: gen,
        attemptTimeout: const Duration(seconds: 6),
        stepPrefix: '热点已连上，正在连接$brandLabel相机…',
        wifiBound: true,
      );
      if (_isConnectCancelled(gen)) {
        await connected?.session.disconnect();
        await _unbindCameraWifiSafely();
        return false;
      }
      if (connected == null || !await _attachSession(connected.session)) {
        if (_vpnHijackDetected) {
          _statusError = _vpnHijackErrorMessage;
        } else {
          final reason = _lastWifiProbeError != null
              ? '（原因：$_lastWifiProbeError）'
              : '';
          _statusError =
              '已接入并记住「$ssid」，但$brandLabel相机未响应传输握手$reason。请确认相机处于「连接至智能设备 / Wi-Fi 连接」界面后重试。';
        }
        await disconnect();
        return false;
      }

      await _rememberConnectedCamera(
        brand: brand,
        wifiSsid: bindRes.ssid ?? ssid,
        wifiPassphrase: creds.passphrase,
        gatewayHost: connected.host,
        wifiBssid: bindRes.bssid,
        overwriteEmptyPassphrase: true,
      );
      return true;
    } catch (e) {
      if (_isConnectCancelled(gen)) return false;
      _lastWifiProbeError ??= _summarizeConnectError(e);
      _statusError =
          '已记住「$ssid」，但连接未成功（原因：$_lastWifiProbeError）。请核对相机热点状态，或在系统设置 → WLAN 手动连接后再试。';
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
    final gen = ++_connectGeneration;
    _lastSleepNotice = null;
    await _ensureSavedCamerasLoaded();
    if (_isConnectCancelled(gen)) return false;
    await disconnect();
    if (_isConnectCancelled(gen)) return false;
    _isConnecting = true;
    _statusError = null;
    _vpnHijackDetected = false;
    notifyListeners();

    try {
      String? capturedBssid;
      var resolvedHost = host.trim();
      var wifiBound = false;
      if (bindOsWifi && ssid.trim().isNotEmpty) {
        if (!await _ensurePhoneWifiReadyForConnect(gen)) {
          return false;
        }
        final savedForBrand = _savedCameras.forBrand(protocol.brand);
        final bindRes = await _bindCameraWifiWithBssidFallback(
          brand: protocol.brand,
          ssid: ssid.trim(),
          passphrase: passphrase,
          savedBssid: _matchingSavedBssid(savedForBrand, ssid),
          generation: gen,
        );
        if (_isConnectCancelled(gen)) {
          if (bindRes.bound) {
            await _unbindCameraWifiSafely();
          }
          return false;
        }
        if (!bindRes.bound) {
          throw StateError('无法绑定到相机 Wi-Fi "$ssid"');
        }
        _recordBoundWifiRadio(bindRes);
        wifiBound = true;
        capturedBssid = bindRes.bssid;
        if (resolvedHost.isEmpty &&
            bindRes.gatewayIp != null &&
            bindRes.gatewayIp!.trim().isNotEmpty) {
          resolvedHost = bindRes.gatewayIp!.trim();
        }
      }

      final sw = Stopwatch()..start();
      late final CameraSession session;
      try {
        session = await _openWifiProtocolSession(
          protocol: protocol,
          host: resolvedHost,
          port: port,
        );
      } catch (e) {
        if (wifiBound && await _detectVpnHijackOnFastReset(sw.elapsed, e)) {
          _statusError = _vpnHijackErrorMessage;
          await disconnect();
          return false;
        }
        rethrow;
      }
      final ok = await _attachSession(session);
      if (ok) {
        await _rememberConnectedCamera(
          brand: protocol.brand,
          wifiSsid: ssid.trim(),
          wifiPassphrase: passphrase,
          gatewayHost: resolvedHost,
          wifiBssid: capturedBssid,
          overwriteEmptyPassphrase: true,
        );
      }
      return ok;
    } catch (e) {
      _statusError = _vpnHijackDetected ? _vpnHijackErrorMessage : 'Wi-Fi 连接失败: $e';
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

  /// Opens a local RAW / media file from device storage into a
  /// [LocalFileCameraSession] (appending if a local session is already active).
  Future<CameraMediaItem?> openLocalMediaFile({
    bool preferGallery = true,
  }) async {
    final mediaPicker = _localMediaPicker;
    final legacyPicker = _localFilePicker;
    final picked = mediaPicker != null
        ? await mediaPicker(preferGallery: preferGallery)
        : (legacyPicker != null
            ? await legacyPicker()
            : await _native.pickLocalMediaFile(preferGallery: preferGallery));
    if (picked == null || picked.filePath.trim().isEmpty) {
      return null;
    }

    _lastSleepNotice = null;
    _isConnecting = true;
    _statusError = null;
    _safeNotify();

    try {
      final current = _session;
      if (current is LocalFileCameraSession && current.isConnected) {
        final added = await current.addLocalFile(picked);
        _largePreviewCache.remove(added.id);
        _thumbCache.remove(added.id);
        await reloadMedia();
        return added;
      }

      await disconnect();
      final localSession = LocalFileCameraSession();
      final added = await localSession.addLocalFile(picked);
      await _attachSession(localSession);
      return added;
    } catch (e) {
      _statusError = '打开本地文件失败: $e';
      _safeNotify();
      return null;
    } finally {
      _isConnecting = false;
      _safeNotify();
    }
  }

  Future<CameraMediaItem?> openLocalRawFile({bool preferGallery = true}) =>
      openLocalMediaFile(preferGallery: preferGallery);

  /// Streams exact original file bytes from the active [CameraSession] without
  /// re-encoding (used for bit-exact original RAW delivery).
  Future<Uint8List?> readOriginalMediaBytes(CameraMediaItem item) async {
    final session = _session;
    if (session == null || !session.isConnected) return null;
    final builder = BytesBuilder(copy: false);
    await session.downloadMedia(
      item.id,
      onChunk: builder.add,
    );
    final bytes = builder.takeBytes();
    return bytes.isEmpty ? null : bytes;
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
    final gen = ++_connectGeneration;
    _lastSleepNotice = null;
    await _ensureSavedCamerasLoaded();
    if (_isConnectCancelled(gen)) return false;
    await disconnect();
    if (_isConnectCancelled(gen)) return false;
    _isConnecting = true;
    _statusError = null;
    _vpnHijackDetected = false;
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
        if (_isConnectCancelled(gen)) return false;
        await ble.wakeupCameraWifi(
          brand: brand,
          savedCameras: _savedCameras,
        );
        if (_isConnectCancelled(gen)) return false;
        _wakeupPhase = WakeupPhase.connectingHighSpeed;
        _wakeupStatusMessage =
            'BLE 唤醒成功，已切换至 ${profile.highSpeedProtocolLabel} 高速直传…';
        notifyListeners();

        final session = await _simulatorStarter(brand);
        if (_isConnectCancelled(gen)) {
          await session.disconnect();
          return false;
        }
        final ok = await _attachSession(session);
        if (ok) {
          _isPowerOffSession = true;
          _wakeupPhase = WakeupPhase.ready;
          _wakeupStatusMessage = '关机高速取图已就绪（传完可点「远程休眠」恢复省电待机）';
        }
        return ok;
      }

      final saved = _savedCameras.forBrand(brand);
      if (!await _ensurePhoneWifiReadyForConnect(gen)) {
        return false;
      }
      var targetSsid =
          ssid.trim().isNotEmpty ? ssid.trim() : (saved?.wifiSsid.trim() ?? '');
      var targetPass =
          passphrase.isNotEmpty ? passphrase : (saved?.wifiPassphrase ?? '');
      var resolvedGatewayHost = host.trim().isNotEmpty
          ? host.trim()
          : (saved != null && saved.lastGatewayHost.trim().isNotEmpty
              ? saved.lastGatewayHost.trim()
              : profile.defaultGatewayHost);
      _lastWifiProbeError = null;

      // Step 1 & 2: Reconnect saved BLE camera if needed and run brand-verified BLE Wi-Fi wakeup
      // (including Nikon SnapBridge two-step deep-sleep wake pulse & multi-attempt reconnect).
      if (!ble.isConnected && saved != null && saved.hasBleDevice) {
        _setWakeupProgressStep(
          '正在重连已保存的蓝牙相机（${saved.bleDeviceName ?? saved.bleDeviceId}）…',
        );
      }
      var bleWakeSucceeded = false;
      String? bleDiagnosticNote;
      final wakeRes = await _wakeupSavedCamera(
        brand: brand,
        ble: ble,
        saved: saved,
        serviceUuid: profile.bleServiceUuid,
        generation: gen,
      );
      if (_isConnectCancelled(gen)) return false;

      final outcome = wakeRes.outcome;
      if (outcome != null) {
        bleWakeSucceeded = outcome.succeeded;
        if (ssid.trim().isEmpty &&
            outcome.ssid != null &&
            outcome.ssid!.trim().isNotEmpty) {
          targetSsid = outcome.ssid!.trim();
        }
        if (passphrase.isEmpty &&
            outcome.passphrase != null &&
            outcome.passphrase!.isNotEmpty) {
          targetPass = outcome.passphrase!;
        }
        if (!bleWakeSucceeded) {
          final bleErr =
              (wakeRes.diagnosticNote ?? outcome.diagnosticNote ?? ble.lastError)
                  ?.trim();
          bleDiagnosticNote = (bleErr != null && bleErr.isNotEmpty)
              ? '$bleErr '
              : '${_shortBrandLabel(brand)} BLE 唤醒未获相机确认。';
        }
      } else {
        final diag = wakeRes.diagnosticNote?.trim();
        if (diag != null && diag.isNotEmpty) {
          bleDiagnosticNote = '$diag ';
        } else {
          bleDiagnosticNote = brand == CameraBrand.nikon
              ? '当前未连上相机蓝牙（尼康 Z 系列关机唤醒要求机身「连接到智能设备 → 关机时发送」已开启，并完成 SnapBridge 00002000 Blowfish 鉴权）。'
              : '当前未连上${_shortBrandLabel(brand)}相机蓝牙。';
        }
      }

      if (bleWakeSucceeded) {
        // Allow realistic camera Wi-Fi AP bring-up time after BLE wakeup.
        _wakeupStatusMessage = '蓝牙已唤醒相机，等待相机 Wi-Fi 热点启动…';
        notifyListeners();
        final settle = ble.isSimulatedBle
            ? const Duration(milliseconds: 100)
            : _postWakeupSettleDelay;
        if (!await _delayCancellable(settle, gen)) return false;
      } else if (targetSsid.isEmpty && host.trim().isEmpty) {
        // Check if phone is already on camera Wi-Fi before giving up.
        final currentBind = await _native.bindToCurrentCameraWifi();
        if (!currentBind.bound) {
          _wakeupPhase = WakeupPhase.idle;
          _wakeupStatusMessage = null;
          _statusError =
              '$bleDiagnosticNote请先点击「添加相机」完成蓝牙配对，或在相机菜单开启「连接至智能设备 → Wi-Fi 连接」后在系统 WLAN 连接。';
          await disconnect();
          return false;
        }
        if (currentBind.gatewayIp != null &&
            currentBind.gatewayIp!.trim().isNotEmpty) {
          resolvedGatewayHost = currentBind.gatewayIp!.trim();
        }
      } else {
        _wakeupStatusMessage = '$bleDiagnosticNote将直接尝试 Wi-Fi 连接…';
        notifyListeners();
      }

      final protocol = _protocolForBrand(brand);
      final targetPort = port ?? protocol.defaultPort;

      // Probe current Wi-Fi first before binding to avoid redundant Android prompts.
      final currentBind = await _native.bindToCurrentCameraWifi();
      if (_isConnectCancelled(gen)) {
        if (currentBind.bound) {
          await _unbindCameraWifiSafely();
        }
        return false;
      }
      if (currentBind.bound) {
        _recordBoundWifiRadio(currentBind);
        final currentHosts = <String>{
          resolvedGatewayHost,
          if (currentBind.gatewayIp != null &&
              currentBind.gatewayIp!.trim().isNotEmpty)
            currentBind.gatewayIp!.trim(),
          profile.defaultGatewayHost,
        }.toList(growable: false);
        for (final candidate in currentHosts) {
          final existingSession = await _tryConnectWifiProtocol(
            protocol: protocol,
            host: candidate,
            port: targetPort,
            timeout: const Duration(seconds: 4),
            checkVpnOnFastFailure: true,
          );
          if (existingSession != null && await _attachSession(existingSession)) {
            _isPowerOffSession = bleWakeSucceeded;
            _wakeupPhase = WakeupPhase.ready;
            _wakeupStatusMessage = bleWakeSucceeded
                ? '关机高速取图已就绪（传完可点「远程休眠」恢复省电待机）'
                : '已通过相机 Wi-Fi 直连就绪（BLE 未唤醒，直接接入了已开启的相机热点）';
            await _rememberConnectedCamera(
              brand: brand,
              wifiSsid: currentBind.ssid ?? targetSsid,
              wifiPassphrase: targetPass,
              gatewayHost: candidate,
              wifiBssid: currentBind.bssid,
              ble: ble,
            );
            return true;
          }
          if (_vpnHijackDetected) {
            await _unbindCameraWifiSafely();
            _wakeupPhase = WakeupPhase.idle;
            _wakeupStatusMessage = null;
            _statusError = _vpnHijackErrorMessage;
            await disconnect();
            return false;
          }
        }
        await _unbindCameraWifiSafely();
      }

      var wifiBound = false;
      String? capturedBssid;
      if (targetSsid.isNotEmpty) {
        _wakeupPhase = WakeupPhase.bindingWifi;
        _wakeupStatusMessage = '正在连接相机热点 "$targetSsid"…';
        notifyListeners();
        final bindRes = await _bindCameraWifiWithWakeupRetry(
          brand: brand,
          ssid: targetSsid,
          passphrase: targetPass,
          savedBssid: _matchingSavedBssid(saved, targetSsid),
          bleWakeTriggered: bleWakeSucceeded,
          generation: gen,
          isSimulatedBle: ble.isSimulatedBle,
        );
        if (_isConnectCancelled(gen)) {
          if (bindRes.bound) {
            await _unbindCameraWifiSafely();
          }
          return false;
        }
        if (!bindRes.bound) {
          _wakeupPhase = WakeupPhase.idle;
          _wakeupStatusMessage = null;
          _statusError =
              '${bleDiagnosticNote ?? ''}未能接入相机热点「$targetSsid」。请确认相机无线功能处于开启状态，或在系统设置 → WLAN 中手动切换至该热点。';
          await disconnect();
          return false;
        }
        _recordBoundWifiRadio(bindRes);
        wifiBound = true;
        capturedBssid = bindRes.bssid;
        if (bindRes.gatewayIp != null &&
            bindRes.gatewayIp!.trim().isNotEmpty &&
            host.trim().isEmpty) {
          resolvedGatewayHost = bindRes.gatewayIp!.trim();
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
        if (_isConnectCancelled(gen)) {
          if (prefixBind.bound) {
            await _unbindCameraWifiSafely();
          }
          return false;
        }
        if (prefixBind.bound) {
          _recordBoundWifiRadio(prefixBind);
          wifiBound = true;
          capturedBssid = prefixBind.bssid;
          if (prefixBind.gatewayIp != null &&
              prefixBind.gatewayIp!.trim().isNotEmpty &&
              host.trim().isEmpty) {
            resolvedGatewayHost = prefixBind.gatewayIp!.trim();
          }
        }
      }

      if (_isConnectCancelled(gen)) return false;

      _wakeupPhase = WakeupPhase.connectingHighSpeed;
      _wakeupStatusMessage = '正在建立 ${profile.highSpeedProtocolLabel} 高速通道…';
      notifyListeners();

      final hosts = <String>{
        resolvedGatewayHost,
        profile.defaultGatewayHost,
      }.toList(growable: false);
      final connected = await _connectWifiWithRetry(
        protocol: protocol,
        hosts: hosts,
        port: targetPort,
        generation: gen,
        attemptTimeout: bleWakeSucceeded
            ? const Duration(seconds: 8)
            : const Duration(seconds: 6),
        backoffs: bleWakeSucceeded
            ? _postWakeupWifiBackoffs
            : const [
                Duration.zero,
                Duration(milliseconds: 1000),
                Duration(milliseconds: 1500),
                Duration(milliseconds: 2000),
              ],
        wifiBound: wifiBound,
      );
      if (_isConnectCancelled(gen)) {
        await connected?.session.disconnect();
        await _unbindCameraWifiSafely();
        return false;
      }
      if (connected == null || !await _attachSession(connected.session)) {
        _wakeupPhase = WakeupPhase.idle;
        _wakeupStatusMessage = null;
        if (_vpnHijackDetected) {
          _statusError = _vpnHijackErrorMessage;
        } else {
          final reason = _lastWifiProbeError != null
              ? '（原因：$_lastWifiProbeError）'
              : '';
          _statusError =
              '${bleDiagnosticNote ?? ''}Wi-Fi 直连未能完成握手$reason。请确认相机已开启 Wi-Fi 连接界面，再点「下载照片」。';
        }
        await disconnect();
        return false;
      }

      _isPowerOffSession = bleWakeSucceeded;
      _wakeupPhase = WakeupPhase.ready;
      _wakeupStatusMessage = bleWakeSucceeded
          ? '关机高速取图已就绪（传完可点「远程休眠」恢复省电待机）'
          : '已通过相机 Wi-Fi 直连就绪（BLE 未唤醒，直接接入了相机热点）';
      await _rememberConnectedCamera(
        brand: brand,
        wifiSsid: targetSsid,
        wifiPassphrase: targetPass,
        gatewayHost: connected.host,
        wifiBssid: capturedBssid,
        ble: ble,
      );
      return true;
    } catch (e) {
      if (_isConnectCancelled(gen)) return false;
      _wakeupPhase = WakeupPhase.idle;
      _wakeupStatusMessage = null;
      _statusError = '关机 BLE 唤醒连接失败: $e';
      await disconnect();
      return false;
    } finally {
      if (!_disposed && gen == _connectGeneration) {
        _isConnecting = false;
        _safeNotify();
      }
    }
  }

  void _setWakeupProgressStep(String message) {
    _smartConnectStepMessage = message;
    _wakeupStatusMessage = message;
    _safeNotify();
  }

  String? _resolveConcreteDeviceName(
    String? rawFreshName,
    String? fallbackName,
  ) {
    final trimmedFresh = rawFreshName?.trim();
    final trimmedFallback = fallbackName?.trim();
    if (trimmedFresh != null &&
        trimmedFresh.isNotEmpty &&
        !BleGpsController.isGenericCameraLabel(trimmedFresh)) {
      return trimmedFresh;
    }
    if (trimmedFallback != null && trimmedFallback.isNotEmpty) {
      return trimmedFallback;
    }
    return trimmedFresh;
  }

  static bool _isFatalLocalBluetoothError(String? error) {
    if (error == null || error.isEmpty) return false;
    return error.contains('手机蓝牙未开启') || error.contains('附近设备 / 蓝牙');
  }

  /// Wakes a saved camera over BLE, implementing Nikon SnapBridge's verified
  /// two-step deep-sleep wake pulse (`isDeepSleep && !hasQuickWakeUp` -> brief
  /// GATT ACL connect + 50ms + graceful disconnect -> wait -> fresh re-scan ->
  /// multi-attempt reconnect + Blowfish auth + `00002005=[0x01]`).
  Future<
      ({
        BleWakeupOutcome? outcome,
        String? diagnosticNote,
        bool deepSleepPulseSent,
        bool sawLiveAdvertisement,
      })> _wakeupSavedCamera({
    required CameraBrand brand,
    required BleGpsController ble,
    SavedCameraProfile? saved,
    required String serviceUuid,
    required int generation,
    Duration? scanTimeout,
    Duration? connectTimeout,
  }) async {
    final effectiveScanTimeout = scanTimeout ?? _bleWakeupScanTimeout;
    final effectiveConnectTimeout = connectTimeout ?? _bleWakeupConnectTimeout;
    var connectedId = ble.connectedDeviceId?.trim();
    var connectedName = ble.connectedDeviceName;

    // Fast path: BLE is already connected (e.g., simulated BLE or user already connected).
    if (ble.isConnected) {
      final immediateOutcome = await ble.wakeupCameraWifi(
        brand: brand,
        savedCameras: _savedCameras,
      );
      if (_isConnectCancelled(generation)) {
        return (
          outcome: null,
          diagnosticNote: null,
          deepSleepPulseSent: false,
          sawLiveAdvertisement: false,
        );
      }
      if (immediateOutcome.succeeded ||
          brand != CameraBrand.nikon ||
          ble.isSimulatedBle) {
        return (
          outcome: immediateOutcome,
          diagnosticNote: immediateOutcome.succeeded
              ? null
              : (immediateOutcome.diagnosticNote ?? ble.lastError),
          deepSleepPulseSent: false,
          sawLiveAdvertisement: false,
        );
      }
      // Nikon BLE was connected but auth/wakeup failed (e.g., stale pre-sleep
      // GATT cache); disconnect cleanly and fall through into the Nikon retry loop.
      await ble.disconnect();
      if (_isConnectCancelled(generation)) {
        return (
          outcome: null,
          diagnosticNote: null,
          deepSleepPulseSent: false,
          sawLiveAdvertisement: false,
        );
      }
    }

    // Non-Nikon brands keep the single reconnect + wakeup path.
    if (brand != CameraBrand.nikon) {
      if (saved != null && saved.hasBleDevice) {
        await _reconnectSavedBle(
          brand: brand,
          ble: ble,
          saved: saved,
          serviceUuid: serviceUuid,
          scanTimeout: effectiveScanTimeout,
          connectTimeout: effectiveConnectTimeout,
          generation: generation,
        );
        if (_isConnectCancelled(generation)) {
          return (
            outcome: null,
            diagnosticNote: null,
            deepSleepPulseSent: false,
            sawLiveAdvertisement: false,
          );
        }
      }
      if (!ble.isConnected) {
        return (
          outcome: null,
          diagnosticNote: ble.lastError,
          deepSleepPulseSent: false,
          sawLiveAdvertisement: false,
        );
      }
      final outcome = await ble.wakeupCameraWifi(
        brand: brand,
        savedCameras: _savedCameras,
      );
      return (
        outcome: outcome,
        diagnosticNote: outcome.succeeded
            ? null
            : (outcome.diagnosticNote ?? ble.lastError),
        deepSleepPulseSent: false,
        sawLiveAdvertisement: true,
      );
    }

    // Nikon deep-sleep & multi-attempt wakeup state machine.
    final fallbackDeviceId = saved?.bleDeviceId?.trim() ?? connectedId;
    if (fallbackDeviceId == null || fallbackDeviceId.isEmpty) {
      return (
        outcome: null,
        diagnosticNote: ble.lastError,
        deepSleepPulseSent: false,
        sawLiveAdvertisement: false,
      );
    }

    const maxLiveScans = 4; // Stay safely under Android's 5-scans/30s quota.
    const maxDeepSleepPulses = 1; // Match SnapBridge: 1 wake pulse, then normal connect retries.
    var scanCount = 0;
    var deepSleepPulsesSent = 0;
    var sawLiveAdv = false;
    var sawClientIdMismatch = false;
    int? mismatchedAdvClientId;
    var targetDeviceId = fallbackDeviceId;
    var targetDeviceName = _resolveConcreteDeviceName(
      connectedName,
      saved?.bleDeviceName,
    );
    String? lastDiagnostic;
    BleWakeupOutcome? lastOutcome;

    Future<NativeBleDevice?> runLiveScan() async {
      if (scanCount >= maxLiveScans || saved == null) return null;
      scanCount++;
      ble.clearError();
      final fresh = await ble.scanForSavedCamera(
        brand: brand,
        saved: saved,
        timeout: effectiveScanTimeout,
      );
      if (fresh != null) {
        sawLiveAdv = true;
        targetDeviceId = fresh.deviceId;
        targetDeviceName = _resolveConcreteDeviceName(
          fresh.name,
          targetDeviceName ?? saved.bleDeviceName,
        );
        final adv = BleGpsController.parseNikonAdv(fresh);
        if (adv != null &&
            saved.bleClientDeviceId != null &&
            adv.deviceId != saved.bleClientDeviceId) {
          sawClientIdMismatch = true;
          mismatchedAdvClientId = adv.deviceId;
        }
      } else if (_isFatalLocalBluetoothError(ble.lastError)) {
        lastDiagnostic = ble.lastError;
      }
      return fresh;
    }

    Future<bool> sendWakePulseIfDeepSleep(NativeBleDevice? device) async {
      if (device == null || deepSleepPulsesSent >= maxDeepSleepPulses) {
        return false;
      }
      final adv = BleGpsController.parseNikonAdv(device);
      if (adv == null || !adv.requiresDeepSleepWakePulse) {
        return false;
      }
      deepSleepPulsesSent++;
      _setWakeupProgressStep('检测到相机处于关机休眠，正在发送唤醒脉冲…');
      var pulsed = false;
      try {
        pulsed = await ble
            .connectDeepSleepWakePulse(
              device.deviceId,
              serviceUuid: serviceUuid,
            )
            .timeout(effectiveConnectTimeout);
      } catch (e, st) {
        debugPrint(
          'CameraSessionController._wakeupSavedCamera(deepSleepPulse, ${device.deviceId}) failed: $e\n$st',
        );
        await ble.disconnect();
      }
      if (_isConnectCancelled(generation)) return true;
      if (!pulsed && _isFatalLocalBluetoothError(ble.lastError)) {
        lastDiagnostic = ble.lastError;
        return true;
      }
      _setWakeupProgressStep('已触发相机关机唤醒，等待机身蓝牙系统启动…');
      if (_bleDeepSleepWakeDelay > Duration.zero) {
        await _delayCancellable(_bleDeepSleepWakeDelay, generation);
      }
      return true;
    }

    // Phase A: Initial live scan to resolve RPA MAC and inspect 0x0399 deep-sleep bit.
    if (saved != null) {
      _setWakeupProgressStep('正在搜索已配对的尼康相机蓝牙信号…');
      final initialDevice = await runLiveScan();
      if (_isConnectCancelled(generation)) {
        return (
          outcome: null,
          diagnosticNote: null,
          deepSleepPulseSent: false,
          sawLiveAdvertisement: sawLiveAdv,
        );
      }
      if (_isFatalLocalBluetoothError(lastDiagnostic)) {
        return (
          outcome: null,
          diagnosticNote: lastDiagnostic,
          deepSleepPulseSent: false,
          sawLiveAdvertisement: sawLiveAdv,
        );
      }

      if (await sendWakePulseIfDeepSleep(initialDevice)) {
        if (_isConnectCancelled(generation)) {
          return (
            outcome: null,
            diagnosticNote: null,
            deepSleepPulseSent: true,
            sawLiveAdvertisement: sawLiveAdv,
          );
        }
        if (_isFatalLocalBluetoothError(lastDiagnostic)) {
          return (
            outcome: null,
            diagnosticNote: lastDiagnostic,
            deepSleepPulseSent: true,
            sawLiveAdvertisement: sawLiveAdv,
          );
        }
        // Re-scan after wake pulse to capture awake ADV & rotated RPA MAC,
        // then proceed directly to normal connect retries (matching SnapBridge a$1.smali).
        _setWakeupProgressStep('相机正在启动，正在重新捕捉蓝牙信号…');
        await runLiveScan();
        if (_isConnectCancelled(generation)) {
          return (
            outcome: null,
            diagnosticNote: null,
            deepSleepPulseSent: true,
            sawLiveAdvertisement: sawLiveAdv,
          );
        }
      }
    }

    // Phase B: Multi-attempt connect + Blowfish auth + 00002005=[0x01] loop.
    // When Phase A's full live scan heard zero Nikon advertisements, try the
    // cached MAC at most once so users quickly receive the actionable diagnostic
    // (e.g. confirm Z 5「关机时发送」is ON) instead of stalling for 45+ seconds.
    final maxAttempts =
        (sawLiveAdv || deepSleepPulsesSent > 0) ? _nikonWakeupMaxAttempts : 1;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (_isConnectCancelled(generation)) {
        return (
          outcome: null,
          diagnosticNote: null,
          deepSleepPulseSent: deepSleepPulsesSent > 0,
          sawLiveAdvertisement: sawLiveAdv,
        );
      }

      if (attempt > 0) {
        _setWakeupProgressStep(
          deepSleepPulsesSent > 0
              ? '相机正在从关机启动，等待蓝牙服务就绪（第 ${attempt + 1}/$maxAttempts 次）…'
              : '正在重连尼康相机蓝牙（第 ${attempt + 1}/$maxAttempts 次）…',
        );
        // Fast retry on immediate awake drop (attempt 1 without deep-sleep pulse);
        // full retry delay when waiting for EXPEED deep-sleep boot or later attempts.
        final delay = (deepSleepPulsesSent == 0 && attempt == 1)
            ? (_bleWakeupRetryDelay < const Duration(milliseconds: 450)
                ? _bleWakeupRetryDelay
                : const Duration(milliseconds: 450))
            : _bleWakeupRetryDelay;
        if (delay > Duration.zero && !await _delayCancellable(delay, generation)) {
          return (
            outcome: null,
            diagnosticNote: null,
            deepSleepPulseSent: deepSleepPulsesSent > 0,
            sawLiveAdvertisement: sawLiveAdv,
          );
        }

        final shouldRescan = saved != null &&
            scanCount < maxLiveScans &&
            (deepSleepPulsesSent > 0 || attempt >= 2 || !sawLiveAdv);
        if (shouldRescan) {
          final rescanned = await runLiveScan();
          if (_isConnectCancelled(generation)) {
            return (
              outcome: null,
              diagnosticNote: null,
              deepSleepPulseSent: deepSleepPulsesSent > 0,
              sawLiveAdvertisement: sawLiveAdv,
            );
          }
          if (_isFatalLocalBluetoothError(lastDiagnostic)) {
            break;
          }
          if (await sendWakePulseIfDeepSleep(rescanned)) {
            if (_isConnectCancelled(generation)) {
              return (
                outcome: null,
                diagnosticNote: null,
                deepSleepPulseSent: deepSleepPulsesSent > 0,
                sawLiveAdvertisement: sawLiveAdv,
              );
            }
            if (scanCount < maxLiveScans) {
              await runLiveScan();
            }
          }
        }
      }

      var connected = false;
      try {
        connected = await ble
            .connectByDeviceId(
              targetDeviceId,
              deviceName: targetDeviceName,
              serviceUuid: serviceUuid,
            )
            .timeout(effectiveConnectTimeout);
      } catch (e, st) {
        debugPrint(
          'CameraSessionController._wakeupSavedCamera(connect attempt=${attempt + 1}, $targetDeviceId) failed: $e\n$st',
        );
        lastDiagnostic = ble.lastError ?? '蓝牙连接超时';
        await ble.disconnect();
      }
      if (_isConnectCancelled(generation)) {
        return (
          outcome: null,
          diagnosticNote: null,
          deepSleepPulseSent: deepSleepPulsesSent > 0,
          sawLiveAdvertisement: sawLiveAdv,
        );
      }

      if (!connected || !ble.isConnected) {
        if (ble.lastError == null) {
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
        lastDiagnostic = ble.lastError ?? lastDiagnostic;
        if (_isFatalLocalBluetoothError(lastDiagnostic)) {
          break;
        }
        await ble.disconnect();
        continue;
      }

      final outcome = await ble.wakeupCameraWifi(
        brand: brand,
        savedCameras: _savedCameras,
      );
      if (_isConnectCancelled(generation)) {
        return (
          outcome: null,
          diagnosticNote: null,
          deepSleepPulseSent: deepSleepPulsesSent > 0,
          sawLiveAdvertisement: sawLiveAdv,
        );
      }
      lastOutcome = outcome;
      if (outcome.succeeded) {
        return (
          outcome: outcome,
          diagnosticNote: null,
          deepSleepPulseSent: deepSleepPulsesSent > 0,
          sawLiveAdvertisement: sawLiveAdv,
        );
      }

      lastDiagnostic = outcome.diagnosticNote ?? ble.lastError ?? lastDiagnostic;
      if (_isFatalLocalBluetoothError(lastDiagnostic)) {
        await ble.disconnect();
        break;
      }
      // Always release the GATT handle cleanly (even when ble.isConnected is
      // still true after a stale cache / auth error) before the next attempt.
      await ble.disconnect();
    }

    // Phase C: Surface concrete, actionable diagnostic explaining why BLE wakeup failed.
    final String finalDiagnostic;
    if (_isFatalLocalBluetoothError(lastDiagnostic)) {
      finalDiagnostic = lastDiagnostic!;
    } else if (!sawLiveAdv) {
      finalDiagnostic =
          '未搜索到尼康相机蓝牙广播：若相机已关机，请确认机身「连接到智能设备 → 关机时发送」已开启且未开启飞行模式。';
    } else if (sawClientIdMismatch && mismatchedAdvClientId != null) {
      final advHex =
          mismatchedAdvClientId!.toRadixString(16).padLeft(8, '0').toUpperCase();
      finalDiagnostic =
          '相机当前广播的配对设备 ID（$advHex）与本机不一致，请在相机「连接到智能设备 → 选择智能设备」切回本手机，或重新配对。';
    } else if (lastDiagnostic != null && lastDiagnostic!.trim().isNotEmpty) {
      finalDiagnostic = deepSleepPulsesSent > 0
          ? '已发送关机唤醒脉冲，但蓝牙鉴权/唤醒未完成：$lastDiagnostic'
          : lastDiagnostic!;
    } else {
      finalDiagnostic =
          '未能通过蓝牙唤醒尼康相机 Wi-Fi，请确认相机靠近手机且未被 SnapBridge 占线。';
    }

    return (
      outcome: lastOutcome,
      diagnosticNote: finalDiagnostic,
      deepSleepPulseSent: deepSleepPulsesSent > 0,
      sawLiveAdvertisement: sawLiveAdv,
    );
  }

  Future<({bool connected, String? deviceId, String? deviceName})>
      _reconnectSavedBle({
    required CameraBrand brand,
    required BleGpsController ble,
    required SavedCameraProfile saved,
    required String serviceUuid,
    Duration scanTimeout = const Duration(seconds: 4),
    Duration connectTimeout = const Duration(seconds: 12),
    bool allowCachedIdFallback = true,
    int? generation,
  }) async {
    if (ble.isConnected) {
      return (
        connected: true,
        deviceId: ble.connectedDeviceId,
        deviceName: ble.connectedDeviceName,
      );
    }
    final cachedId = saved.bleDeviceId?.trim();
    if (cachedId == null || cachedId.isEmpty) {
      return (connected: false, deviceId: null, deviceName: null);
    }

    final freshDevice = await ble.scanForSavedCamera(
      brand: brand,
      saved: saved,
      timeout: scanTimeout,
    );
    if (generation != null && _isConnectCancelled(generation)) {
      return (connected: false, deviceId: null, deviceName: null);
    }
    if (freshDevice == null && !allowCachedIdFallback) {
      return (connected: false, deviceId: null, deviceName: null);
    }

    final targetDeviceId = freshDevice?.deviceId ?? cachedId;
    final rawFreshName = freshDevice?.name.trim();
    final savedName = saved.bleDeviceName?.trim();
    final targetDeviceName = (rawFreshName != null &&
            rawFreshName.isNotEmpty &&
            !BleGpsController.isGenericCameraLabel(rawFreshName))
        ? rawFreshName
        : ((savedName != null && savedName.isNotEmpty)
            ? savedName
            : rawFreshName);

    try {
      final ok = await ble
          .connectByDeviceId(
            targetDeviceId,
            deviceName: targetDeviceName,
            serviceUuid: serviceUuid,
          )
          .timeout(connectTimeout);
      return (
        connected: ok,
        deviceId: targetDeviceId,
        deviceName: targetDeviceName,
      );
    } catch (e, st) {
      debugPrint(
        'CameraSessionController._reconnectSavedBle($brand, $targetDeviceId) failed: $e\n$st',
      );
      unawaited(ble.disconnect());
      return (
        connected: false,
        deviceId: targetDeviceId,
        deviceName: targetDeviceName,
      );
    }
  }

  Future<void> sleepBackAndDisconnect({
    BleGpsController? ble,
    Duration scanTimeout = const Duration(seconds: 2),
    Duration connectTimeout = const Duration(seconds: 4),
  }) async {
    final brand = activeBrand;
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    var sleepSent = false;

    if (ble != null) {
      if (!ble.isConnected) {
        final saved = _savedCameras.forBrand(brand);
        if (saved != null && saved.hasBleDevice) {
          await _reconnectSavedBle(
            brand: brand,
            ble: ble,
            saved: saved,
            serviceUuid: profile.bleServiceUuid,
            scanTimeout: scanTimeout,
            connectTimeout: connectTimeout,
            allowCachedIdFallback: false,
          );
        }
      }
      if (ble.isConnected) {
        sleepSent = await ble.triggerRemoteSleep(
          brand: brand,
          savedCameras: _savedCameras,
        );
      }
    }

    if (sleepSent) {
      _wakeupStatusMessage = '已发送远程休眠信号：Wi-Fi 射频已断开，相机恢复包内省电待机';
      await disconnect();
      _lastSleepNotice = '已发送远程休眠指令，相机已断开';
    } else {
      _wakeupStatusMessage = 'Wi-Fi 已断开；蓝牙未连接或未确认，相机将按机身设定自动休眠';
      await disconnect();
      _lastSleepNotice = 'Wi-Fi 已断开（蓝牙未连接，相机将自动休眠）';
    }
    _safeNotify();
  }

  Future<void> disconnect() async {
    _allMedia = const [];
    _storages = const [];
    _knownUsbHandles.clear();
    _usbHandlesSeeded = false;
    _thumbCache.clear();
    _thumbInFlight.clear();
    _thumbFailedIds.clear();
    _deferredThumbIds.clear();
    _hasMoreMedia = false;
    _isLoadingMoreMedia = false;
    _largePreviewCache.clear();
    _selectedIds.clear();
    _activeFullSelectedDays.clear();
    _expandingDayKeys.clear();
    _confirmedCompleteDayKeys.clear();
    _dayExpansionFutures.clear();
    _dayExpansionGeneration.clear();
    _isExpandingUntransferred = false;
    _untransferredExpansionFuture = null;
    _isScanningFilteredMedia = false;
    _filterScanGeneration++;
    _inFlightPageLoad = null;
    _daySelectionEpoch++;
    _lastAssignedMillisBySecond.clear();
    _selectedStorageId = null;
    _mediaFilter = defaultMediaFilter;
    _userExplicitlyChoseMediaFilter = false;
    _isPowerOffSession = false;
    _wakeupPhase = WakeupPhase.idle;
    _connectedWifiFrequencyMhz = null;
    _connectedWifiLinkSpeedMbps = null;
    _lastWifiProtocol = null;
    _lastWifiHost = null;
    _lastWifiPort = null;

    final sub = _sessionSub;
    _sessionSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }

    final current = _session;
    _session = null;
    _syncKeepScreenOn();
    // Always unbind camera Wi-Fi unconditionally so a failed protocol
    // handshake after Wi-Fi bind never traps the process on a no-internet AP.
    await _unbindCameraWifiSafely();
    if (current != null) {
      await current.disconnect();
    }
    final activeTempPaths = _tasks
        .where(
          (t) =>
              t.localFilePath != null &&
              (t.status == TransferStatus.queued ||
                  t.status == TransferStatus.downloading),
        )
        .map((t) => t.localFilePath!)
        .toSet();
    unawaited(
      cleanupOrphanShutterDropTempFiles(activePaths: activeTempPaths),
    );
    _safeNotify();
  }

  Future<void> reloadMedia() async {
    final session = _session;
    if (session == null || !session.isConnected) return;
    _daySelectionEpoch++;
    _expandingDayKeys.clear();
    _confirmedCompleteDayKeys.clear();
    _dayExpansionFutures.clear();
    _dayExpansionGeneration.clear();
    _isExpandingUntransferred = false;
    _untransferredExpansionFuture = null;
    _isScanningFilteredMedia = false;
    _filterScanGeneration++;
    _inFlightPageLoad = null;
    _isLoadingMedia = true;
    _thumbFailedIds.clear();
    const maxReloadLimit = _maxDayAutoExpandPages * mediaPageSize * 2;
    final reloadLimit = _selectedIds.isNotEmpty
        ? math.max(mediaPageSize, math.min(_allMedia.length, maxReloadLimit))
        : mediaPageSize;
    notifyListeners();
    try {
      _allMedia = await session.listMedia(
        storageId: _selectedStorageId,
        limit: reloadLimit,
      );
      _hasMoreMedia = _allMedia.length >= reloadLimit;
      _applyZeroJpegFallbackIfNeeded();
      if (_selectedIds.isNotEmpty || _activeFullSelectedDays.isNotEmpty) {
        final loadedIds = _allMedia.map((m) => m.id).toSet();
        _selectedIds.retainWhere(loadedIds.contains);
        for (final item in _allMedia) {
          if (_activeFullSelectedDays.contains(captureDayKeyOf(item)) &&
              _matchesActiveFilter(item)) {
            _selectedIds.add(item.id);
          }
        }
      }
    } catch (e) {
      _statusError = '读取媒体列表失败: $e';
      _hasMoreMedia = false;
    } finally {
      _isLoadingMedia = false;
      notifyListeners();
    }
    if (!_disposed &&
        isConnected &&
        _mediaFilter != MediaFilter.all &&
        _hasMoreMedia &&
        filteredMedia.length < _minFilteredInitialFillCount) {
      unawaited(_scanFilteredMediaPages(_filterScanGeneration));
    }
  }

  Future<void> loadMoreMedia() async {
    await _loadNextPageSerialized(limit: mediaPageSize);
  }

  /// Serializes all forward media page requests (scroll lazy-loading and
  /// `全选当天` full-day expansion) so concurrent callers never request the
  /// same `offset` twice over a single PTP command channel.
  Future<bool> _loadNextPageSerialized({required int limit}) {
    final active = _inFlightPageLoad;
    if (active != null) return active;

    final session = _session;
    if (_isLoadingMedia ||
        !_hasMoreMedia ||
        session == null ||
        !session.isConnected) {
      return Future<bool>.value(false);
    }

    late final Future<bool> op;
    op = () async {
      _isLoadingMoreMedia = true;
      _safeNotify();
      try {
        final nextPage = await session.listMedia(
          storageId: _selectedStorageId,
          offset: _allMedia.length,
          limit: limit,
        );
        if (_disposed || _session != session || !session.isConnected) {
          return false;
        }
        final seenIds = _allMedia.map((m) => m.id).toSet();
        final newlyAdded = <CameraMediaItem>[];
        for (final item in nextPage) {
          if (seenIds.add(item.id)) {
            newlyAdded.add(item);
          }
        }
        if (newlyAdded.isNotEmpty) {
          _allMedia = <CameraMediaItem>[..._allMedia, ...newlyAdded];
          if (_activeFullSelectedDays.isNotEmpty) {
            for (final item in newlyAdded) {
              if (_activeFullSelectedDays.contains(captureDayKeyOf(item)) &&
                  _matchesActiveFilter(item)) {
                _selectedIds.add(item.id);
              }
            }
          }
        }
        _hasMoreMedia = nextPage.length >= limit;
        return newlyAdded.isNotEmpty;
      } catch (_) {
        // Keep already-loaded media visible; avoid noisy transient error banners.
        return false;
      } finally {
        if (identical(_inFlightPageLoad, op)) {
          _inFlightPageLoad = null;
        }
        _isLoadingMoreMedia = false;
        _safeNotify();
      }
    }();
    _inFlightPageLoad = op;
    return op;
  }

  void setStorageFilter(String? storageId) {
    if (_selectedStorageId == storageId) return;
    _selectedStorageId = storageId;
    _daySelectionEpoch++;
    _activeFullSelectedDays.clear();
    _expandingDayKeys.clear();
    _confirmedCompleteDayKeys.clear();
    _dayExpansionFutures.clear();
    _dayExpansionGeneration.clear();
    _isExpandingUntransferred = false;
    _untransferredExpansionFuture = null;
    _isScanningFilteredMedia = false;
    _filterScanGeneration++;
    notifyListeners();
    final session = _session;
    if (session != null && session.isConnected && _storages.length > 1) {
      unawaited(reloadMedia());
    }
  }

  bool _applyZeroJpegFallbackIfNeeded() {
    if (_userExplicitlyChoseMediaFilter ||
        _mediaFilter != MediaFilter.jpeg ||
        _hasMoreMedia ||
        _allMedia.isEmpty) {
      return false;
    }
    final hasAnyJpeg = _allMedia.any(
      (m) =>
          (_selectedStorageId == null || m.storageId == _selectedStorageId) &&
          m.mediaKind == MediaKind.jpeg,
    );
    if (hasAnyJpeg) return false;
    final scoped = _selectedStorageId == null
        ? _allMedia
        : _allMedia
            .where((m) => m.storageId == _selectedStorageId)
            .toList(growable: false);
    if (scoped.isEmpty) return false;
    _mediaFilter = scoped.every((m) => m.mediaKind == MediaKind.raw)
        ? MediaFilter.raw
        : MediaFilter.all;
    return true;
  }

  void setMediaFilter(MediaFilter filter) {
    _userExplicitlyChoseMediaFilter = true;
    if (_mediaFilter == filter) return;
    _mediaFilter = filter;
    _daySelectionEpoch++;
    _activeFullSelectedDays.clear();
    _expandingDayKeys.clear();
    _dayExpansionFutures.clear();
    _dayExpansionGeneration.clear();
    _isExpandingUntransferred = false;
    _untransferredExpansionFuture = null;
    _isScanningFilteredMedia = false;
    final scanGen = ++_filterScanGeneration;
    notifyListeners();
    if (filter != MediaFilter.all &&
        isConnected &&
        !_isLoadingMedia &&
        _hasMoreMedia &&
        filteredMedia.length < _minFilteredInitialFillCount) {
      unawaited(_scanFilteredMediaPages(scanGen));
    }
  }

  /// Automatically scans forward through lazy-loaded pages when a non-`all`
  /// filter yields fewer than one screen of results, preventing false empty
  /// dead-ends when matching JPEG/RAW/video/picked/untransferred shots sit past
  /// the first 36 items.
  Future<void> _scanFilteredMediaPages(int generation) async {
    if (_disposed ||
        generation != _filterScanGeneration ||
        _mediaFilter == MediaFilter.all ||
        !isConnected ||
        !_hasMoreMedia ||
        filteredMedia.length >= _minFilteredInitialFillCount) {
      return;
    }
    _isScanningFilteredMedia = true;
    _safeNotify();
    try {
      var pagesFetched = 0;
      while (!_disposed &&
          generation == _filterScanGeneration &&
          isConnected &&
          _hasMoreMedia &&
          _mediaFilter != MediaFilter.all &&
          filteredMedia.length < _minFilteredInitialFillCount &&
          pagesFetched < _maxDayAutoExpandPages) {
        final beforeLen = _allMedia.length;
        final loaded = await _loadNextPageSerialized(limit: mediaPageSize);
        pagesFetched++;
        if (!loaded || _allMedia.length <= beforeLen) {
          break;
        }
      }
    } finally {
      if (generation == _filterScanGeneration) {
        _applyZeroJpegFallbackIfNeeded();
        _isScanningFilteredMedia = false;
        _safeNotify();
      }
    }
  }

  void toggleSelection(String id) {
    if (_selectedIds.contains(id)) {
      _selectedIds.remove(id);
      for (final item in _allMedia) {
        if (item.id == id) {
          _activeFullSelectedDays.remove(captureDayKeyOf(item));
          break;
        }
      }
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

  Future<void> selectAllUntransferred() async {
    var consecutiveTransferred = 0;
    for (final item in _allMedia) {
      if (_selectedStorageId != null && item.storageId != _selectedStorageId) {
        continue;
      }
      if (isUntransferredForCurrentMode(item)) {
        consecutiveTransferred = 0;
        if (_matchesActiveFilter(item)) {
          _selectedIds.add(item.id);
        }
      } else {
        consecutiveTransferred++;
        if (consecutiveTransferred >= _untransferredStopTailCount) {
          break;
        }
      }
    }

    if (!_hasMoreMedia ||
        !isConnected ||
        consecutiveTransferred >= _untransferredStopTailCount) {
      _safeNotify();
      return;
    }

    final existing = _untransferredExpansionFuture;
    if (existing != null) {
      await existing;
      return;
    }

    _isExpandingUntransferred = true;
    final epoch = _daySelectionEpoch;
    _safeNotify();

    late final Future<void> op;
    op = () async {
      try {
        var pagesFetched = 0;
        while (!_disposed &&
            isConnected &&
            _daySelectionEpoch == epoch &&
            _hasMoreMedia &&
            consecutiveTransferred < _untransferredStopTailCount &&
            pagesFetched < _maxDayAutoExpandPages) {
          final beforeLen = _allMedia.length;
          final loaded = await _loadNextPageSerialized(
            limit: mediaPageSize * 2,
          );
          pagesFetched++;
          if (_disposed || _daySelectionEpoch != epoch) break;
          if (!loaded || _allMedia.length <= beforeLen) {
            break;
          }
          for (var i = beforeLen; i < _allMedia.length; i++) {
            final item = _allMedia[i];
            if (_selectedStorageId != null &&
                item.storageId != _selectedStorageId) {
              continue;
            }
            if (isUntransferredForCurrentMode(item)) {
              consecutiveTransferred = 0;
              if (_matchesActiveFilter(item)) {
                _selectedIds.add(item.id);
              }
            } else {
              consecutiveTransferred++;
              if (consecutiveTransferred >= _untransferredStopTailCount) {
                break;
              }
            }
          }
          _safeNotify();
        }
      } finally {
        if (identical(_untransferredExpansionFuture, op)) {
          _isExpandingUntransferred = false;
          _untransferredExpansionFuture = null;
        }
        _safeNotify();
      }
    }();
    _untransferredExpansionFuture = op;
    await op;
  }

  /// Toggles selection for an entire capture day ([dayKey], e.g. `2026-12-12`),
  /// automatically expanding lazy-loaded camera pages until all photos of that
  /// day are loaded and selected (and keeping [dayKey] armed so any out-of-order
  /// straggler loaded later is also selected).
  Future<void> toggleDaySelection(String dayKey) async {
    final matchingLoaded = filteredMedia
        .where((m) => captureDayKeyOf(m) == dayKey)
        .toList(growable: false);
    final fullyLoaded = isDayFullyLoaded(dayKey);
    final allLoadedSelected = matchingLoaded.isNotEmpty &&
        matchingLoaded.every((m) => _selectedIds.contains(m.id));

    if (_expandingDayKeys.contains(dayKey) ||
        (fullyLoaded && allLoadedSelected)) {
      _activeFullSelectedDays.remove(dayKey);
      _expandingDayKeys.remove(dayKey);
      _dayExpansionFutures.remove(dayKey);
      _dayExpansionGeneration[dayKey] =
          (_dayExpansionGeneration[dayKey] ?? 0) + 1;
      for (final item in _allMedia) {
        if (captureDayKeyOf(item) == dayKey) {
          _selectedIds.remove(item.id);
        }
      }
      _safeNotify();
      return;
    }

    _activeFullSelectedDays.add(dayKey);
    for (final item in matchingLoaded) {
      _selectedIds.add(item.id);
    }
    if (fullyLoaded) {
      _safeNotify();
      return;
    }

    final existingOp = _dayExpansionFutures[dayKey];
    if (existingOp != null) {
      await existingOp;
      return;
    }

    final dayGen = (_dayExpansionGeneration[dayKey] ?? 0) + 1;
    _dayExpansionGeneration[dayKey] = dayGen;
    _expandingDayKeys.add(dayKey);
    final epoch = _daySelectionEpoch;
    _safeNotify();

    late final Future<void> op;
    op = () async {
      try {
        var pagesFetched = 0;
        while (!_disposed &&
            isConnected &&
            _daySelectionEpoch == epoch &&
            _dayExpansionGeneration[dayKey] == dayGen &&
            _activeFullSelectedDays.contains(dayKey) &&
            !isDayFullyLoaded(dayKey) &&
            pagesFetched < _maxDayAutoExpandPages) {
          final beforeLen = _allMedia.length;
          final loaded = await _loadNextPageSerialized(
            limit: mediaPageSize * 2,
          );
          pagesFetched++;
          if (!loaded || _allMedia.length == beforeLen) {
            break;
          }
        }
        if (!_disposed &&
            _daySelectionEpoch == epoch &&
            _dayExpansionGeneration[dayKey] == dayGen &&
            (!_hasMoreMedia || _hasLoadedPastDayBoundary(dayKey))) {
          _confirmedCompleteDayKeys.add(dayKey);
        }
      } finally {
        if (identical(_dayExpansionFutures[dayKey], op)) {
          _expandingDayKeys.remove(dayKey);
          _dayExpansionFutures.remove(dayKey);
        }
        _safeNotify();
      }
    }();
    _dayExpansionFutures[dayKey] = op;
    await op;
  }

  /// Toggles selection for a group of item IDs: if every ID in [ids] is already
  /// selected, deselects all of them; otherwise selects all of them.
  void toggleSelectionGroup(Iterable<String> ids) {
    final list = ids.toList(growable: false);
    if (list.isEmpty) return;
    final allSelected = list.every(_selectedIds.contains);
    if (allSelected) {
      _selectedIds.removeAll(list);
      final removedSet = list.toSet();
      for (final item in _allMedia) {
        if (removedSet.contains(item.id)) {
          _activeFullSelectedDays.remove(captureDayKeyOf(item));
        }
      }
    } else {
      _selectedIds.addAll(list);
    }
    notifyListeners();
  }

  /// Atomically replaces the active selection set (used by drag-to-select).
  void replaceSelection(Set<String> ids) {
    if (_selectedIds.length == ids.length && _selectedIds.containsAll(ids)) {
      return;
    }
    _selectedIds
      ..clear()
      ..addAll(ids);
    if (_activeFullSelectedDays.isNotEmpty) {
      for (final item in filteredMedia) {
        final k = captureDayKeyOf(item);
        if (_activeFullSelectedDays.contains(k) && !ids.contains(item.id)) {
          _activeFullSelectedDays.remove(k);
        }
      }
    }
    notifyListeners();
  }

  void clearSelection() {
    _daySelectionEpoch++;
    _activeFullSelectedDays.clear();
    _expandingDayKeys.clear();
    _dayExpansionFutures.clear();
    _dayExpansionGeneration.clear();
    _isExpandingUntransferred = false;
    _untransferredExpansionFuture = null;
    _selectedIds.clear();
    notifyListeners();
  }

  Uint8List? cachedThumbnail(String id) => _thumbCache[id];

  Future<Uint8List?> ensureThumbnail(String id) {
    final existing = _thumbCache[id];
    if (existing != null) return Future.value(existing);
    if (_thumbInFlight.contains(id) || _thumbFailedIds.contains(id)) {
      return Future.value(null);
    }
    final session = _session;
    if (session == null || !session.isConnected) return Future.value(null);

    // Yield the single PTP/IP command socket to active full-file transfers so
    // background gallery thumbnails never steal bandwidth during imports.
    if (_processingQueue) {
      _deferredThumbIds.add(id);
      return Future.value(null);
    }

    _thumbInFlight.add(id);
    final completer = Completer<Uint8List?>();
    _thumbQueue = _thumbQueue.catchError((_) {}).then((_) async {
      Uint8List? result;
      try {
        if (!_disposed &&
            _session == session &&
            session.isConnected &&
            !_thumbCache.containsKey(id)) {
          if (_processingQueue) {
            _deferredThumbIds.add(id);
            result = null;
          } else {
            final data = await session.getThumbnail(id);
            if (data != null && data.isNotEmpty) {
              _thumbCache[id] = data;
              result = data;
              _safeNotify();
            } else {
              _thumbFailedIds.add(id);
            }
          }
        } else {
          result = _thumbCache[id];
        }
      } catch (_) {
        _thumbFailedIds.add(id);
        result = null;
      } finally {
        _thumbInFlight.remove(id);
      }
      if (!completer.isCompleted) {
        completer.complete(result);
      }
      if (_thumbnailPacing > Duration.zero &&
          !_disposed &&
          !_processingQueue &&
          _session == session &&
          session.isConnected) {
        await Future<void>.delayed(_thumbnailPacing);
      }
    });
    return completer.future;
  }

  void _resumeDeferredThumbnails() {
    if (_deferredThumbIds.isEmpty || _disposed || _processingQueue) return;
    final pending = _deferredThumbIds.toList(growable: false);
    _deferredThumbIds.clear();
    for (final id in pending) {
      unawaited(ensureThumbnail(id));
    }
  }

  Future<InstantPreviewData?> fetchInstantPreview(CameraMediaItem item) async {
    final cached = _largePreviewCache[item.id];
    if (cached != null) return cached;
    final session = _session;
    if (session == null) return null;

    try {
      final isVideo = item.mediaKind == MediaKind.video;
      // Skip Nikon 0x90C4 large thumb and 128 KB EXIF header probe for video
      // handles — cameras reject or stall on still-only preview opcodes.
      final raw = isVideo
          ? await session.getThumbnail(item.id)
          : (await session.getLargePreview(item.id) ??
              await session.getThumbnail(item.id));
      if (raw == null || raw.isEmpty) return null;
      final extracted = RawPreviewExtractor.extract(
        raw,
        filename: item.filename,
      );
      var exif = ExifParser.merge(extracted?.exif, item.exif);
      if (!isVideo &&
          (exif == null || !exif.hasExposureInfo) &&
          session is CameraExifHeaderProvider) {
        try {
          final headerExif = await (session as CameraExifHeaderProvider)
              .fetchExifHeader(item.id);
          exif = ExifParser.merge(exif, headerExif);
        } catch (_) {}
      }
      final data = InstantPreviewData(
        jpegBytes: extracted?.jpegBytes ?? raw,
        sourceLabel: item.isRaw
            ? '${item.formatTag} 内嵌高清预览'
            : (extracted?.sourceLabel ?? item.formatTag),
        exif: exif,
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

  Future<({Uint8List bytes, CameraExifInfo? exif})>
      _resolveHighResGradedSourceBytes(
    CameraMediaItem item,
    InstantPreviewData preview, {
    required int targetMaxEdge,
  }) async {
    final previewBytes = preview.jpegBytes;
    final previewDims = RawPreviewExtractor.readJpegDimensions(previewBytes);
    final previewLongEdge = previewDims == null
        ? 0
        : math.max(previewDims.width, previewDims.height);
    final needsHigherRes = previewLongEdge < targetMaxEdge;

    if (!item.isRaw &&
        isConnected &&
        connectionKind != CameraConnectionKind.simulator &&
        needsHigherRes &&
        item.sizeBytes > previewBytes.length &&
        item.sizeBytes <= 45 * 1024 * 1024) {
      try {
        final fullBytes = await readOriginalMediaBytes(item);
        if (fullBytes != null && fullBytes.isNotEmpty) {
          final fullDims = RawPreviewExtractor.readJpegDimensions(fullBytes);
          final fullLongEdge = fullDims == null
              ? 0
              : math.max(fullDims.width, fullDims.height);
          if (fullLongEdge > previewLongEdge ||
              (fullLongEdge == 0 && fullBytes.length > previewBytes.length)) {
            return (
              bytes: fullBytes,
              exif: ExifParser.merge(
                ExifParser.parse(fullBytes),
                ExifParser.merge(preview.exif, item.exif),
              ),
            );
          }
        }
      } on Object catch (e) {
        debugPrint(
          'ShutterDrop high-res source fetch failed for ${item.filename}: $e',
        );
        if (previewLongEdge > 0 && previewLongEdge < 640) {
          throw StateError(
            '无法从相机拉取原图高清数据（当前仅有 ${previewDims!.width}×${previewDims.height} 缩略图）：$e',
          );
        }
      }
    } else if (!item.isRaw &&
        !isConnected &&
        connectionKind != CameraConnectionKind.simulator &&
        previewLongEdge > 0 &&
        previewLongEdge < 640 &&
        item.sizeBytes > previewBytes.length) {
      throw StateError(
        '相机已断开，无法下载原图进行高清导出（当前仅有 ${previewDims!.width}×${previewDims.height} 缩略图）',
      );
    }

    return (
      bytes: previewBytes,
      exif: ExifParser.merge(preview.exif, item.exif),
    );
  }

  Future<String> sharePreviewWithWatermark({
    required CameraMediaItem item,
    required WatermarkStyle style,
    ColorFilterPreset? filterPreset,
    double filterIntensity = 1.0,
    bool crossBrandMatch = true,
    PhotographerCard? photographerCard,
  }) async {
    _isSharing = true;
    _lastShareFeedback = null;
    notifyListeners();
    try {
      if (item.mediaKind == MediaKind.video) {
        throw StateError('视频暂不支持套色成片导出，请使用「存原片」导入原视频');
      }
      final preview = await fetchInstantPreview(item);
      if (preview == null) {
        throw StateError('无法提取可分享的预览图像');
      }
      final resolved = await _resolveHighResGradedSourceBytes(
        item,
        preview,
        targetMaxEdge: 4096,
      );
      final exif = resolved.exif;
      final rendered = await ExifWatermarkRenderer.renderCompositePng(
        sourceImageBytes: resolved.bytes,
        style: style,
        brand: activeBrand,
        filename: item.filename,
        exif: exif,
        filterPreset: filterPreset,
        filterIntensity: filterIntensity,
        crossBrandMatch: crossBrandMatch,
        photographerCard: photographerCard,
        maxEdge: 4096,
      );
      final hasFilter = filterPreset != null &&
          !filterPreset.isIdentity &&
          filterIntensity > 0.001;
      final hasFrame = style != WatermarkStyle.none;
      final isPlainJpg = !hasFrame && !hasFilter;
      var outBytes = rendered;
      var outputIsJpeg = isPlainJpg;
      if (!isPlainJpg && !kIsWeb) {
        final encoded = await _native.encodeJpeg(
          bytes: rendered,
          maxEdge: hasFrame ? 4600 : 4096,
          quality: 92,
          skipReencodeMaxBytes: 0,
        );
        if (encoded != null && encoded.isNotEmpty) {
          outBytes = encoded;
          outputIsJpeg = true;
        }
      }
      final baseName = item.filename.contains('.')
          ? item.filename.substring(0, item.filename.lastIndexOf('.'))
          : item.filename;
      final suffix = hasFilter ? '${filterPreset.id}_${style.name}' : style.name;
      final outName = isPlainJpg
          ? '${baseName}_share.jpg'
          : (outputIsJpeg ? '${baseName}_$suffix.jpg' : '${baseName}_$suffix.png');
      final feedback = await saveAndShareMediaBytes(
        bytes: outBytes,
        filename: outName,
        mimeType: outputIsJpeg ? 'image/jpeg' : 'image/png',
        shareText: 'Shot on ${exif?.model ?? cameraModel} · ShutterDrop',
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
    PhotographerCard? photographerCard,
  }) async {
    _isSharing = true;
    notifyListeners();
    try {
      if (item.mediaKind == MediaKind.video) {
        throw StateError('视频暂不支持套色成片导出，请使用「存原片」导入原视频');
      }
      final preview = await fetchInstantPreview(item);
      if (preview == null) {
        throw StateError('无法提取可导出的图像预览');
      }
      final resolved = await _resolveHighResGradedSourceBytes(
        item,
        preview,
        targetMaxEdge: 4096,
      );
      final exif = resolved.exif;
      final rendered = await ExifWatermarkRenderer.renderCompositePng(
        sourceImageBytes: resolved.bytes,
        style: style,
        brand: activeBrand,
        filename: item.filename,
        exif: exif,
        filterPreset: filterPreset,
        filterIntensity: filterIntensity,
        crossBrandMatch: crossBrandMatch,
        photographerCard: photographerCard,
        maxEdge: 4096,
      );
      final hasFilter = filterPreset != null &&
          !filterPreset.isIdentity &&
          filterIntensity > 0.001;
      final hasFrame = style != WatermarkStyle.none;
      final isPlainJpg = !hasFrame && !hasFilter;
      var outBytes = rendered;
      var outputIsJpeg = isPlainJpg;
      if (!isPlainJpg && !kIsWeb) {
        final encoded = await _native.encodeJpeg(
          bytes: rendered,
          maxEdge: hasFrame ? 4600 : 4096,
          quality: 92,
          skipReencodeMaxBytes: 0,
        );
        if (encoded != null && encoded.isNotEmpty) {
          outBytes = encoded;
          outputIsJpeg = true;
        }
      }
      final baseName = item.filename.contains('.')
          ? item.filename.substring(0, item.filename.lastIndexOf('.'))
          : item.filename;
      final outName = isPlainJpg
          ? '${baseName}_export.jpg'
          : (outputIsJpeg ? '${baseName}_graded.jpg' : '${baseName}_graded.png');
      final captureDate = item.captureDate ?? exif?.dateTaken;
      final capturedAtMillis = captureDate?.millisecondsSinceEpoch;
      final target = await openDiskStreamTarget(outName);
      if (target != null) {
        try {
          await target.addChunk(outBytes);
          await target.finish();
          if (outputIsJpeg) {
            await stampJpegExifMetadata(
              filePath: target.path,
              dateTimeOriginal: captureDate != null
                  ? _formatExifDateTime(captureDate)
                  : null,
              make: exif?.make ?? activeBrand.englishName,
              model: exif?.model ?? cameraModel,
              lensModel: exif?.lensModel,
              focalLength: exif?.focalLength,
              aperture: exif?.aperture,
              shutterSpeed: exif?.shutterSpeed,
              iso: exif?.iso,
            );
          }
          final savedLocation = await publishFileToGallery(
            filePath: target.path,
            filename: outName,
            mimeType: outputIsJpeg ? 'image/jpeg' : 'image/png',
            capturedAtMillis: capturedAtMillis,
            deleteSourceOnSuccess: true,
          );
          _lastShareFeedback = '已存入 $savedLocation ($outName)';
          return _lastShareFeedback!;
        } catch (_) {
          await target.abort();
          rethrow;
        }
      }
      final kb = (outBytes.length / 1024).toStringAsFixed(0);
      _lastShareFeedback = '成片已存入相册 ($kb KB · $outName)';
      return _lastShareFeedback!;
    } finally {
      _isSharing = false;
      notifyListeners();
    }
  }

  /// Serially (`concurrency = 1`) renders a batch of still photos with a shared
  /// film recipe + EXIF frame (+ optional photographer credit), encodes to JPEG,
  /// stamps APP1 EXIF `DateTimeOriginal`, and publishes to Gallery in
  /// chronological order. Videos are skipped cleanly and reported in the result.
  Future<BatchGradedExportResult> exportBatchGradedToGallery({
    required List<CameraMediaItem> items,
    required WatermarkStyle style,
    ColorFilterPreset? filterPreset,
    double filterIntensity = 1.0,
    bool crossBrandMatch = true,
    PhotographerCard? photographerCard,
    BatchExportQuality quality = BatchExportQuality.fast2k,
    CancelToken? cancelToken,
    void Function(int completed, int total, String currentFilename)? onProgress,
  }) async {
    final stills = sortItemsForChronologicalImport(
      items.where((m) => m.mediaKind != MediaKind.video).toList(growable: false),
      galleryOrder: _allMedia,
    );
    final skippedVideos = items.length - stills.length;
    if (stills.isEmpty) {
      return BatchGradedExportResult(
        exportedCount: 0,
        skippedVideoCount: skippedVideos,
        failedCount: 0,
        cancelled: false,
      );
    }

    _isSharing = true;
    notifyListeners();
    var exported = 0;
    var failed = 0;
    var cancelled = false;
    final maxEdge = quality == BatchExportQuality.hd4k ? 4096 : 2048;

    try {
      for (var i = 0; i < stills.length; i++) {
        if (cancelToken?.isCancelled == true || _disposed) {
          cancelled = true;
          break;
        }
        final item = stills[i];
        onProgress?.call(i, stills.length, item.filename);
        try {
          Uint8List? sourceBytes;
          CameraExifInfo? exif = item.exif;

          // Honest 4K: for JPEG items fetch original bytes; for RAW items use
          // embedded high-res preview so 2.4 GHz Wi-Fi stays fast & responsive.
          final session = _session;
          if (quality == BatchExportQuality.hd4k &&
              item.mediaKind == MediaKind.jpeg &&
              session != null &&
              session.isConnected) {
            final builder = BytesBuilder(copy: false);
            await session.downloadMedia(
              item.id,
              cancelToken: cancelToken,
              onChunk: (chunk) => builder.add(chunk),
            );
            final rawJpeg = builder.takeBytes();
            if (rawJpeg.isNotEmpty) {
              sourceBytes = rawJpeg;
              exif = ExifParser.merge(ExifParser.parse(rawJpeg), exif);
            }
          }

          if (sourceBytes == null) {
            final preview = await fetchInstantPreview(item);
            if (preview == null || preview.jpegBytes.isEmpty) {
              failed++;
              continue;
            }
            sourceBytes = preview.jpegBytes;
            exif = ExifParser.merge(preview.exif, exif);
          }

          if (cancelToken?.isCancelled == true || _disposed) {
            cancelled = true;
            break;
          }

          final rendered = await ExifWatermarkRenderer.renderCompositePng(
            sourceImageBytes: sourceBytes,
            style: style,
            brand: activeBrand,
            filename: item.filename,
            exif: exif,
            filterPreset: filterPreset,
            filterIntensity: filterIntensity,
            crossBrandMatch: crossBrandMatch,
            photographerCard: photographerCard,
            maxEdge: maxEdge,
          );
          final hasFilter = filterPreset != null &&
              !filterPreset.isIdentity &&
              filterIntensity > 0.001;
          final hasFrame = style != WatermarkStyle.none;
          final isPlainJpg = !hasFrame && !hasFilter;
          final encodeMaxEdge = hasFrame
              ? (quality == BatchExportQuality.hd4k ? 4600 : 2400)
              : maxEdge;
          var outBytes = rendered;
          var outputIsJpeg = isPlainJpg;
          if (!kIsWeb) {
            final encoded = await _native.encodeJpeg(
              bytes: rendered,
              maxEdge: encodeMaxEdge,
              quality: 92,
              skipReencodeMaxBytes: 0,
              stripGps: false,
              preserveSafeExif: true,
            );
            if (encoded != null && encoded.isNotEmpty) {
              outBytes = encoded;
              outputIsJpeg = true;
            }
          }

          final baseName = item.filename.contains('.')
              ? item.filename.substring(0, item.filename.lastIndexOf('.'))
              : item.filename;
          final qualityTag =
              quality == BatchExportQuality.hd4k ? '4K' : '2K';
          final suffix = hasFilter
              ? '${filterPreset.id}_${style.name}'
              : (style == WatermarkStyle.none ? qualityTag : style.name);
          final outName = outputIsJpeg
              ? '${baseName}_$suffix.jpg'
              : '${baseName}_$suffix.png';
          final captureDate = item.captureDate ?? exif?.dateTaken;
          final capturedAtMillis = captureDate?.millisecondsSinceEpoch;
          final target = await openDiskStreamTarget(
            'batch_${item.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}_$outName',
          );
          if (target != null) {
            try {
              await target.addChunk(outBytes);
              await target.finish();
              if (outputIsJpeg) {
                await stampJpegExifMetadata(
                  filePath: target.path,
                  dateTimeOriginal: captureDate != null
                      ? _formatExifDateTime(captureDate)
                      : null,
                  make: exif?.make ?? activeBrand.englishName,
                  model: exif?.model ?? cameraModel,
                  lensModel: exif?.lensModel,
                  focalLength: exif?.focalLength,
                  aperture: exif?.aperture,
                  shutterSpeed: exif?.shutterSpeed,
                  iso: exif?.iso,
                );
              }
              await publishFileToGallery(
                filePath: target.path,
                filename: outName,
                mimeType: outputIsJpeg ? 'image/jpeg' : 'image/png',
                capturedAtMillis: capturedAtMillis,
                deleteSourceOnSuccess: true,
              );
            } catch (_) {
              await target.abort();
              rethrow;
            }
          }
          exported++;
        } catch (e) {
          if (cancelToken?.isCancelled == true) {
            cancelled = true;
            break;
          }
          failed++;
          debugPrint('exportBatchGradedToGallery(${item.filename}) failed: $e');
        }
      }
      onProgress?.call(exported + failed, stills.length, '');
      return BatchGradedExportResult(
        exportedCount: exported,
        skippedVideoCount: skippedVideos,
        failedCount: failed,
        cancelled: cancelled,
      );
    } finally {
      _isSharing = false;
      notifyListeners();
    }
  }

  Future<String> shareCompletedTask(
    TransferTaskItem task, {
    bool preferOriginalRaw = false,
  }) async {
    if (task.localFilePath != null &&
        (!task.item.isRaw || preferOriginalRaw)) {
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
      if (preferOriginalRaw) {
        _lastShareFeedback = '已保存到本地：${task.item.filename}';
        notifyListeners();
        return _lastShareFeedback!;
      }
    }
    if (preferOriginalRaw) {
      final savedWhere = (task.savedLocation != null &&
              task.savedLocation!.trim().isNotEmpty)
          ? task.savedLocation!.trim()
          : 'Download/ShutterDrop';
      throw StateError(
        '原格式 ${task.item.formatTag} 已存入「$savedWhere」，本地临时缓存已释放，请在系统相册或文件管理中直接分享原文件',
      );
    }
    if (task.item.mediaKind == MediaKind.video) {
      final savedWhere = (task.savedLocation != null &&
              task.savedLocation!.trim().isNotEmpty)
          ? task.savedLocation!.trim()
          : 'Movies/ShutterDrop';
      throw StateError('原视频已存入「$savedWhere」，请在系统相册中直接分享');
    }
    return sharePreviewWithWatermark(
      item: task.item,
      style: WatermarkStyle.none,
    );
  }

  void enqueueSelected({ImportQualityMode? mode}) {
    final items = _allMedia
        .where((m) => _selectedIds.contains(m.id))
        .toList(growable: false);
    _daySelectionEpoch++;
    _activeFullSelectedDays.clear();
    _expandingDayKeys.clear();
    _dayExpansionFutures.clear();
    _dayExpansionGeneration.clear();
    _isExpandingUntransferred = false;
    _untransferredExpansionFuture = null;
    _selectedIds.clear();
    enqueueItems(items, mode: mode ?? _importQualityMode);
  }

  /// Re-sorts all remaining `queued` tasks in oldest-first chronological order
  /// (so mid-batch additions still import oldest-first) and assigns `+1 ms`
  /// tie-breakers ONLY within the same original 1-second bucket (capped at
  /// `+999 ms` within that second) so retrying or appending older photos never
  /// clamps their capture timestamp forward into a newer second or date.
  void _reorderQueuedTasksChronologically() {
    final queued = _tasks
        .where((t) => t.status == TransferStatus.queued)
        .toList(growable: false);
    if (queued.isEmpty) return;

    final sortedItems = sortItemsForChronologicalImport(
      queued.map((t) => t.item).toList(growable: false),
      galleryOrder: _allMedia,
    );
    final taskById = <String, TransferTaskItem>{
      for (final t in queued) t.item.id: t,
    };
    final orderedTasks = <TransferTaskItem>[
      for (final item in sortedItems)
        if (taskById.containsKey(item.id)) taskById[item.id]!,
    ];

    final bucketMaxMs = Map<int, int>.of(_lastAssignedMillisBySecond);
    for (final task in orderedTasks) {
      final rawMs = _captureDateOf(task.item)?.millisecondsSinceEpoch;
      if (rawMs != null && rawMs > 0) {
        final sec = rawMs ~/ 1000;
        final secCeiling = sec * 1000 + 999;
        final prevInSec = bucketMaxMs[sec];
        var assignedMs = rawMs;
        if (prevInSec != null && assignedMs <= prevInSec) {
          assignedMs = math.min(prevInSec + 1, secCeiling);
        }
        bucketMaxMs[sec] = assignedMs;
        task.effectiveCapturedAtMillis = assignedMs;
      } else {
        task.effectiveCapturedAtMillis = null;
      }
    }

    for (final t in orderedTasks) {
      _tasks.remove(t);
    }
    // Insert oldest -> newest at index 0 so `_drainQueue`'s `.lastOrNull`
    // always pops the oldest queued task first.
    for (final t in orderedTasks) {
      _tasks.insert(0, t);
    }

    final queuedSet = orderedTasks.toSet();
    final batchNonQueued = _batchTasks
        .where((t) => !queuedSet.contains(t))
        .toList(growable: false);
    _batchTasks
      ..clear()
      ..addAll(batchNonQueued)
      ..addAll(orderedTasks);
  }

  void enqueueItems(
    List<CameraMediaItem> items, {
    ImportQualityMode mode = ImportQualityMode.original,
  }) {
    if (items.isEmpty) return;
    final orderedItems = sortItemsForChronologicalImport(
      items,
      galleryOrder: _allMedia,
    );
    final startingFreshBatch = activeTransferCount == 0;
    if (startingFreshBatch) {
      _batchTasks.clear();
      _batchId++;
      _batchStartedAt = DateTime.now();
      _batchEndedAt = null;
      _lastAssignedMillisBySecond.clear();
    }
    for (final item in orderedItems) {
      final alreadyQueued = _tasks.any(
        (t) =>
            t.item.id == item.id &&
            (t.status == TransferStatus.queued ||
                t.status == TransferStatus.downloading),
      );
      if (!alreadyQueued) {
        final task = TransferTaskItem(item: item, importMode: mode);
        _tasks.insert(0, task);
        _batchTasks.add(task);
      }
    }
    _reorderQueuedTasksChronologically();
    notifyListeners();
    if (!_processingQueue) {
      unawaited(_drainQueue());
    }
  }

  Future<void> _drainQueue() async {
    _processingQueue = true;
    _syncKeepScreenOn();
    try {
      do {
        while (true) {
          final next = _tasks
              .where((t) => t.status == TransferStatus.queued)
              .toList()
              .lastOrNull;
          if (next == null) break;
          // True sliding window (cap 2): wait only for the earliest in-flight
          // publish (2 -> 1) instead of draining to 0 so Wi-Fi stays saturated.
          while (_inFlightPublishes.length >= 2) {
            await _inFlightPublishes.first;
          }
          await _executeTask(next);
        }
        // Wait for all pipelined background gallery publishes to commit cleanly,
        // then re-check in case new/retried items arrived during the final flush.
        await _publishChain;
      } while (!_disposed &&
          _tasks.any((t) => t.status == TransferStatus.queued));
    } finally {
      _activeDownloadTask = null;
      _processingQueue = false;
      _currentSpeedBytesPerSec = 0;
      if (_batchTasks.isNotEmpty && activeTransferCount == 0) {
        _batchEndedAt = DateTime.now();
      }
      _syncKeepScreenOn();
      _safeNotify();
      _resumeDeferredThumbnails();
      unawaited(
        cleanupOrphanShutterDropTempFiles(
          activePaths: _tasks
              .where((t) => t.localFilePath != null)
              .take(4)
              .map((t) => t.localFilePath!)
              .toSet(),
        ),
      );
    }
  }

  /// Schedules MediaStore publication on a strict sequential FIFO chain so
  /// chronological gallery order is preserved while the next camera file
  /// downloads over Wi-Fi concurrently without idle gaps.
  void _enqueueBackgroundPublish({
    required TransferTaskItem task,
    String? tempPath,
    DirectGalleryStreamTarget? directTarget,
    ResumablePartHandle? resumablePart,
    required int? capturedAtMillis,
    required bool isVideo,
    String? overrideFilename,
    String? overrideMimeType,
    bool markAsPreview2k = false,
  }) {
    task.isPublishingToGallery = true;
    if (identical(_activeDownloadTask, task)) {
      _activeDownloadTask = null;
    }
    final deleteTempAfterSave = isVideo || resumablePart != null || markAsPreview2k;
    final targetFilename = overrideFilename ?? task.item.filename;
    final targetMimeType = overrideMimeType ?? task.item.mimeType;
    late final Future<void> itemFuture;
    itemFuture = _publishChain = _publishChain.then((_) async {
      try {
        if (task.cancelToken.isCancelled || _disposed) {
          await directTarget?.abort();
          if (resumablePart != null) {
            await deleteResumablePart(resumablePart);
            _activeResumablePaths.remove(resumablePart.partPath);
            _activeResumablePaths.remove(resumablePart.metaPath);
          } else if (tempPath != null) {
            await deleteTempFileSafely(tempPath);
          }
          task.isPublishingToGallery = false;
          task.status = TransferStatus.cancelled;
          _tasks.remove(task);
          _batchTasks.remove(task);
          return;
        }
        if (directTarget != null) {
          task.savedLocation = await directTarget.commitToGallery(
            capturedAtMillis: capturedAtMillis,
          );
          task.localFilePath = null;
        } else if (tempPath != null) {
          task.savedLocation = await publishFileToGallery(
            filePath: tempPath,
            filename: targetFilename,
            mimeType: targetMimeType,
            capturedAtMillis: capturedAtMillis,
            deleteSourceOnSuccess: deleteTempAfterSave,
            deleteSourceOnFailure: resumablePart == null,
          );
          if (resumablePart != null) {
            await deleteResumableMetaOnly(resumablePart);
            _activeResumablePaths.remove(resumablePart.partPath);
            _activeResumablePaths.remove(resumablePart.metaPath);
          }
          task.localFilePath = deleteTempAfterSave ? null : tempPath;
        }
        task.isPublishingToGallery = false;
        task.status = TransferStatus.completed;
        _totalTransferredBytes +=
            markAsPreview2k ? task.bytesReceived : task.item.sizeBytes;
        if (markAsPreview2k) {
          await _ledger.markPreview2kTransferred(task.item.dedupKey);
        } else {
          await _ledger.markTransferred(task.item.dedupKey);
        }
      } catch (e, st) {
        debugPrint(
          'CameraSessionController._publish(${task.item.filename}) failed: $e\n$st',
        );
        await directTarget?.abort();
        if (resumablePart != null) {
          _activeResumablePaths.remove(resumablePart.partPath);
          _activeResumablePaths.remove(resumablePart.metaPath);
        }
        task.isPublishingToGallery = false;
        if (task.cancelToken.isCancelled) {
          if (resumablePart != null) {
            await deleteResumablePart(resumablePart);
          }
          task.status = TransferStatus.cancelled;
          _tasks.remove(task);
          _batchTasks.remove(task);
        } else {
          if (resumablePart != null) {
            final savedPartBytes =
                await getLocalFileSize(resumablePart.partPath) ??
                    task.bytesReceived;
            task.resumableBytes = savedPartBytes;
          }
          task.status = TransferStatus.failed;
          task.errorMessage = _formatTransferError(
            e,
            receivedBytes: task.bytesReceived,
          );
        }
      } finally {
        _safeNotify();
      }
    });
    _inFlightPublishes.addLast(itemFuture);
    unawaited(
      itemFuture.whenComplete(() {
        _inFlightPublishes.remove(itemFuture);
      }),
    );
  }

  /// Attempts one fast (3s) PTP/IP TCP reconnect if the camera Wi-Fi link is
  /// still bound after a transient socket drop mid-batch.
  Future<CameraSession?> _tryFastReconnectDuringTransfer() async {
    final protocol = _lastWifiProtocol;
    final host = _lastWifiHost;
    final port = _lastWifiPort;
    if (protocol == null || host == null || port == null || _disposed) {
      return null;
    }
    try {
      final stillBound = await _native.isCameraWifiBound();
      if (!stillBound) return null;
    } catch (_) {
      return null;
    }
    final reconnected = await _tryConnectWifiProtocol(
      protocol: protocol,
      host: host,
      port: port,
      timeout: const Duration(seconds: 3),
    );
    if (reconnected == null || !reconnected.isConnected) {
      return null;
    }
    final oldSub = _sessionSub;
    _sessionSub = null;
    if (oldSub != null) unawaited(oldSub.cancel());
    _session = reconnected;
    if (reconnected is PtpCameraSession) {
      reconnected.preferredPartialChunkSize =
          isConnectedWifi5Ghz ? 8 * 1024 * 1024 : 4 * 1024 * 1024;
    }
    _sessionSub = reconnected.events.listen(_onSessionEvent);
    _syncKeepScreenOn();
    _safeNotify();
    return reconnected;
  }

  void _failRemainingQueuedOnDisconnect() {
    for (final queued in _tasks) {
      if (queued.status == TransferStatus.queued) {
        queued.status = TransferStatus.failed;
        queued.errorMessage = '因连接断开未开始（重连后可一键继续）';
      }
    }
  }

  Future<void> _executeTask(TransferTaskItem task) async {
    if (task.cancelToken.isCancelled) {
      task.status = TransferStatus.cancelled;
      _tasks.remove(task);
      _batchTasks.remove(task);
      _safeNotify();
      return;
    }
    var session = _session;
    if (session == null || !session.isConnected) {
      session = await _tryFastReconnectDuringTransfer();
    }
    if (session == null || !session.isConnected) {
      await _unbindCameraWifiSafely();
      task.status = TransferStatus.failed;
      task.errorMessage = '相机连接已断开，请重新连接后再重试';
      _failRemainingQueuedOnDisconnect();
      _safeNotify();
      return;
    }

    task.status = TransferStatus.downloading;
    task.isPublishingToGallery = false;
    task.errorMessage = null;
    _activeDownloadTask = task;
    _safeNotify();

    var trackedBytes = 0;
    final uniqueTempName =
        '${task.item.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}_${task.item.filename}';
    try {
      final genuineCaptureDate = _captureDateOf(task.item);
      final rawMs = genuineCaptureDate?.millisecondsSinceEpoch;
      int? capturedAtMillis = task.effectiveCapturedAtMillis ?? rawMs;
      if (rawMs != null && rawMs > 0) {
        final sec = rawMs ~/ 1000;
        final secCeiling = sec * 1000 + 999;
        final prevInSec = _lastAssignedMillisBySecond[sec];
        if (capturedAtMillis == null || (capturedAtMillis ~/ 1000) != sec) {
          capturedAtMillis = rawMs;
        }
        if (prevInSec != null && capturedAtMillis <= prevInSec) {
          capturedAtMillis = math.min(prevInSec + 1, secCeiling);
        }
        _lastAssignedMillisBySecond[sec] = capturedAtMillis;
        task.effectiveCapturedAtMillis = capturedAtMillis;
      }
      final isVideo = task.item.mediaKind == MediaKind.video;

      // Fast 2K Preview Import mode for still images (JPEG / RAW).
      // Videos honestly fall through to the full-file original transfer path.
      if (task.importMode == ImportQualityMode.fast2k && !isVideo) {
        final sw = Stopwatch()..start();
        final rawPreview = await session.getLargePreview(task.item.id);
        if (task.cancelToken.isCancelled) {
          task.status = TransferStatus.cancelled;
          _tasks.remove(task);
          _batchTasks.remove(task);
          _safeNotify();
          return;
        }
        Uint8List? outJpeg;
        if (rawPreview != null && rawPreview.isNotEmpty) {
          final extracted = RawPreviewExtractor.extract(
            rawPreview,
            filename: task.item.filename,
          );
          final candidate = extracted?.jpegBytes ?? rawPreview;
          final isSim = session.connectionKind == CameraConnectionKind.simulator;
          if (isSim || RawPreviewExtractor.meetsFast2kPreviewQuality(candidate)) {
            outJpeg = candidate;
          }
        }

        // Guard against 160x120 (~12 KB) fallback thumbnails: for JPEGs <= 20 MB
        // fetch original and downscale cleanly to 2048px; for RAWs refuse to
        // write a blurry postage stamp and ask the user to switch to original.
        if (outJpeg == null) {
          if (task.item.mediaKind == MediaKind.jpeg &&
              task.item.sizeBytes <= 20 * 1024 * 1024) {
            final builder = BytesBuilder(copy: false);
            await session.downloadMedia(
              task.item.id,
              cancelToken: task.cancelToken,
              onChunk: (chunk) => builder.add(chunk),
            );
            final fullBytes = builder.takeBytes();
            if (fullBytes.isEmpty) {
              throw StateError('无法读取原图用于 2K 导出');
            }
            if (!kIsWeb) {
              final encoded = await _native.encodeJpeg(
                bytes: fullBytes,
                maxEdge: 2048,
                quality: 88,
                skipReencodeMaxBytes: 0,
                stripGps: false,
                preserveSafeExif: true,
              );
              outJpeg = (encoded != null && encoded.isNotEmpty)
                  ? encoded
                  : fullBytes;
            } else {
              outJpeg = fullBytes;
            }
          } else {
            throw StateError('机身未提供高清 2K 预览，请改用「原片」导入');
          }
        }

        final elapsed = sw.elapsedMicroseconds / 1e6;
        final stem = task.item.filename.contains('.')
            ? task.item.filename.substring(0, task.item.filename.lastIndexOf('.'))
            : task.item.filename;
        final outName = '${stem}_2K.jpg';
        trackedBytes = outJpeg.length;
        task.bytesReceived = outJpeg.length;
        task.speedBytesPerSec = elapsed > 0 ? outJpeg.length / elapsed : 0.0;
        _currentSpeedBytesPerSec = task.speedBytesPerSec;

        final diskTarget = await openDiskStreamTarget(
          '${task.item.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}_$outName',
        );
        if (diskTarget != null) {
          try {
            await diskTarget.addChunk(outJpeg);
            await diskTarget.finish();
            final exifDate = genuineCaptureDate != null
                ? _formatExifDateTime(genuineCaptureDate)
                : null;
            await stampJpegExifMetadata(
              filePath: diskTarget.path,
              dateTimeOriginal: exifDate,
              make: task.item.exif?.make ?? activeBrand.englishName,
              model: task.item.exif?.model ?? cameraModel,
              lensModel: task.item.exif?.lensModel,
              focalLength: task.item.exif?.focalLength,
              aperture: task.item.exif?.aperture,
              shutterSpeed: task.item.exif?.shutterSpeed,
              iso: task.item.exif?.iso,
            );
          } catch (_) {
            await diskTarget.abort();
            rethrow;
          }
          _enqueueBackgroundPublish(
            task: task,
            tempPath: diskTarget.path,
            capturedAtMillis: capturedAtMillis,
            isVideo: false,
            overrideFilename: outName,
            overrideMimeType: 'image/jpeg',
            markAsPreview2k: true,
          );
          return;
        }
        task.savedLocation = '极速 2K 已校验 (${(outJpeg.length / 1024).toStringAsFixed(0)} KB)';
        task.status = TransferStatus.completed;
        _totalTransferredBytes += outJpeg.length;
        await _ledger.markPreview2kTransferred(task.item.dedupKey);
        _safeNotify();
        return;
      }

      final expectedSize = task.item.sizeBytes;
      final hasExactExpectedSize =
          expectedSize > 0 && expectedSize != _ptpUnresolvedSizeSentinel;
      const resumableThresholdBytes = 16 * 1024 * 1024;
      final isResumableCandidate = hasExactExpectedSize &&
          (isVideo || expectedSize >= resumableThresholdBytes) &&
          session.capabilities.supportsResumableDownload;
      final captureTimestampSec =
          capturedAtMillis != null ? (capturedAtMillis ~/ 1000) : null;

      Future<bool> hasSpaceForResumablePart() async {
        final avail = await getAvailableStorageBytes();
        if (avail == null) return true;
        return avail >= expectedSize * 2 + 256 * 1024 * 1024;
      }

      if (session is NativeUsbCameraSession) {
        ResumablePartHandle? resumablePart;
        if (isResumableCandidate && await hasSpaceForResumablePart()) {
          resumablePart = await prepareResumablePart(
            storageId: task.item.storageId,
            mediaId: task.item.id,
            filename: task.item.filename,
            expectedSize: expectedSize,
            captureTimestampSec: captureTimestampSec,
          );
        } else if (hasExactExpectedSize) {
          final avail = await getAvailableStorageBytes();
          if (avail != null && avail < expectedSize + 64 * 1024 * 1024) {
            final needMb = ((expectedSize + 64 * 1024 * 1024) / (1024 * 1024)).ceil();
            final availMb = (avail / (1024 * 1024)).floor();
            throw StateError(
              '手机剩余存储空间不足（需约 $needMb MB，仅剩 $availMb MB），请清理空间后再导入',
            );
          }
        }
        final targetPath =
            resumablePart?.partPath ?? await resolveTempFilePath(uniqueTempName);
        if (targetPath == null) {
          throw StateError('无法分配本地临时文件');
        }
        final startOffset = resumablePart?.resumeOffset ?? 0;
        if (resumablePart != null) {
          _activeResumablePaths.add(resumablePart.partPath);
          _activeResumablePaths.add(resumablePart.metaPath);
        }
        if (startOffset > 0) {
          task.resumedFromPartial = true;
          task.bytesReceived = startOffset;
          trackedBytes = startOffset;
          _safeNotify();
        }
        final sw = Stopwatch()..start();
        int? actualSize;
        try {
          final ok = await session.downloadDirectlyToFile(
            mediaId: task.item.id,
            targetPath: targetPath,
            startOffset: startOffset,
            totalSize: hasExactExpectedSize ? expectedSize : null,
            append: startOffset > 0,
            cancelToken: task.cancelToken,
          );
          if (!ok) {
            throw StateError('USB 读取原文件失败');
          }
          actualSize = await getLocalFileSize(targetPath);
          if (hasExactExpectedSize &&
              actualSize != null &&
              actualSize < expectedSize) {
            throw StateError(
              'USB 文件传输不完整 ($actualSize/$expectedSize B)',
            );
          }
        } catch (e) {
          if (resumablePart != null) {
            _activeResumablePaths.remove(resumablePart.partPath);
            _activeResumablePaths.remove(resumablePart.metaPath);
            if (task.cancelToken.isCancelled) {
              await deleteResumablePart(resumablePart);
            } else {
              final savedPartBytes =
                  await getLocalFileSize(resumablePart.partPath) ?? 0;
              task.resumableBytes = savedPartBytes;
              if (savedPartBytes > trackedBytes) {
                trackedBytes = savedPartBytes;
                task.bytesReceived = savedPartBytes;
              }
            }
          } else if (task.cancelToken.isCancelled) {
            await deleteTempFileSafely(targetPath);
          }
          rethrow;
        }
        final elapsed = sw.elapsedMicroseconds / 1e6;
        final finalBytes = hasExactExpectedSize
            ? expectedSize
            : (actualSize ?? trackedBytes);
        final deltaBytes = (finalBytes - startOffset).clamp(0, finalBytes);
        trackedBytes = finalBytes;
        task.bytesReceived = finalBytes;
        task.speedBytesPerSec = elapsed > 0 ? deltaBytes / elapsed : 0.0;
        _enqueueBackgroundPublish(
          task: task,
          tempPath: targetPath,
          resumablePart: resumablePart,
          capturedAtMillis: capturedAtMillis,
          isVideo: isVideo,
        );
        return;
      } else {
        ResumablePartHandle? resumablePart;
        if (isResumableCandidate &&
            session is CameraResumableDownloader &&
            await hasSpaceForResumablePart()) {
          resumablePart = await prepareResumablePart(
            storageId: task.item.storageId,
            mediaId: task.item.id,
            filename: task.item.filename,
            expectedSize: expectedSize,
            captureTimestampSec: captureTimestampSec,
          );
        }

        // Prefer isolated `.part` resumable downloads when storage has headroom
        // (`>= 2*size + 256MB`). If storage is tight on Android Q+ video, fall
        // back to zero-copy `IS_PENDING=1` MediaStore direct streaming.
        DirectGalleryStreamTarget? directTarget;
        if (resumablePart == null && isVideo) {
          directTarget = await openDirectGalleryStreamTarget(
            filename: task.item.filename,
            mimeType: task.item.mimeType,
            capturedAtMillis: capturedAtMillis,
          );
        }
        StreamedDiskTarget? diskTarget;
        if (resumablePart != null) {
          _activeResumablePaths.add(resumablePart.partPath);
          _activeResumablePaths.add(resumablePart.metaPath);
          diskTarget = await openResumableDiskStreamTarget(resumablePart);
        } else if (directTarget == null) {
          diskTarget = await openDiskStreamTarget(uniqueTempName);
        }

        final startOffset = diskTarget?.initialOffset ?? 0;
        var receivedBytes = startOffset;
        trackedBytes = startOffset;
        if (startOffset > 0) {
          task.resumedFromPartial = true;
          task.bytesReceived = startOffset;
          _safeNotify();
        }
        final progressThrottleSw = Stopwatch()..start();
        var lastNotifyMs = -1000;
        try {
          Future<void> handleChunk(Uint8List chunk) async {
            receivedBytes += chunk.length;
            trackedBytes = receivedBytes;
            if (directTarget != null) {
              await directTarget.addChunk(chunk);
            } else if (diskTarget != null) {
              await diskTarget.addChunk(chunk);
            }
          }

          void handleProgress(TransferProgress p) {
            trackedBytes =
                p.bytesReceived > trackedBytes ? p.bytesReceived : trackedBytes;
            task.bytesReceived = p.bytesReceived;
            task.speedBytesPerSec = p.bytesPerSecond;
            _currentSpeedBytesPerSec = p.bytesPerSecond;
            final nowMs = progressThrottleSw.elapsedMilliseconds;
            final reachedEnd =
                p.totalBytes > 0 && p.bytesReceived >= p.totalBytes;
            if (reachedEnd || nowMs - lastNotifyMs >= 160) {
              lastNotifyMs = nowMs;
              _safeNotify();
            }
          }

          if (startOffset > 0 && session is CameraResumableDownloader) {
            await (session as CameraResumableDownloader)
                .downloadMediaFromOffset(
              task.item.id,
              startOffset: startOffset,
              expectedSize: expectedSize,
              cancelToken: task.cancelToken,
              onChunk: handleChunk,
              onProgress: handleProgress,
            );
          } else {
            await session.downloadMedia(
              task.item.id,
              cancelToken: task.cancelToken,
              onChunk: handleChunk,
              onProgress: handleProgress,
            );
          }
          task.bytesReceived = receivedBytes;
          if (directTarget != null) {
            await directTarget.finish();
            _enqueueBackgroundPublish(
              task: task,
              directTarget: directTarget,
              capturedAtMillis: capturedAtMillis,
              isVideo: isVideo,
            );
            return;
          } else if (diskTarget != null) {
            await diskTarget.finish();
            if (resumablePart != null && hasExactExpectedSize) {
              final actualSize = await getLocalFileSize(diskTarget.path);
              if (actualSize != null && actualSize < expectedSize) {
                throw StateError(
                  '文件传输不完整 ($actualSize/$expectedSize B)',
                );
              }
            }
            _enqueueBackgroundPublish(
              task: task,
              tempPath: diskTarget.path,
              resumablePart: resumablePart,
              capturedAtMillis: capturedAtMillis,
              isVideo: isVideo,
            );
            return;
          } else {
            task.savedLocation = '内存校验通过 ($receivedBytes B)';
          }
        } catch (e) {
          await directTarget?.abort();
          if (resumablePart != null && diskTarget != null) {
            _activeResumablePaths.remove(resumablePart.partPath);
            _activeResumablePaths.remove(resumablePart.metaPath);
            if (task.cancelToken.isCancelled) {
              await diskTarget.abort();
              await deleteResumablePart(resumablePart);
            } else {
              await diskTarget.pausePreservePartial();
              final savedPartBytes =
                  await getLocalFileSize(resumablePart.partPath) ?? receivedBytes;
              task.resumableBytes = savedPartBytes;
            }
          } else {
            await diskTarget?.abort();
            if (resumablePart != null) {
              _activeResumablePaths.remove(resumablePart.partPath);
              _activeResumablePaths.remove(resumablePart.metaPath);
              if (task.cancelToken.isCancelled) {
                await deleteResumablePart(resumablePart);
              }
            }
          }
          rethrow;
        }
      }

      task.status = TransferStatus.completed;
      _totalTransferredBytes += task.item.sizeBytes;
      await _ledger.markTransferred(task.item.dedupKey);
    } catch (e, st) {
      debugPrint(
        'CameraSessionController._executeTask(${task.item.filename}) failed: $e\n$st',
      );
      if (task.cancelToken.isCancelled) {
        task.status = TransferStatus.cancelled;
        _tasks.remove(task);
        _batchTasks.remove(task);
      } else {
        task.status = TransferStatus.failed;
        task.errorMessage = _formatTransferError(
          e,
          receivedBytes: trackedBytes,
        );
        if (_session?.isConnected != true) {
          await _unbindCameraWifiSafely();
          _failRemainingQueuedOnDisconnect();
        }
      }
    }
    _safeNotify();
  }

  void cancelTask(TransferTaskItem task) {
    task.cancelToken.cancel();
    if (_session is NativeUsbCameraSession &&
        task.status == TransferStatus.downloading) {
      unawaited(_native.usbCancelTransfer());
    }
    if (task.status == TransferStatus.queued) {
      task.status = TransferStatus.cancelled;
      _tasks.remove(task);
      _batchTasks.remove(task);
      notifyListeners();
    } else if (task.status == TransferStatus.downloading) {
      notifyListeners();
    }
  }

  void cancelActiveTransfers() {
    var changed = false;
    var hasActiveDownload = false;
    final queuedToRemove = <TransferTaskItem>[];
    for (final t in _tasks) {
      if (t.status == TransferStatus.queued ||
          t.status == TransferStatus.downloading) {
        if (t.status == TransferStatus.downloading) {
          hasActiveDownload = true;
        }
        t.cancelToken.cancel();
        if (t.status == TransferStatus.queued) {
          t.status = TransferStatus.cancelled;
          queuedToRemove.add(t);
        }
        changed = true;
      }
    }
    for (final t in queuedToRemove) {
      _tasks.remove(t);
      _batchTasks.remove(t);
    }
    if (hasActiveDownload && _session is NativeUsbCameraSession) {
      unawaited(_native.usbCancelTransfer());
    }
    if (changed) {
      _currentSpeedBytesPerSec = 0;
      notifyListeners();
    }
  }

  void retryFailedTransfers() {
    final failed = _tasks
        .where((t) => t.status == TransferStatus.failed)
        .toList(growable: false);
    if (failed.isEmpty) return;
    final modeById = <String, ImportQualityMode>{
      for (final t in failed) t.item.id: t.importMode,
    };
    final retryItems = sortItemsForChronologicalImport(
      failed.map((t) => t.item).toList(growable: false),
      galleryOrder: _allMedia,
    );
    for (final t in failed) {
      _tasks.remove(t);
      _batchTasks.remove(t);
    }
    if (_batchTasks.isEmpty) {
      _batchId++;
      _batchStartedAt = DateTime.now();
      _lastAssignedMillisBySecond.clear();
    }
    _batchEndedAt = null;
    for (final item in retryItems) {
      final task = TransferTaskItem(
        item: item,
        importMode: modeById[item.id] ?? ImportQualityMode.original,
      );
      _tasks.insert(0, task);
      _batchTasks.add(task);
    }
    _reorderQueuedTasksChronologically();
    notifyListeners();
    if (!_processingQueue) {
      unawaited(_drainQueue());
    }
  }

  void retryTask(TransferTaskItem task) {
    _tasks.remove(task);
    _batchTasks.remove(task);
    if (_batchTasks.isEmpty) {
      _batchId++;
      _batchStartedAt = DateTime.now();
      _lastAssignedMillisBySecond.clear();
    }
    _batchEndedAt = null;
    final alreadyQueued = _tasks.any(
      (t) =>
          t.item.id == task.item.id &&
          (t.status == TransferStatus.queued ||
              t.status == TransferStatus.downloading),
    );
    if (!alreadyQueued) {
      final replacement = TransferTaskItem(
        item: task.item,
        importMode: task.importMode,
      );
      _tasks.insert(0, replacement);
      _batchTasks.add(replacement);
    }
    _reorderQueuedTasksChronologically();
    notifyListeners();
    if (!_processingQueue) {
      unawaited(_drainQueue());
    }
  }

  static String _formatExifDateTime(DateTime dt) {
    final l = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${l.year.toString().padLeft(4, '0')}:${two(l.month)}:${two(l.day)} '
        '${two(l.hour)}:${two(l.minute)}:${two(l.second)}';
  }

  void clearCompletedTasks() {
    _tasks.removeWhere(
      (t) =>
          t.status == TransferStatus.completed ||
          t.status == TransferStatus.cancelled,
    );
    _batchTasks.removeWhere(
      (t) =>
          t.status == TransferStatus.completed ||
          t.status == TransferStatus.cancelled,
    );
    if (_tasks.isEmpty) {
      _lastAssignedMillisBySecond.clear();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_keepScreenOnHeld) {
      _keepScreenOnHeld = false;
      unawaited(_native.setKeepScreenOn(false));
    }
    _savedCameras.removeListener(_safeNotify);
    if (_ownsSavedCameras) {
      _savedCameras.dispose();
    }
    _nativeSub?.cancel();
    _sessionSub?.cancel();
    unawaited(_liveCaptureController.close());
    unawaited(disconnect());
    super.dispose();
  }
}
