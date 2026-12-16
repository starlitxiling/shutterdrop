import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../ui/widgets/optical_craft_widgets.dart';
import 'ble_gps_controller.dart';
import 'camera_session_controller.dart';
import 'guest_drop_controller.dart';

/// Formats transfer byte counts cleanly into MB / KB strings.
String formatTransferBytes(int bytes) {
  if (bytes <= 0) return '0 MB';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
  final mb = bytes / (1024 * 1024);
  if (mb >= 100) return '${mb.toStringAsFixed(0)} MB';
  return '${mb.toStringAsFixed(1)} MB';
}

/// Formats remaining ETA seconds into concise Chinese text.
String formatTransferEtaZh(int? etaSeconds) {
  if (etaSeconds == null || etaSeconds <= 0) return '计算中';
  if (etaSeconds < 60) return '剩余约 $etaSeconds 秒';
  final mins = etaSeconds ~/ 60;
  final secs = etaSeconds % 60;
  if (secs == 0 || mins >= 10) return '剩余约 $mins 分钟';
  return '剩余约 $mins 分 ${secs.toString().padLeft(2, '0')} 秒';
}

/// Formats total elapsed duration for completion state ("用时 X 分 XX 秒").
String formatTransferElapsedZh(Duration elapsed) {
  final totalSec = elapsed.inSeconds.clamp(0, 86400);
  if (totalSec < 60) {
    return '${totalSec < 1 ? 1 : totalSec} 秒';
  }
  final mins = totalSec ~/ 60;
  final secs = totalSec % 60;
  return '$mins 分 ${secs.toString().padLeft(2, '0')} 秒';
}

/// Coordinates Android Foreground Service lifecycle, throttled status
/// notifications, and quick-action callbacks across camera transfers, Wi-Fi
/// standby reminders, and offline Guest Drop hotspot sessions.
class ForegroundServiceCoordinator {
  ForegroundServiceCoordinator({
    required this.cameraController,
    required this.bleController,
    required this.guestDropController,
    required this.onOpenTransferProgress,
    required this.onOpenGallery,
    required this.onOpenGuestDrop,
    ShutterDropNative? native,
    Duration progressThrottle = const Duration(milliseconds: 450),
  })  : _native = native ?? ShutterDropNative.instance,
        _progressThrottle = progressThrottle;

  final CameraSessionController cameraController;
  final BleGpsController bleController;
  final GuestDropController guestDropController;
  final VoidCallback onOpenTransferProgress;
  final VoidCallback onOpenGallery;
  final VoidCallback onOpenGuestDrop;
  final ShutterDropNative _native;
  final Duration _progressThrottle;

  StreamSubscription<NativeEvent>? _nativeSub;
  Timer? _guestDropTicker;
  bool _started = false;
  bool _disposed = false;
  bool _requestedNotificationPermission = false;
  bool _wasTransferring = false;
  int _lastNotifiedBatchId = -1;
  String? _lastSentMode;
  String? _lastSentSignature;
  DateTime _lastProgressPushAt = DateTime.fromMillisecondsSinceEpoch(0);

  void start() {
    if (_started || _disposed) return;
    _started = true;
    cameraController.addListener(_onStateChanged);
    bleController.addListener(_onStateChanged);
    guestDropController.addListener(_onStateChanged);
    _nativeSub = _native.nativeEvents.listen(_onNativeEvent);
    _onStateChanged();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cameraController.removeListener(_onStateChanged);
    bleController.removeListener(_onStateChanged);
    guestDropController.removeListener(_onStateChanged);
    _guestDropTicker?.cancel();
    _guestDropTicker = null;
    _nativeSub?.cancel();
    _nativeSub = null;
  }

  void _ensureNotificationPermission() {
    if (_requestedNotificationPermission || kIsWeb) return;
    _requestedNotificationPermission = true;
    unawaited(
      _native.requestNotificationPermission().catchError((Object _) => false),
    );
  }

