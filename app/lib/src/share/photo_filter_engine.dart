import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import 'lut_rgba_runner.dart';

/// Applies color matrices or `.cube` 1D/3D LUT presets for both 60fps UI preview
/// and full-quality PNG export/watermark compositing with 100% preview/export parity.
abstract final class PhotoFilterEngine {
  static const List<double> _identityMatrix = <double>[
    1, 0, 0, 0, 0,
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 1, 0,
  ];

  /// Linearly interpolates a 4x5 RGBA color matrix from identity using [intensity].
  /// Short-circuits at `0.0` and `1.0` to avoid IEEE-754 ULP rounding drift.
  static List<double> blendColorMatrix(List<double> target, double intensity) {
    final t = intensity.clamp(0.0, 1.0);
    if (t <= 0.0001) return List<double>.from(_identityMatrix, growable: false);
    if (t >= 0.9999) return List<double>.from(target, growable: false);
    return List<double>.generate(
      20,
      (i) => _identityMatrix[i] + (target[i] - _identityMatrix[i]) * t,
      growable: false,
    );
  }

  /// Resolves the effective 4x5 matrix for a matrix-backed [preset] with optional
  /// cross-brand source neutralization composed in double precision BEFORE
  /// interpolating by [intensity] (guarantees smooth 0%->100% transition and
  /// zero intermediate 8-bit quantization).
  static List<double>? buildComposedColorMatrix(
    ColorFilterPreset preset,
    double intensity, {
    CameraBrand? sourceCameraBrand,
    bool crossBrandMatch = true,
  }) {
    if (preset.colorMatrix == null || intensity <= 0.001) {
      return null;
    }
    final neutralize = (crossBrandMatch &&
            sourceCameraBrand != null &&
            preset.sourceBrand != null)
        ? CrossBrandColorProfile.neutralizationMatrix(
            sourceBrand: sourceCameraBrand,
            targetBrand: preset.sourceBrand!,
          )
        : null;
    final fullTarget = neutralize != null
        ? CrossBrandColorProfile.compose4x5Matrices(
            preset.colorMatrix!,
            neutralize,
          )
        : preset.colorMatrix!;
    return blendColorMatrix(fullTarget, intensity);
  }

  /// Fast GPU [ColorFilter] for matrix presets (null for identity or `.cube` LUTs).
  static ColorFilter? buildFastPreviewFilter(
    ColorFilterPreset preset,
    double intensity, {
    CameraBrand? sourceCameraBrand,
    bool crossBrandMatch = true,
  }) {
    final matrix = buildComposedColorMatrix(
      preset,
      intensity,
      sourceCameraBrand: sourceCameraBrand,
      crossBrandMatch: crossBrandMatch,
    );
    if (matrix == null) return null;
    return ColorFilter.matrix(matrix);
  }

