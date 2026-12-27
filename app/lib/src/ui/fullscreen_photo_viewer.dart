import 'dart:async';
import 'dart:math' as math;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../share/exif_watermark_renderer.dart';
import '../state/camera_session_controller.dart';
import '../state/filter_library_controller.dart';
import '../theme/shutterdrop_theme.dart';
import 'media_preview_dialog.dart';
import 'widgets/optical_craft_widgets.dart';

/// Immersive full-screen photo viewer («全屏看大图») with:
/// - 1.0x–6.0x pinch-to-zoom, pan, and focal double-tap zoom (1.0x <-> 2.8x)
/// - Gesture-safe horizontal [PageView] swiping across [CameraSessionController.filteredMedia]
///   (automatically locks page swipe whenever zoomed >1.02x or multi-touch pinching)
/// - Automatic lazy pagination (`loadMoreMedia()`) & ±1 neighbor high-res prefetch
/// - Single-tap chrome hide/show for 100% unobstructed edge-to-edge viewing
/// - 1-tap Pick (★), Original/Fast-2K Import, Guest Drop, and Darkroom grading transition
class FullscreenPhotoViewer extends StatefulWidget {
  const FullscreenPhotoViewer({
    super.key,
    required this.initialItem,
    required this.controller,
    this.filterController,
    this.onQueuedDownload,
    this.onOpenGuestDrop,
    this.onOpenGuestDropWithWatermark,
    this.photographerCard,
    this.photographerCardEnabled = false,
    this.singleItemOnly = false,
    this.gradedFilterPreset,
    this.gradedFilterIntensity = 1.0,
    this.gradedWatermarkStyle = WatermarkStyle.none,
    this.gradedCrossBrandMatch = true,
  });

  final CameraMediaItem initialItem;
  final CameraSessionController controller;
  final FilterLibraryController? filterController;
  final VoidCallback? onQueuedDownload;
  final ValueChanged<CameraMediaItem>? onOpenGuestDrop;
  final void Function(CameraMediaItem item, WatermarkStyle watermarkStyle)?
      onOpenGuestDropWithWatermark;
  final PhotographerCard? photographerCard;
  final bool photographerCardEnabled;

  /// When `true` (e.g. expanded from inside [MediaPreviewDialog] to inspect
  /// an active graded/watermarked composition), locks to [initialItem] only
  /// and suppresses the recursive "调色 / 画框" button.
  final bool singleItemOnly;
  final ColorFilterPreset? gradedFilterPreset;
  final double gradedFilterIntensity;
  final WatermarkStyle gradedWatermarkStyle;
  final bool gradedCrossBrandMatch;

  static Future<void> show(
    BuildContext context, {
    required CameraMediaItem initialItem,
    required CameraSessionController controller,
    FilterLibraryController? filterController,
    VoidCallback? onQueuedDownload,
    ValueChanged<CameraMediaItem>? onOpenGuestDrop,
    void Function(CameraMediaItem item, WatermarkStyle watermarkStyle)?
        onOpenGuestDropWithWatermark,
    PhotographerCard? photographerCard,
    bool photographerCardEnabled = false,
    bool singleItemOnly = false,
    ColorFilterPreset? gradedFilterPreset,
    double gradedFilterIntensity = 1.0,
    WatermarkStyle gradedWatermarkStyle = WatermarkStyle.none,
    bool gradedCrossBrandMatch = true,
  }) {
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    return Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        opaque: true,
        fullscreenDialog: true,
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (ctx, animation, _) => FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
          child: FullscreenPhotoViewer(
            initialItem: initialItem,
            controller: controller,
            filterController: filterController,
            onQueuedDownload: onQueuedDownload,
            onOpenGuestDrop: onOpenGuestDrop,
            onOpenGuestDropWithWatermark: onOpenGuestDropWithWatermark,
            photographerCard: photographerCard,
            photographerCardEnabled: photographerCardEnabled,
            singleItemOnly: singleItemOnly,
            gradedFilterPreset: gradedFilterPreset,
            gradedFilterIntensity: gradedFilterIntensity,
            gradedWatermarkStyle: gradedWatermarkStyle,
            gradedCrossBrandMatch: gradedCrossBrandMatch,
          ),
        ),
      ),
    );
  }

  @override
  State<FullscreenPhotoViewer> createState() => _FullscreenPhotoViewerState();
}

