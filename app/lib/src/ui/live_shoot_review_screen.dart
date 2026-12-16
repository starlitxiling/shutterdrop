import 'dart:async';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/camera_session_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'widgets/optical_craft_widgets.dart';

/// Pure-Dart filename stem extractor used to coalesce simultaneous RAW + JPEG
/// dual-format shutter events (`DSC_0402.NEF` + `DSC_0402.JPG`) into one review
/// frame without double flicker.
String extractCaptureStem(String filename) {
  final dot = filename.lastIndexOf('.');
  final base = dot > 0 ? filename.substring(0, dot) : filename;
  return base.trim().toUpperCase();
}

/// Full-screen Wildlight Darkroom Live Shoot Review («边拍边看») viewer.
///
/// Subscribes to incremental PTP `ObjectAdded (0x4002)` events (or runs a gentle
/// 1.5s USB handle-diff poll when connected via USB-C), coalesces rapid bursts
/// and RAW+JPEG pairs within 100ms (preferring JPEG for instant preview), skips
/// preview fetches while batch downloads own the PTP channel, and lets the
/// photographer inspect critical focus at up to 6x zoom with 1-tap save / Guest Drop.
class LiveShootReviewScreen extends StatefulWidget {
  const LiveShootReviewScreen({
    super.key,
    required this.controller,
    this.onOpenGuestDrop,
    this.onStartedTransfer,
  });

  final CameraSessionController controller;
  final void Function(List<CameraMediaItem> items)? onOpenGuestDrop;
  final VoidCallback? onStartedTransfer;

  static Future<void> show(
    BuildContext context, {
    required CameraSessionController controller,
    void Function(List<CameraMediaItem> items)? onOpenGuestDrop,
    VoidCallback? onStartedTransfer,
  }) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => LiveShootReviewScreen(
          controller: controller,
          onOpenGuestDrop: onOpenGuestDrop,
          onStartedTransfer: onStartedTransfer,
        ),
      ),
    );
  }

  @override
  State<LiveShootReviewScreen> createState() => _LiveShootReviewScreenState();
}

class _LiveShootReviewScreenState extends State<LiveShootReviewScreen> {
  final TransformationController _zoomController = TransformationController();
  StreamSubscription<CameraMediaItem>? _liveSub;
  Timer? _coalesceTimer;
  Timer? _usbPollTimer;

  CameraMediaItem? _displayedItem;
  InstantPreviewData? _displayedPreview;
  bool _isLoadingPreview = false;
  bool _lockedCurrent = false;
  bool _pausedForTransfer = false;
  int _capturedCountThisSession = 0;

  // Single-slot burst & 100ms RAW+JPG coalescing buffer
  CameraMediaItem? _coalesceCandidate;
  CameraMediaItem? _pendingLatestItem;
  bool _fetchInFlight = false;
  Offset? _doubleTapLocalPos;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _liveSub = widget.controller.liveCaptureStream.listen(_onNewCapture);

    // Pre-populate with the most recent still photo if already available.
    final initial = widget.controller.allMedia
        .where((m) => m.mediaKind != MediaKind.video)
        .firstOrNull;
    if (initial != null) {
      _displayedItem = initial;
      unawaited(_loadPreviewForItem(initial));
    }