  void _onStateChanged() {
    if (_disposed) return;

    final cam = cameraController;
    final gd = guestDropController;
    final batch = cam.transferBatch;
    final gpsActive =
        bleController.isGpsSyncEnabled && !bleController.isSimulatedBle;
    final keepAliveForBleGps = gpsActive && bleController.isConnected;
    final cleanModel = formatCleanCameraModel(cam.cameraModel, cam.activeBrand);
    final brand = cam.activeBrand;
    final supportsSleep =
        CameraSessionController.brandSupportsRemoteSleep(brand);
    final profile = PowerOffWakeupCatalog.forBrand(brand);
    final sleepUuid = supportsSleep ? profile.wakeupCharacteristicUuid : null;
    final sleepPayload = supportsSleep
        ? Uint8List.fromList(profile.sleepPayloadBytes)
        : null;

    // 1. Detect transfer completion / interruption transitions
    if (_wasTransferring && !batch.isActive && batch.batchId != _lastNotifiedBatchId) {
      _lastNotifiedBatchId = batch.batchId;
      if (batch.hasPartialFailure) {
        unawaited(
          _native.updateForegroundService(
            mode: 'interrupted',
            title: '导入中断 · 已完成 ${batch.completedCount}/${batch.totalCount} 张',
            text: '相机 Wi-Fi 已断开，回到 App 可继续',
            cameraModel: cleanModel,
            completedCount: batch.completedCount,
            totalCount: batch.totalCount,
            stopForegroundOnAlert: !cam.isConnected && !keepAliveForBleGps,
            includeLocation: gpsActive,
          ),
        );
      } else if (batch.isCompleted) {
        unawaited(
          _native.updateForegroundService(
            mode: 'completed',
            title: '${batch.completedCount} 张照片已存入相册',
            text: '来自 $cleanModel · 共 ${formatTransferBytes(batch.totalBytes)}',
            cameraModel: cleanModel,
            completedCount: batch.completedCount,
            totalCount: batch.totalCount,
            stopForegroundOnAlert: !cam.isConnected && !keepAliveForBleGps,
            includeLocation: gpsActive,
          ),
        );
      }
    }
    _wasTransferring = batch.isActive;

    // 2. Ongoing Foreground Service priority:
    //    transferring > connected_idle > guest_drop (LAN hotspot) > stopped
    if (batch.isActive) {
      _stopGuestDropTicker();
      _ensureNotificationPermission();
      final now = DateTime.now();
      final pct = batch.progressPercent;
      final currentFilename = batch.currentTask?.item.filename ?? '原片';
      final speedMbps = (batch.speedBytesPerSec / (1024 * 1024));
      final speedText =
          speedMbps > 0.05 ? '${speedMbps.toStringAsFixed(1)} MB/s' : '准备中';
      final etaText = formatTransferEtaZh(batch.etaSeconds);
      final title = '正在导入 ${batch.currentIndex}/${batch.totalCount} 张 · $cleanModel';
      final text = '$currentFilename · $speedText · $etaText';
      final subText = '$pct%';
      final sig = 'transferring|$title|$pct|$currentFilename|$gpsActive';

      final modeChanged = _lastSentMode != 'transferring';
      final throttleElapsed = now.difference(_lastProgressPushAt) >= _progressThrottle;
      if (modeChanged || (sig != _lastSentSignature && throttleElapsed)) {
        _lastSentMode = 'transferring';
        _lastSentSignature = sig;
        _lastProgressPushAt = now;
        unawaited(
          _native.updateForegroundService(
            mode: 'transferring',
            title: title,
            text: text,
            subText: subText,
            progress: pct,
            maxProgress: 100,
            cameraModel: cleanModel,
            completedCount: batch.completedCount,
            totalCount: batch.totalCount,
            autoSleepOnClose: cam.autoSleepOnClose,
            sleepCharacteristicUuid: sleepUuid,
            sleepPayload: sleepPayload,
            includeLocation: gpsActive,
          ),
        );
      }
      return;
    }

    if (cam.isConnected && !cam.isLocalFileSession) {
      _stopGuestDropTicker();
      _ensureNotificationPermission();
      final isWifi = cam.connectionKind == CameraConnectionKind.wifiPtpIp ||
          cam.connectionKind == CameraConnectionKind.wifiHttp;
      final title = '已连接 $cleanModel · 待命中';
      final text = isWifi
          ? '手机 Wi-Fi 正连着相机，上网暂时走移动数据'
          : '相机已连接 · 随时可高速导入原片';
      final bigText = isWifi
          ? '手机 Wi-Fi 正连着相机，上网暂时走移动数据\n断开后手机会自动连回常用 Wi-Fi。暂时不传照片时建议断开，省电也省流量。'
          : '相机已连接，传输中返回桌面不会中断任务。';
      final sig = 'connected_idle|$title|$text|${cam.autoSleepOnClose}|$gpsActive';
      if (_lastSentMode != 'connected_idle' || _lastSentSignature != sig) {
        _lastSentMode = 'connected_idle';
        _lastSentSignature = sig;
        unawaited(
          _native.updateForegroundService(
            mode: 'connected_idle',
            title: title,
            text: text,
            bigText: bigText,
            cameraModel: cleanModel,
            completedCount: 0,
            totalCount: 0,
            autoSleepOnClose: cam.autoSleepOnClose,
            sleepCharacteristicUuid: sleepUuid,
            sleepPayload: sleepPayload,
            includeLocation: gpsActive,
          ),
        );
      }
      return;
    }

    if (gpsActive && bleController.isConnected) {
      _stopGuestDropTicker();
      _ensureNotificationPermission();
      final camName = bleController.connectedDeviceName ?? cleanModel;
      final title = '蓝牙位置同步中 · $camName';
      final text = bleController.hasRealLocationFix
          ? '已向相机实时写入拍摄位置与时间'
          : '正在获取 GPS 定位，锁屏后保持同步';
      final bigText = bleController.hasRealLocationFix
          ? '低功耗蓝牙持续向 $camName 写入拍摄位置与时间，手机上网保持正常使用当前网络。\n拍摄结束可点击断开蓝牙，节省手机电量。'
          : '正在等待系统获取 GPS 定位，定位成功后将通过蓝牙自动写入 $camName；锁屏后保持同步，手机上网不受影响。';
      final sig = 'ble_gps|$title|$text|$bigText';
      if (_lastSentMode != 'ble_gps' || _lastSentSignature != sig) {
        _lastSentMode = 'ble_gps';
        _lastSentSignature = sig;
        unawaited(
          _native.updateForegroundService(
            mode: 'connected_idle',
            title: title,
            text: text,
            bigText: bigText,
            cameraModel: camName,
            includeLocation: true,
          ),
        );
      }
      return;
    }

    if (gd.hasActiveSession && gd.activeSessionMode == GuestDropMode.lanHotspot) {
      _ensureNotificationPermission();
      _ensureGuestDropTicker();
      final exp = gd.expiresAt;
      final expiryClock = exp != null
          ? '${exp.hour.toString().padLeft(2, '0')}:${exp.minute.toString().padLeft(2, '0')}'
          : gd.formattedRemainingCountdown;
      final title = '送图进行中';
      final text = gd.isUsingLocalOnlyHotspot
          ? '临时热点 · 已保存 ${gd.totalDownloadCount} 次 · $expiryClock 后失效'
          : '离线热点 · 已保存 ${gd.totalDownloadCount} 次 · $expiryClock 后失效';
      final sig = 'guest_drop|$title|$text|$gpsActive';
      if (_lastSentMode != 'guest_drop' || _lastSentSignature != sig) {
        _lastSentMode = 'guest_drop';
        _lastSentSignature = sig;
        unawaited(
          _native.updateForegroundService(
            mode: 'guest_drop',
            title: title,
            text: text,
            includeLocation: gpsActive,
          ),
        );
      }
      return;
    }

    _stopGuestDropTicker();
    if (_lastSentMode != null) {
      _lastSentMode = null;
      _lastSentSignature = null;
      unawaited(_native.stopForegroundService(cancelAlerts: false));
    }
  }

