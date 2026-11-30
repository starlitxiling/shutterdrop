import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

/// Applies color matrices or `.cube` 1D/3D LUT presets for both 60fps UI preview
/// and full-quality PNG export/watermark compositing.
abstract final class PhotoFilterEngine {
  static const List<double> _identityMatrix = <double>[
    1, 0, 0, 0, 0,
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 1, 0,
  ];

  /// Linearly interpolates a 4x5 RGBA color matrix from identity using [intensity].
  static List<double> blendColorMatrix(List<double> target, double intensity) {
    final t = intensity.clamp(0.0, 1.0);
    return List<double>.generate(
      20,
      (i) => _identityMatrix[i] + (target[i] - _identityMatrix[i]) * t,
      growable: false,
    );
  }

  /// Fast GPU [ColorFilter] for matrix presets (null for identity or `.cube` LUTs).
  static ColorFilter? buildFastPreviewFilter(
    ColorFilterPreset preset,
    double intensity,
  ) {
    if (preset.colorMatrix == null || intensity <= 0.001) {
      return null;
    }
    return ColorFilter.matrix(blendColorMatrix(preset.colorMatrix!, intensity));
  }

  /// Renders [sourceImageBytes] through [preset] at [intensity] into PNG bytes.
  static Future<Uint8List> renderFilteredPng({
    required Uint8List sourceImageBytes,
    required ColorFilterPreset preset,
    double intensity = 1.0,
    int? maxPreviewWidth,
  }) async {
    final t = intensity.clamp(0.0, 1.0);
    if (preset.isIdentity || t <= 0.001) {
      return sourceImageBytes;
    }

    final decoded = await _decodeUiImage(
      sourceImageBytes,
      targetWidth: maxPreviewWidth,
    );
    try {
      if (preset.lut != null) {
        final rawData =
            await decoded.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (rawData == null) return sourceImageBytes;

        final rgba = Uint8List.fromList(rawData.buffer.asUint8List());
        preset.lut!.applyToRgbaInPlace(rgba, intensity: t);

        final lutImage = await _decodeFromRgba(
          rgba,
          width: decoded.width,
          height: decoded.height,
        );
        try {
          final png =
              await lutImage.toByteData(format: ui.ImageByteFormat.png);
          return png?.buffer.asUint8List() ?? sourceImageBytes;
        } finally {
          lutImage.dispose();
        }
      }

      final matrix = blendColorMatrix(preset.colorMatrix!, t);
      final w = decoded.width.toDouble();
      final h = decoded.height.toDouble();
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
      final outImage = await picture.toImage(w.round(), h.round());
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
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: targetWidth,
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
/// async cached `.cube` 3D LUT rendering, and before/after original compare.
class FilteredPhotoPreview extends StatefulWidget {
  const FilteredPhotoPreview({
    super.key,
    required this.imageBytes,
    required this.preset,
    this.intensity = 1.0,
    this.showOriginal = false,
    this.fit = BoxFit.contain,
    this.borderRadius = BorderRadius.zero,
  });

  final Uint8List imageBytes;
  final ColorFilterPreset preset;
  final double intensity;
  final bool showOriginal;
  final BoxFit fit;
  final BorderRadius borderRadius;

  @override
  State<FilteredPhotoPreview> createState() => _FilteredPhotoPreviewState();
}

class _FilteredPhotoPreviewState extends State<FilteredPhotoPreview> {
  final Map<String, Uint8List> _lutCache = <String, Uint8List>{};
  String? _activeKey;
  bool _isRenderingLut = false;

  String _cacheKeyFor(ColorFilterPreset preset, double intensity) {
    final bucket = (intensity * 20).round();
    return '${preset.id}_$bucket';
  }

  @override
  void initState() {
    super.initState();
    _maybeRenderLut();
  }

  @override
  void didUpdateWidget(covariant FilteredPhotoPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.imageBytes, widget.imageBytes) &&
        oldWidget.imageBytes.length != widget.imageBytes.length) {
      _lutCache.clear();
    }
    if (oldWidget.preset.id != widget.preset.id ||
        (oldWidget.intensity - widget.intensity).abs() > 0.02 ||
        oldWidget.imageBytes != widget.imageBytes) {
      _maybeRenderLut();
    }
  }

  Future<void> _maybeRenderLut() async {
    if (widget.preset.lut == null || widget.intensity <= 0.001) {
      return;
    }
    final key = _cacheKeyFor(widget.preset, widget.intensity);
    _activeKey = key;
    if (_lutCache.containsKey(key)) {
      return;
    }
    if (mounted) {
      setState(() => _isRenderingLut = true);
    }
    final rendered = await PhotoFilterEngine.renderFilteredPng(
      sourceImageBytes: widget.imageBytes,
      preset: widget.preset,
      intensity: widget.intensity,
      maxPreviewWidth: 720,
    );
    if (!mounted) return;
    _lutCache[key] = rendered;
    if (_lutCache.length > 8) {
      _lutCache.remove(_lutCache.keys.first);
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
          fit: widget.fit,
          gaplessPlayback: true,
        ),
      );
    }

    final fastFilter = PhotoFilterEngine.buildFastPreviewFilter(
      widget.preset,
      widget.intensity,
    );
    if (fastFilter != null) {
      return ClipRRect(
        borderRadius: widget.borderRadius,
        child: ColorFiltered(
          colorFilter: fastFilter,
          child: Image.memory(
            widget.imageBytes,
            fit: widget.fit,
            gaplessPlayback: true,
          ),
        ),
      );
    }

    // `.cube` LUT preview
    final key = _cacheKeyFor(widget.preset, widget.intensity);
    final displayBytes = _lutCache[key] ?? widget.imageBytes;
    return ClipRRect(
      borderRadius: widget.borderRadius,
      child: Stack(
        alignment: Alignment.topRight,
        children: [
          Image.memory(
            displayBytes,
            fit: widget.fit,
            gaplessPlayback: true,
          ),
          if (_isRenderingLut)
            Padding(
              padding: const EdgeInsets.all(8),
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