    // Gentle 1.5s handle-diff poll on USB-C (when idle & not transferring).
    if (widget.controller.connectionKind == CameraConnectionKind.usb) {
      _usbPollTimer = Timer.periodic(
        const Duration(milliseconds: 1500),
        (_) => unawaited(widget.controller.pollUsbLiveCaptures()),
      );
    }
  }

  @override
  void dispose() {
    _coalesceTimer?.cancel();
    _usbPollTimer?.cancel();
    _liveSub?.cancel();
    widget.controller.removeListener(_onControllerChanged);
    _zoomController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final busy = widget.controller.isProcessingTransferQueue;
    if (!busy && _pausedForTransfer) {
      _pausedForTransfer = false;
      final deferred = _pendingLatestItem;
      if (deferred != null && !_lockedCurrent && !_fetchInFlight) {
        _pendingLatestItem = null;
        unawaited(_loadPreviewForItem(deferred));
      }
    }
    setState(() {});
  }

  void _onNewCapture(CameraMediaItem item) {
    if (!mounted) return;
    if (item.mediaKind == MediaKind.video) {
      setState(() => _capturedCountThisSession++);
      return;
    }

    final prev = _coalesceCandidate;
    if (prev != null &&
        extractCaptureStem(prev.filename) == extractCaptureStem(item.filename)) {
      // Same shutter RAW + JPEG pair: prefer JPEG handle for instantaneous 2K preview.
      if (item.mediaKind == MediaKind.jpeg || prev.mediaKind != MediaKind.jpeg) {
        _coalesceCandidate = item;
      }
    } else {
      _coalesceCandidate = item;
      _capturedCountThisSession++;
    }

    _coalesceTimer?.cancel();
    _coalesceTimer = Timer(const Duration(milliseconds: 100), _flushCoalescedCapture);
    setState(() {});
  }

  void _flushCoalescedCapture() {
    final next = _coalesceCandidate;
    _coalesceCandidate = null;
    if (next == null || !mounted) return;

    if (_lockedCurrent) {
      _pendingLatestItem = next;
      setState(() {});
      return;
    }

    if (widget.controller.isProcessingTransferQueue) {
      _pausedForTransfer = true;
      _pendingLatestItem = next;
      setState(() {});
      return;
    }

    if (_fetchInFlight) {
      // Single-slot burst coalescing: drop intermediate frames, keep newest only.
      _pendingLatestItem = next;
      return;
    }

    unawaited(_loadPreviewForItem(next));
  }

  Future<void> _loadPreviewForItem(CameraMediaItem item) async {
    _fetchInFlight = true;
    if (mounted) {
      setState(() {
        _displayedItem = item;
        _isLoadingPreview = true;
      });
    }
    try {
      // Short retry on DeviceBusy right after shutter release.
      InstantPreviewData? data;
      const delays = [0, 120, 280];
      for (final ms in delays) {
        if (ms > 0) await Future<void>.delayed(Duration(milliseconds: ms));
        if (!mounted || !widget.controller.isConnected) break;
        if (_pendingLatestItem != null && !_lockedCurrent) {
          // Newer shot already arrived during retry backoff — abort old handle.
          break;
        }
        data = await widget.controller.fetchInstantPreview(item);
        if (data != null && data.jpegBytes.isNotEmpty) break;
      }
      if (mounted && data != null && identical(_displayedItem, item)) {
        _zoomController.value = Matrix4.identity();
        HapticFeedback.selectionClick();
        setState(() {
          _displayedPreview = data;
          _isLoadingPreview = false;
        });
      } else if (mounted) {
        setState(() => _isLoadingPreview = false);
      }
    } finally {
      _fetchInFlight = false;
      final queuedLatest = _pendingLatestItem;
      if (mounted &&
          queuedLatest != null &&
          !_lockedCurrent &&
          !widget.controller.isProcessingTransferQueue) {
        _pendingLatestItem = null;
        unawaited(_loadPreviewForItem(queuedLatest));
      }
    }
  }

  void _toggleLock() {
    setState(() => _lockedCurrent = !_lockedCurrent);
    if (!_lockedCurrent && _pendingLatestItem != null && !_fetchInFlight) {
      final latest = _pendingLatestItem!;
      _pendingLatestItem = null;
      unawaited(_loadPreviewForItem(latest));
    }
  }

  void _handleDoubleTapZoom() {
    final currentScale = _zoomController.value.getMaxScaleOnAxis();
    if (currentScale > 1.35) {
      _zoomController.value = Matrix4.identity();
    } else {
      final tap = _doubleTapLocalPos ?? Offset.zero;
      const scale = 3.0;
      _zoomController.value = Matrix4.identity()
        ..translateByDouble(-tap.dx * (scale - 1), -tap.dy * (scale - 1), 0, 1)
        ..scaleByDouble(scale, scale, 1, 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.controller;
    final item = _displayedItem;
    final preview = _displayedPreview;
    final exifLine = _buildExifCaption(item, preview);
    final isDisconnected = !cam.isConnected;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0D0B),
      body: SafeArea(
        child: Column(
          children: [
            // Top bar
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
              child: Row(
                children: [
                  InkWell(
                    key: const Key('btn_live_review_close'),
                    onTap: () => Navigator.of(context).pop(),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0xFF1A1E1A),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFF2B312B)),
                      ),
                      child: const Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: Color(0xFFF3EDE0),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: isDisconnected
                                    ? const Color(0xFFEF5350)
                                    : (_pausedForTransfer
                                        ? ShutterDropPalette.honey
                                        : const Color(0xFF4ADE80)),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                isDisconnected
                                    ? '相机连接已断开'
                                    : (_pausedForTransfer
                                        ? '后台导片中 · 稍后自动追新'
                                        : '边拍边看${_capturedCountThisSession > 0 ? ' · 本次 $_capturedCountThisSession 张' : ''}'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFFF3EDE0),
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          exifLine,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                            color: Color(0x99F3EDE0),
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  InkWell(
                    key: const Key('btn_live_review_lock_toggle'),
                    onTap: _toggleLock,
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      height: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _lockedCurrent
                            ? ShutterDropPalette.amber.withValues(alpha: 0.22)
                            : const Color(0xFF1A1E1A),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: _lockedCurrent
                              ? ShutterDropPalette.honey
                              : const Color(0xFF2B312B),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _lockedCurrent
                                ? Icons.lock_rounded
                                : Icons.bolt_rounded,
                            size: 14,
                            color: _lockedCurrent
                                ? ShutterDropPalette.honey
                                : const Color(0xCCF3EDE0),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _lockedCurrent ? '已锁定' : '自动追新',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: _lockedCurrent
                                  ? ShutterDropPalette.honey
                                  : const Color(0xFFF3EDE0),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Main focus-inspection viewport
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (preview != null && preview.jpegBytes.isNotEmpty)
                    GestureDetector(
                      onDoubleTapDown: (d) =>
                          _doubleTapLocalPos = d.localPosition,
                      onDoubleTap: _handleDoubleTapZoom,
                      child: InteractiveViewer(
                        transformationController: _zoomController,
                        minScale: 1.0,
                        maxScale: 6.0,
                        child: Center(
                          child: Image.memory(
                            preview.jpegBytes,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                          ),
                        ),
                      ),
                    )
                  else
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 64,
                              height: 64,
                              decoration: BoxDecoration(
                                color: const Color(0xFF151915),
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(
                                  color: const Color(0xFF2B312B),
                                ),
                              ),
                              child: Icon(
                                _isLoadingPreview
                                    ? Icons.downloading_rounded
                                    : Icons.center_focus_strong_outlined,
                                size: 30,
                                color: ShutterDropPalette.honey,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              _isLoadingPreview ? '正在加载高清预览…' : '等待按下相机快门',
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFFF3EDE0),
                              ),
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              '拍摄后 1–2 秒自动弹出高清大图，双击或双指放大可查合焦，随时给模特看屏。',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.55,
                                color: Color(0x99F3EDE0),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (item != null)
                    Positioned(
                      top: 10,
                      left: 16,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xB8121612),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFF2D342D)),
                        ),
                        child: Text(
                          item.filename,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w600,
                            color: Color(0xDDF3EDE0),
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  if (_isLoadingPreview && preview != null)
                    Positioned(
                      top: 10,
                      right: 16,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xCC121612),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: const Color(0xFF2D342D)),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 11,
                              height: 11,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                color: ShutterDropPalette.honey,
                              ),
                            ),
                            SizedBox(width: 6),
                            Text(
                              '新图加载中…',
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xFFF3EDE0),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (_lockedCurrent && _pendingLatestItem != null)
                    Positioned(
                      bottom: 14,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: InkWell(
                          onTap: _toggleLock,
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: ShutterDropPalette.amber,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '有新拍摄（${_pendingLatestItem!.filename}）· 点此切到最新',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF1C1206),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),

            // Bottom action bar: strictly 2 buttons (Wildlight IA quota)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('btn_live_review_guest_drop'),
                      onPressed: item == null || widget.onOpenGuestDrop == null
                          ? null
                          : () {
                              Navigator.of(context).pop();
                              widget.onOpenGuestDrop!([item]);
                            },
                      style: OutlinedButton.styleFrom(
                        backgroundColor: const Color(0xFF1A1E1A),
                        foregroundColor: const Color(0xFFF3EDE0),
                        disabledBackgroundColor: const Color(0xFF141814),
                        disabledForegroundColor: const Color(0x55F3EDE0),
                        side: const BorderSide(color: Color(0x55F3EDE0)),
                        minimumSize: const Size(0, 46),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                      label: const Text('送给路人'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Builder(
                      builder: (context) {
                        final alreadyImported =
                            item != null && cam.isTransferred(item);
                        final activeTask = item == null
                            ? null
                            : cam.tasks
                                .where(
                                  (t) =>
                                      t.item.id == item.id &&
                                      (t.status == TransferStatus.downloading ||
                                          t.status == TransferStatus.queued),
                                )
                                .firstOrNull;
                        final isImportingThis = activeTask != null;
                        final saveLabel = isImportingThis
                            ? '导入中 ${(activeTask.progress * 100).round().clamp(0, 99)}%'
                            : (alreadyImported ? '✓ 已保存原片' : '存原片');
                        final disabled = item == null ||
                            !cam.isConnected ||
                            alreadyImported ||
                            isImportingThis;

                        return WildlightGradientButton(
                          key: const Key('btn_live_review_save_original'),
                          label: saveLabel,
                          icon: Icon(
                            alreadyImported
                                ? Icons.check_rounded
                                : Icons.download_rounded,
                            size: 18,
                          ),
                          tone: WildlightButtonTone.ember,
                          height: 46,
                          onPressed: disabled
                              ? null
                              : () {
                                  cam.enqueueItems([item]);
                                  showWildlightSnackBar(
                                    context,
                                    '已加入原片导入队列：${item.filename}',
                                    bottomMargin: 24,
                                  );
                                },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _buildExifCaption(
    CameraMediaItem? item,
    InstantPreviewData? preview,
  ) {
    if (item == null) {
      return widget.controller.connectionKind == CameraConnectionKind.usb
          ? 'USB-C 有线实时监看 · 双击可 3× 查合焦'
          : 'Wi-Fi 实时监听快门事件 · 双击可 3× 查合焦';
    }
    final exif = preview?.exif ?? item.exif;
    if (exif != null && exif.exposureSummary.isNotEmpty) {
      return exif.exposureSummary;
    }
    return item.filename;
  }
}