class _FullscreenPhotoViewerState extends State<FullscreenPhotoViewer> {
  static const int _lazyLoadAheadThreshold = 5;

  late PageController _pageController;
  late bool _useControllerList;
  late int _currentIndex;
  late String _currentItemId;

  bool _chromeVisible = true;
  bool _isCurrentPageLocked = false;
  double _currentPageScale = 1.0;
  VoidCallback? _resetActivePageZoom;

  final Map<String, Future<InstantPreviewData?>> _previewFutures = {};
  final Map<String, InstantPreviewData?> _resolvedPreviews = {};

  @override
  void initState() {
    super.initState();
    final filtered = widget.controller.filteredMedia;
    final idxInFiltered = widget.singleItemOnly
        ? -1
        : filtered.indexWhere((m) => m.id == widget.initialItem.id);
    _useControllerList = idxInFiltered >= 0;
    _currentIndex = _useControllerList ? idxInFiltered : 0;
    _currentItemId = widget.initialItem.id;
    _pageController = PageController(initialPage: _currentIndex);

    final initialItems = _resolveItems();
    _primePreviewAndNeighbors(initialItems, _currentIndex);
    _maybeLoadMore(initialItems, _currentIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  List<CameraMediaItem> _resolveItems() {
    if (!_useControllerList) {
      return <CameraMediaItem>[widget.initialItem];
    }
    final live = widget.controller.filteredMedia;
    if (live.isEmpty) {
      return <CameraMediaItem>[widget.initialItem];
    }
    return live;
  }

  Future<InstantPreviewData?> _obtainPreviewFuture(
    CameraMediaItem item, {
    bool forceRefresh = false,
  }) {
    if (!forceRefresh) {
      final existing = _previewFutures[item.id];
      if (existing != null) return existing;
    }
    final future = widget.controller.fetchInstantPreview(item).then((data) {
      if (mounted && data != null) {
        setState(() {
          _resolvedPreviews[item.id] = data;
        });
      }
      return data;
    });
    _previewFutures[item.id] = future;
    return future;
  }

  void _primePreviewAndNeighbors(List<CameraMediaItem> items, int index) {
    if (items.isEmpty || index < 0 || index >= items.length) return;
    _obtainPreviewFuture(items[index]);
    if (widget.controller.isProcessingTransferQueue) return;
    if (index + 1 < items.length) {
      _obtainPreviewFuture(items[index + 1]);
    }
    if (index - 1 >= 0) {
      _obtainPreviewFuture(items[index - 1]);
    }
  }

  void _maybeLoadMore(List<CameraMediaItem> items, int index) {
    if (!_useControllerList) return;
    final cam = widget.controller;
    if (index >= items.length - _lazyLoadAheadThreshold &&
        cam.hasMoreMedia &&
        !cam.isLoadingMoreMedia &&
        !cam.isLoadingMedia) {
      scheduleMicrotask(() {
        if (mounted &&
            cam.hasMoreMedia &&
            !cam.isLoadingMoreMedia &&
            !cam.isLoadingMedia) {
          unawaited(cam.loadMoreMedia());
        }
      });
    }
  }

  void _handlePageChanged(List<CameraMediaItem> items, int nextIndex) {
    if (nextIndex < 0 || nextIndex >= items.length) return;
    setState(() {
      _currentIndex = nextIndex;
      _currentItemId = items[nextIndex].id;
      _isCurrentPageLocked = false;
      _currentPageScale = 1.0;
      _resetActivePageZoom = null;
    });
    _primePreviewAndNeighbors(items, nextIndex);
    _maybeLoadMore(items, nextIndex);
  }

  void _openDarkroomStudio(BuildContext context, CameraMediaItem item) {
    final flt = widget.filterController;
    if (flt == null) return;
    if (item.mediaKind == MediaKind.video) {
      showWildlightSnackBar(
        context,
        '视频不支持套色与画框，可直接点右下角导入原视频',
        bottomMargin: 24,
      );
      return;
    }
    showDialog<void>(
      context: context,
      useSafeArea: false,
      builder: (_) => MediaPreviewDialog(
        item: item,
        controller: widget.controller,
        filterController: flt,
        onQueuedDownload: widget.onQueuedDownload ?? () {},
        photographerCard: widget.photographerCard,
        photographerCardEnabled: widget.photographerCardEnabled,
        onOpenGuestDrop: widget.onOpenGuestDrop == null
            ? null
            : (mediaItem) {
                Navigator.of(context).pop();
                widget.onOpenGuestDrop!(mediaItem);
              },
        onOpenGuestDropWithWatermark:
            widget.onOpenGuestDropWithWatermark == null
                ? null
                : (mediaItem, style) {
                    Navigator.of(context).pop();
                    widget.onOpenGuestDropWithWatermark!(mediaItem, style);
                  },
      ),
    );
  }

  void _stepPage(int delta, int itemCount) {
    if (_isCurrentPageLocked || itemCount <= 1) return;
    final next = (_currentIndex + delta).clamp(0, itemCount - 1);
    if (next == _currentIndex) return;
    _pageController.animateToPage(
      next,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  String _formatSizeLabel(int sizeBytes) {
    if (sizeBytes <= 0) return '';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.controller;

    return AnimatedBuilder(
      animation: cam,
      builder: (context, _) {
        final items = _resolveItems();
        var safeIndex = _currentIndex.clamp(0, items.length - 1);
        if (items[safeIndex].id != _currentItemId) {
          final relocated = items.indexWhere((m) => m.id == _currentItemId);
          if (relocated >= 0 && relocated != safeIndex) {
            safeIndex = relocated;
            _currentIndex = relocated;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _pageController.hasClients) {
                _pageController.jumpToPage(relocated);
              }
            });
          }
        }
        final currentItem = items[safeIndex];
        final resolvedPreview = _resolvedPreviews[currentItem.id];
        final exif = resolvedPreview?.exif ?? currentItem.exif;
        final sizeLabel = _formatSizeLabel(currentItem.sizeBytes);
        final exposureSummary = exif?.exposureSummary ?? '';
        final metaParts = <String>[
          if (exposureSummary.isNotEmpty) exposureSummary,
          if (sizeLabel.isNotEmpty) sizeLabel,
        ];
        final metaLine = metaParts.join(' · ');

        final isPicked = cam.isPicked(currentItem);
        final isVideo = currentItem.mediaKind == MediaKind.video;
        final isFast2kMode =
            cam.importQualityMode == ImportQualityMode.fast2k && !isVideo;

        final activeTask = cam.tasks
            .where(
              (t) =>
                  t.item.id == currentItem.id &&
                  (t.status == TransferStatus.queued ||
                      t.status == TransferStatus.downloading),
            )
            .firstOrNull;
        final isImportingThis = activeTask != null;
        final alreadyImported = isFast2kMode
            ? (cam.isTransferred(currentItem) ||
                cam.isPreview2kTransferred(currentItem))
            : cam.isTransferred(currentItem);

        final importLabel = isImportingThis
            ? '导入中 ${(activeTask.progress * 100).round().clamp(0, 99)}%'
            : (alreadyImported
                ? '✓ 已导入'
                : (isFast2kMode ? '⚡ 2K 快导' : '导入原片'));

        final counterSuffix =
            _useControllerList && cam.hasMoreMedia ? '+' : '';
        final counterLabel = items.length > 1 || _useControllerList
            ? '${safeIndex + 1} / ${items.length}$counterSuffix'
            : '1 / 1';

        return CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                Navigator.of(context).maybePop(),
            const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                _stepPage(-1, items.length),
            const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                _stepPage(1, items.length),
          },
          child: Focus(
            autofocus: true,
            child: AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle.light,
              child: Scaffold(
                key: const Key('fullscreen_photo_viewer'),
                backgroundColor: const Color(0xFF0B0D0B),
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    // 1. Full-bleed edge-to-edge zoomable PageView stage
                    PageView.builder(
                      key: const Key('fullscreen_photo_page_view'),
                      controller: _pageController,
                      physics: (_isCurrentPageLocked || items.length <= 1)
                          ? const NeverScrollableScrollPhysics()
                          : const BouncingScrollPhysics(
                              parent: PageScrollPhysics(),
                            ),
                      itemCount: items.length,
                      onPageChanged: (idx) => _handlePageChanged(items, idx),
                      itemBuilder: (context, idx) {
                        final pageItem = items[idx];
                        final isActivePage = idx == safeIndex;
                        return _ZoomablePhotoPage(
                          key: ValueKey<String>('zoom_page_${pageItem.id}'),
                          item: pageItem,
                          controller: cam,
                          previewFuture: _obtainPreviewFuture(pageItem),
                          isActivePage: isActivePage,
                          gradedFilterPreset: widget.singleItemOnly
                              ? widget.gradedFilterPreset
                              : null,
                          gradedFilterIntensity: widget.gradedFilterIntensity,
                          gradedWatermarkStyle: widget.singleItemOnly
                              ? widget.gradedWatermarkStyle
                              : WatermarkStyle.none,
                          gradedCrossBrandMatch: widget.gradedCrossBrandMatch,
                          photographerCard: widget.photographerCard,
                          onToggleChrome: () {
                            setState(() => _chromeVisible = !_chromeVisible);
                          },
                          onRetryPreview: () {
                            setState(() {
                              _obtainPreviewFuture(
                                pageItem,
                                forceRefresh: true,
                              );
                            });
                          },
                          onZoomChanged: (isLocked, scale, resetCallback) {
                            if (!isActivePage || !mounted) return;
                            if (_isCurrentPageLocked != isLocked ||
                                (_currentPageScale - scale).abs() >= 0.05 ||
                                _resetActivePageZoom == null) {
                              setState(() {
                                _isCurrentPageLocked = isLocked;
                                _currentPageScale = scale;
                                _resetActivePageZoom = resetCallback;
                              });
                            }
                          },
                        );
                      },
                    ),

                    // 2. Top floating darkroom HUD bar (fades out on single tap)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        ignoring: !_chromeVisible,
                        child: AnimatedOpacity(
                          opacity: _chromeVisible ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOut,
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Color(0xDE0B0D0B),
                                  Color(0x940B0D0B),
                                  Color(0x000B0D0B),
                                ],
                              ),
                            ),
                            child: SafeArea(
                              bottom: false,
                              child: Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(6, 6, 8, 16),
                                child: Row(
                                  children: [
                                    IconButton(
                                      key: const Key('btn_fullscreen_close'),
                                      tooltip: '关闭大图',
                                      onPressed: () =>
                                          Navigator.of(context).pop(),
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        color: Color(0xFFF3EDE0),
                                        size: 22,
                                      ),
                                    ),
                                    Expanded(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  currentItem.filename,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    fontSize: 14.5,
                                                    fontWeight: FontWeight.w700,
                                                    color: Color(0xFFF3EDE0),
                                                    letterSpacing: -0.2,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 1.5,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: currentItem.isRaw
                                                      ? const Color(0x33F59E2D)
                                                      : const Color(0x24FFFFFF),
                                                  borderRadius:
                                                      BorderRadius.circular(5),
                                                ),
                                                child: Text(
                                                  currentItem.formatTag,
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w700,
                                                    color: currentItem.isRaw
                                                        ? ShutterDropPalette
                                                            .honey
                                                        : const Color(
                                                            0xFFD8D3C8),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            metaLine.isEmpty
                                                ? counterLabel
                                                : '$counterLabel · $metaLine',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: Color(0xFFB4AFA4),
                                              fontFeatures: [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      key: const Key('btn_fullscreen_pick'),
                                      tooltip: isPicked ? '取消精选' : '标记精选',
                                      onPressed: () async {
                                        await cam.togglePick(currentItem);
                                        if (mounted) setState(() {});
                                      },
                                      icon: Icon(
                                        isPicked
                                            ? Icons.star_rounded
                                            : Icons.star_border_rounded,
                                        size: 22,
                                        color: isPicked
                                            ? ShutterDropPalette.honey
                                            : const Color(0xFFD8D3C8),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                    // 3. Zoom magnification indicator & 1-tap reset pill when zoomed > 1.05x
                    if (_currentPageScale > 1.05)
                      Positioned(
                        top: MediaQuery.paddingOf(context).top + 62,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          ignoring: !_chromeVisible,
                          child: AnimatedOpacity(
                            opacity: _chromeVisible ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 160),
                            child: Center(
                              child: Material(
                                color: const Color(0xCC181B18),
                                shape: StadiumBorder(
                                  side: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.16),
                                  ),
                                ),
                                child: InkWell(
                                  key: const Key('pill_fullscreen_zoom_reset'),
                                  customBorder: const StadiumBorder(),
                                  onTap: _resetActivePageZoom,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 5,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.zoom_out_map_rounded,
                                          size: 13,
                                          color: ShutterDropPalette.honey,
                                        ),
                                        const SizedBox(width: 5),
                                        Text(
                                          '${_currentPageScale.toStringAsFixed(1)}× · 点击还原',
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: Color(0xFFF3EDE0),
                                            fontFeatures: [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                    // 4. Bottom floating action dock (strictly 1 primary CTA + restrained secondary actions)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        ignoring: !_chromeVisible,
                        child: AnimatedOpacity(
                          opacity: _chromeVisible ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOut,
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Color(0x000B0D0B),
                                  Color(0xBA0B0D0B),
                                  Color(0xEB0B0D0B),
                                ],
                              ),
                            ),
                            child: SafeArea(
                              top: false,
                              child: Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(14, 18, 14, 12),
                                child: Row(
                                  children: [
                                    if (widget.onOpenGuestDrop != null &&
                                        !widget.singleItemOnly) ...[
                                      OutlinedButton.icon(
                                        key: const Key(
                                          'btn_fullscreen_guest_drop',
                                        ),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor:
                                              const Color(0xFFF3EDE0),
                                          backgroundColor:
                                              const Color(0x66161916),
                                          side: BorderSide(
                                            color: Colors.white
                                                .withValues(alpha: 0.18),
                                          ),
                                          minimumSize: const Size(0, 42),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 11,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(11),
                                          ),
                                        ),
                                        onPressed: () {
                                          Navigator.of(context).pop();
                                          widget.onOpenGuestDrop!(currentItem);
                                        },
                                        icon: const Icon(
                                          Icons.qr_code_2_rounded,
                                          size: 17,
                                        ),
                                        label: const Text(
                                          '送图',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                    if (!widget.singleItemOnly &&
                                        widget.filterController != null &&
                                        !isVideo) ...[
                                      OutlinedButton.icon(
                                        key: const Key(
                                          'btn_fullscreen_open_darkroom',
                                        ),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor:
                                              const Color(0xFFF3EDE0),
                                          backgroundColor:
                                              const Color(0x66161916),
                                          side: BorderSide(
                                            color: Colors.white
                                                .withValues(alpha: 0.18),
                                          ),
                                          minimumSize: const Size(0, 42),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(11),
                                          ),
                                        ),
                                        onPressed: () => _openDarkroomStudio(
                                          context,
                                          currentItem,
                                        ),
                                        icon: const Icon(
                                          Icons.auto_awesome_rounded,
                                          size: 16,
                                          color: ShutterDropPalette.honey,
                                        ),
                                        label: const Text(
                                          '调色 / 画框',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                    Expanded(
                                      child: SizedBox(
                                        height: 42,
                                        child: FilledButton(
                                          key: const Key(
                                            'btn_fullscreen_import',
                                          ),
                                          style: FilledButton.styleFrom(
                                            backgroundColor: alreadyImported
                                                ? const Color(0xFF232823)
                                                : ShutterDropPalette.ember,
                                            disabledBackgroundColor:
                                                const Color(0xFF232823),
                                            foregroundColor:
                                                const Color(0xFFFFFAF2),
                                            disabledForegroundColor:
                                                const Color(0xFFA5A096),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                            ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(11),
                                            ),
                                          ),
                                          onPressed: (alreadyImported ||
                                                  isImportingThis)
                                              ? null
                                              : () {
                                                  cam.enqueueItems(
                                                    [currentItem],
                                                    mode: isFast2kMode
                                                        ? ImportQualityMode
                                                            .fast2k
                                                        : ImportQualityMode
                                                            .original,
                                                  );
                                                  widget.onQueuedDownload
                                                      ?.call();
                                                },
                                          child: Text(
                                            importLabel,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w700,
                                              fontFeatures: [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ZoomablePhotoPage extends StatefulWidget {
  const _ZoomablePhotoPage({
    super.key,
    required this.item,
    required this.controller,
    required this.previewFuture,
    required this.isActivePage,
    required this.onToggleChrome,
    required this.onRetryPreview,
    required this.onZoomChanged,
    this.gradedFilterPreset,
    this.gradedFilterIntensity = 1.0,
    this.gradedWatermarkStyle = WatermarkStyle.none,
    this.gradedCrossBrandMatch = true,
    this.photographerCard,
  });

  final CameraMediaItem item;
  final CameraSessionController controller;
  final Future<InstantPreviewData?> previewFuture;
  final bool isActivePage;
  final VoidCallback onToggleChrome;
  final VoidCallback onRetryPreview;
  final void Function(bool isLocked, double scale, VoidCallback resetCallback)
      onZoomChanged;
  final ColorFilterPreset? gradedFilterPreset;
  final double gradedFilterIntensity;
  final WatermarkStyle gradedWatermarkStyle;
  final bool gradedCrossBrandMatch;
  final PhotographerCard? photographerCard;

  @override
  State<_ZoomablePhotoPage> createState() => _ZoomablePhotoPageState();
}

class _ZoomablePhotoPageState extends State<_ZoomablePhotoPage>
    with SingleTickerProviderStateMixin {
  static const double _doubleTapZoomScale = 2.8;
  static const double _lockScaleThreshold = 1.02;

  final TransformationController _zoomController = TransformationController();
  late final AnimationController _animController;
  Animation<Matrix4>? _zoomAnimation;

  Offset? _doubleTapLocalPos;
  int _activePointers = 0;
  double _currentScale = 1.0;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(() {
        final anim = _zoomAnimation;
        if (anim != null) {
          _zoomController.value = anim.value;
        }
      });
    _zoomController.addListener(_onMatrixChanged);
  }

  @override
  void didUpdateWidget(covariant _ZoomablePhotoPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActivePage && !widget.isActivePage && _currentScale > 1.0) {
      _animController.stop();
      _zoomController.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _zoomController.removeListener(_onMatrixChanged);
    _animController.dispose();
    _zoomController.dispose();
    super.dispose();
  }

  void _onMatrixChanged() {
    final nextScale = _zoomController.value.getMaxScaleOnAxis();
    final wasPanEnabled = _currentScale > 1.01;
    final nowPanEnabled = nextScale > 1.01;
    _currentScale = nextScale;
    if (wasPanEnabled != nowPanEnabled && mounted) {
      setState(() {});
    }
    _reportLockState();
  }

  void _reportLockState() {
    if (!widget.isActivePage) return;
    final locked =
        _currentScale > _lockScaleThreshold || _activePointers >= 2;
    widget.onZoomChanged(locked, _currentScale, _animateResetZoom);
  }

  void _animateToMatrix(Matrix4 target) {
    _animController.stop();
    _zoomAnimation = Matrix4Tween(
      begin: _zoomController.value,
      end: target,
    ).animate(
      CurvedAnimation(parent: _animController, curve: Curves.easeOutCubic),
    );
    _animController.forward(from: 0.0);
  }

  void _animateResetZoom() {
    _animateToMatrix(Matrix4.identity());
  }

  void _handleDoubleTap(Size viewportSize) {
    if (_currentScale > 1.15) {
      _animateResetZoom();
      return;
    }
    final center = Offset(viewportSize.width / 2, viewportSize.height / 2);
    final tap = _doubleTapLocalPos ?? center;
    const scale = _doubleTapZoomScale;
    final maxDx = (scale - 1.0) * viewportSize.width;
    final maxDy = (scale - 1.0) * viewportSize.height;
    final dx = (-tap.dx * (scale - 1.0)).clamp(-maxDx, 0.0);
    final dy = (-tap.dy * (scale - 1.0)).clamp(-maxDy, 0.0);
    final target = Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
    _animateToMatrix(target);
  }

  @override
  Widget build(BuildContext context) {
    final cachedThumb = widget.controller.cachedThumbnail(widget.item.id);
    final isVideo = widget.item.mediaKind == MediaKind.video;

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportSize = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 360,
          constraints.maxHeight.isFinite ? constraints.maxHeight : 800,
        );

        return FutureBuilder<InstantPreviewData?>(
          future: widget.previewFuture,
          builder: (context, snap) {
            final preview = snap.data;
            final hasHiRes = preview != null && preview.jpegBytes.isNotEmpty;
            final displayBytes = hasHiRes
                ? preview.jpegBytes
                : (cachedThumb != null && cachedThumb.isNotEmpty
                    ? cachedThumb
                    : null);
            final isWaiting =
                snap.connectionState == ConnectionState.waiting;

            if (displayBytes == null) {
              if (isWaiting) {
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onToggleChrome,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: const [
                        SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: ShutterDropPalette.honey,
                          ),
                        ),
                        SizedBox(height: 12),
                        Text(
                          '正在加载高清大图…',
                          style: TextStyle(
                            fontSize: 13,
                            color: Color(0xFFB4AFA4),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              final disconnected = !widget.controller.isConnected;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onToggleChrome,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          disconnected
                              ? Icons.link_off_rounded
                              : (isVideo
                                  ? Icons.videocam_outlined
                                  : Icons.broken_image_outlined),
                          size: 38,
                          color: const Color(0xFF8C877D),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          disconnected
                              ? '相机连接已断开，无法加载高清大图'
                              : (isVideo
                                  ? '该视频暂无内嵌预览帧，可点下方「存原片」导入观看'
                                  : '该文件暂无内嵌高清预览，可直接导入原片'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 13.5,
                            height: 1.5,
                            color: Color(0xFFC8C3B8),
                          ),
                        ),
                        if (!isVideo) ...[
                          const SizedBox(height: 14),
                          OutlinedButton.icon(
                            key: const Key('btn_fullscreen_retry_preview'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFFF3EDE0),
                              side: BorderSide(
                                color: Colors.white.withValues(alpha: 0.22),
                              ),
                            ),
                            onPressed: widget.onRetryPreview,
                            icon: const Icon(Icons.refresh_rounded, size: 16),
                            label: const Text('重试加载'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            }

            final hasGradedOverlay = (widget.gradedFilterPreset != null &&
                    !widget.gradedFilterPreset!.isIdentity) ||
                widget.gradedWatermarkStyle != WatermarkStyle.none;

            return Stack(
              fit: StackFit.expand,
              children: [
                Listener(
                  onPointerDown: (_) {
                    _activePointers++;
                    _reportLockState();
                  },
                  onPointerUp: (_) {
                    _activePointers = math.max(0, _activePointers - 1);
                    _reportLockState();
                  },
                  onPointerCancel: (_) {
                    _activePointers = math.max(0, _activePointers - 1);
                    _reportLockState();
                  },
                  child: GestureDetector(
                    key: Key('fullscreen_gesture_${widget.item.id}'),
                    behavior: HitTestBehavior.opaque,
                    excludeFromSemantics: true,
                    onTap: widget.onToggleChrome,
                    onDoubleTapDown: (d) =>
                        _doubleTapLocalPos = d.localPosition,
                    onDoubleTap: () => _handleDoubleTap(viewportSize),
                    child: InteractiveViewer(
                      key: Key('fullscreen_iv_${widget.item.id}'),
                      transformationController: _zoomController,
                      minScale: 1.0,
                      maxScale: 6.0,
                      panEnabled: _currentScale > 1.01,
                      scaleEnabled: true,
                      child: SizedBox(
                        width: viewportSize.width,
                        height: viewportSize.height,
                        child: Center(
                          child: hasGradedOverlay
                              ? FittedBox(
                                  fit: BoxFit.contain,
                                  child: SizedBox(
                                    width: viewportSize.width,
                                    child: WatermarkPreviewFrame(
                                      imageBytes: displayBytes,
                                      style: widget.gradedWatermarkStyle,
                                      brand: widget.controller.activeBrand,
                                      filename: widget.item.filename,
                                      exif: preview?.exif ?? widget.item.exif,
                                      filterPreset: widget.gradedFilterPreset ??
                                          BuiltInFilterPresets.original,
                                      filterIntensity:
                                          widget.gradedFilterIntensity,
                                      crossBrandMatch:
                                          widget.gradedCrossBrandMatch,
                                      photographerCard: widget.photographerCard,
                                    ),
                                  ),
                                )
                              : Image.memory(
                                  displayBytes,
                                  width: viewportSize.width,
                                  height: viewportSize.height,
                                  fit: BoxFit.contain,
                                  gaplessPlayback: true,
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (isWaiting && !hasHiRes)
                  Positioned(
                    bottom: MediaQuery.paddingOf(context).bottom + 72,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xBF141714),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: const [
                              SizedBox(
                                width: 11,
                                height: 11,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.6,
                                  color: ShutterDropPalette.honey,
                                ),
                              ),
                              SizedBox(width: 6),
                              Text(
                                '正在加载高清原图预览…',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Color(0xFFD8D3C8),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}