  void _ensureGuestDropTicker() {
    if (_guestDropTicker != null) return;
    _guestDropTicker = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _onStateChanged(),
    );
  }

  void _stopGuestDropTicker() {
    _guestDropTicker?.cancel();
    _guestDropTicker = null;
  }

  void _onNativeEvent(NativeEvent event) {
    if (_disposed || event.type != 'service_action') return;
    final action = (event.payload['action'] ?? '').toString();
    switch (action) {
      case 'cancel_transfer':
        cameraController.cancelActiveTransfers();
      case 'open_progress':
        onOpenTransferProgress();
      case 'disconnect_camera':
        if (!cameraController.isConnected && bleController.isConnected) {
          unawaited(bleController.disconnect());
        } else {
          cameraController.cancelActiveTransfers();
          unawaited(cameraController.disconnect());
        }
      case 'sleep_camera':
        cameraController.cancelActiveTransfers();
        unawaited(
          cameraController.sleepBackAndDisconnect(ble: bleController),
        );
      case 'open_gallery':
        onOpenGallery();
      case 'resume_transfer':
        if (cameraController.isConnected) {
          cameraController.retryFailedTransfers();
        }
        onOpenTransferProgress();
      case 'open_guest_drop':
        onOpenGuestDrop();
      case 'stop_guest_drop':
        unawaited(guestDropController.destroySession());
      case 'task_removed_abort_transfer':
        cameraController.cancelActiveTransfers();
      case 'task_removed_sleep':
        cameraController.cancelActiveTransfers();
        unawaited(
          cameraController.sleepBackAndDisconnect(
            ble: bleController,
            scanTimeout: const Duration(milliseconds: 250),
            connectTimeout: const Duration(milliseconds: 500),
          ),
        );
    }
  }
}