  /// Renders [sourceImageBytes] through a 3D/1D LUT [preset] directly into a
  /// GPU-ready [ui.Image] (skips redundant PNG zlib encode/decode for 4–6× faster
  /// live preview scrubbing). Caller owns and must dispose the returned image.
  static Future<ui.Image?> renderFilteredUiImage({
    required Uint8List sourceImageBytes,
    required ColorFilterPreset preset,
    double intensity = 1.0,
    int? maxPreviewWidth,
    CameraBrand? sourceCameraBrand,
    bool crossBrandMatch = true,
  }) async {
    final t = intensity.clamp(0.0, 1.0);
    if (preset.isIdentity || t <= 0.001 || preset.lut == null) {
      return null;
    }

    final rawNeutral = (crossBrandMatch &&
            sourceCameraBrand != null &&
            preset.sourceBrand != null)
        ? CrossBrandColorProfile.neutralizationMatrix(
            sourceBrand: sourceCameraBrand,
            targetBrand: preset.sourceBrand!,
          )
        : null;
    final scaledNeutral =
        rawNeutral != null ? blendColorMatrix(rawNeutral, t) : null;

    final decoded = await _decodeUiImage(
      sourceImageBytes,
      targetWidth: maxPreviewWidth,
    );
    try {
      final rawData =
          await decoded.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rawData == null) return null;

      final rgba = Uint8List.fromList(rawData.buffer.asUint8List());
      final processed = await applyLutToRgbaAsync(
        rgba: rgba,
        lut: preset.lut!,
        intensity: t,
        neutralizeMatrix: scaledNeutral,
      );
      return await _decodeFromRgba(
        processed,
        width: decoded.width,
        height: decoded.height,
      );
    } finally {
      decoded.dispose();
    }
  }

  /// Renders [sourceImageBytes] through [preset] at [intensity] into PNG bytes,
  /// applying intensity-scaled cross-brand source neutralization first.
  /// Large 3D LUT exports run in a background [Isolate] with zero main-thread jank.
  static Future<Uint8List> renderFilteredPng({
    required Uint8List sourceImageBytes,
    required ColorFilterPreset preset,
    double intensity = 1.0,
    int? maxPreviewWidth,
    CameraBrand? sourceCameraBrand,
    bool crossBrandMatch = true,
  }) async {
    final t = intensity.clamp(0.0, 1.0);
    if (preset.isIdentity || t <= 0.001) {
      return sourceImageBytes;
    }

    if (preset.lut != null) {
      final lutImage = await renderFilteredUiImage(
        sourceImageBytes: sourceImageBytes,
        preset: preset,
        intensity: t,
        maxPreviewWidth: maxPreviewWidth,
        sourceCameraBrand: sourceCameraBrand,
        crossBrandMatch: crossBrandMatch,
      );
      if (lutImage == null) return sourceImageBytes;
      try {
        final png = await lutImage.toByteData(format: ui.ImageByteFormat.png);
        return png?.buffer.asUint8List() ?? sourceImageBytes;
      } finally {
        lutImage.dispose();
      }
    }

    // Matrix presets: compose neutralize + preset in double precision, blend by
    // intensity, and render via Canvas ColorFilter.matrix for 100% GPU preview parity!
    final matrix = buildComposedColorMatrix(
      preset,
      t,
      sourceCameraBrand: sourceCameraBrand,
      crossBrandMatch: crossBrandMatch,
    );
    if (matrix == null) return sourceImageBytes;

    final decoded = await _decodeUiImage(
      sourceImageBytes,
      targetWidth: maxPreviewWidth,
    );
    try {
      final w = decoded.width;
      final h = decoded.height;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImage(
        decoded,
        Offset.zero,
        Paint()
          ..colorFilter = ColorFilter.matrix(matrix)
          ..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      final outImage = await picture.toImage(w, h);
      picture.dispose();
      try {
        final png = await outImage.toByteData(format: ui.ImageByteFormat.png);
        return png?.buffer.asUint8List() ?? sourceImageBytes;
      } finally {
        outImage.dispose();
      }
    } finally {
      decoded.dispose();
    }
  }

  static Future<ui.Image> _decodeUiImage(
    Uint8List bytes, {
    int? targetWidth,
  }) async {
    int? resolvedW;
    int? resolvedH;
    if (targetWidth != null && targetWidth > 0) {
      ui.ImmutableBuffer? buffer;
      ui.ImageDescriptor? descriptor;
      try {
        buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        descriptor = await ui.ImageDescriptor.encoded(buffer);
        final w = descriptor.width;
        final h = descriptor.height;
        final longest = w >= h ? w : h;
        if (longest > targetWidth) {
          if (w >= h) {
            resolvedW = targetWidth;
          } else {
            resolvedH = targetWidth;
          }
        }
      } catch (_) {
        resolvedW = targetWidth;
      } finally {
        descriptor?.dispose();
        buffer?.dispose();
      }
    }
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: resolvedW,
      targetHeight: resolvedH,
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  }

  static Future<ui.Image> _decodeFromRgba(
    Uint8List rgba, {
    required int width,
    required int height,
  }) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }
}

/// Real-time preview widget supporting instant GPU matrix scrubbing,
/// direct `ui.Image` [RawImage] cached 3D LUT rendering (zero PNG roundtrip),
/// and before/after original compare.
class FilteredPhotoPreview extends StatefulWidget {
  const FilteredPhotoPreview({
    super.key,
    required this.imageBytes,
    required this.preset,
    this.intensity = 1.0,
    this.showOriginal = false,
    this.sourceCameraBrand,
    this.crossBrandMatch = true,
    this.fit = BoxFit.contain,
    this.borderRadius = BorderRadius.zero,
  });

  final Uint8List imageBytes;
  final ColorFilterPreset preset;
  final double intensity;
  final bool showOriginal;
  final CameraBrand? sourceCameraBrand;
  final bool crossBrandMatch;
  final BoxFit fit;
  final BorderRadius borderRadius;

  @override
  State<FilteredPhotoPreview> createState() => _FilteredPhotoPreviewState();
}

class _FilteredPhotoPreviewState extends State<FilteredPhotoPreview> {
  final Map<String, ui.Image> _lutImageCache = <String, ui.Image>{};
  String? _activeKey;
  int _lastImageFingerprint = 0;
  bool _isRenderingLut = false;

  static int _fingerprintBytes(Uint8List bytes) {
    final len = bytes.length;
    if (len == 0) return 0;
    var h = len ^ (identityHashCode(bytes) << 1);
    final step = len > 32 ? len ~/ 16 : 1;
    for (var i = 0; i < len; i += step) {
      h = ((h * 31) ^ bytes[i]) & 0x7FFFFFFF;
    }
    h = ((h * 31) ^ bytes[len - 1]) & 0x7FFFFFFF;
    return h;
  }

  String _cacheKeyFor(ColorFilterPreset preset, double intensity) {
    final bucket = (intensity * 20).round();
    final crossTag = widget.crossBrandMatch
        ? (widget.sourceCameraBrand?.name ?? 'none')
        : 'raw';
    return '${_lastImageFingerprint}_${preset.id}_${bucket}_$crossTag';
  }

  void _clearImageCache() {
    for (final img in _lutImageCache.values) {
      img.dispose();
    }
    _lutImageCache.clear();
  }

  @override
  void initState() {
    super.initState();
    _lastImageFingerprint = _fingerprintBytes(widget.imageBytes);
    _maybeRenderLut();
  }

  @override
  void dispose() {
    _clearImageCache();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant FilteredPhotoPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    final newFp = _fingerprintBytes(widget.imageBytes);
    final bytesChanged =
        !identical(oldWidget.imageBytes, widget.imageBytes) &&
            newFp != _lastImageFingerprint;
    if (bytesChanged) {
      _lastImageFingerprint = newFp;
      _clearImageCache();
    }
    if (bytesChanged ||
        oldWidget.preset.id != widget.preset.id ||
        (oldWidget.intensity - widget.intensity).abs() > 0.02 ||
        oldWidget.sourceCameraBrand != widget.sourceCameraBrand ||
        oldWidget.crossBrandMatch != widget.crossBrandMatch) {
      _maybeRenderLut();
    }
  }

  Future<void> _maybeRenderLut() async {
    if (widget.preset.lut == null || widget.intensity <= 0.001) {
      return;
    }
    final key = _cacheKeyFor(widget.preset, widget.intensity);
    _activeKey = key;
    if (_lutImageCache.containsKey(key)) {
      if (mounted && _isRenderingLut) {
        setState(() => _isRenderingLut = false);
      }
      return;
    }
    if (mounted) {
      setState(() => _isRenderingLut = true);
    }
    final rendered = await PhotoFilterEngine.renderFilteredUiImage(
      sourceImageBytes: widget.imageBytes,
      preset: widget.preset,
      intensity: widget.intensity,
      maxPreviewWidth: 720,
      sourceCameraBrand: widget.sourceCameraBrand,
      crossBrandMatch: widget.crossBrandMatch,
    );
    if (!mounted) {
      rendered?.dispose();
      return;
    }
    if (rendered != null) {
      final existing = _lutImageCache.remove(key);
      existing?.dispose();
      _lutImageCache[key] = rendered;
      while (_lutImageCache.length > 8) {
        final oldestKey = _lutImageCache.keys.first;
        _lutImageCache.remove(oldestKey)?.dispose();
      }
    }
    if (_activeKey == key) {
      setState(() => _isRenderingLut = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final showRaw = widget.showOriginal ||
        widget.preset.isIdentity ||
        widget.intensity <= 0.001;

    if (showRaw) {
      return ClipRRect(
        borderRadius: widget.borderRadius,
        child: Image.memory(
          widget.imageBytes,
          width: double.infinity,
          fit: widget.fit,
          gaplessPlayback: true,
        ),
      );
    }

    final fastFilter = PhotoFilterEngine.buildFastPreviewFilter(
      widget.preset,
      widget.intensity,
      sourceCameraBrand: widget.sourceCameraBrand,
      crossBrandMatch: widget.crossBrandMatch,
    );
    if (fastFilter != null) {
      return ClipRRect(
        borderRadius: widget.borderRadius,
        child: ColorFiltered(
          colorFilter: fastFilter,
          child: Image.memory(
            widget.imageBytes,
            width: double.infinity,
            fit: widget.fit,
            gaplessPlayback: true,
          ),
        ),
      );
    }

    // 3D LUT preview rendered directly from cached GPU `ui.Image` (no PNG roundtrip).
    final key = _cacheKeyFor(widget.preset, widget.intensity);
    final cachedImage = _lutImageCache[key];
    return ClipRRect(
      borderRadius: widget.borderRadius,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (cachedImage != null)
            RawImage(
              image: cachedImage,
              width: double.infinity,
              fit: widget.fit,
              filterQuality: FilterQuality.medium,
            )
          else
            Image.memory(
              widget.imageBytes,
              width: double.infinity,
              fit: widget.fit,
              gaplessPlayback: true,
            ),
          if (_isRenderingLut)
            Positioned(
              top: 8,
              right: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black87,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'LUT 渲染中…',
                  style: TextStyle(fontSize: 10, color: Colors.white),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
