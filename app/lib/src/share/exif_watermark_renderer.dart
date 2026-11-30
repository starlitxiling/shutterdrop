import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import 'photo_filter_engine.dart';

enum WatermarkStyle {
  classicWhite('经典白边', '画廊留白框'),
  darkFilm('暗黑胶片', '哈苏/徕卡风'),
  minimalBadge('极简角标', '通透参数角标'),
  none('无水印原图', '直接导出');

  const WatermarkStyle(this.label, this.subtitle);

  final String label;
  final String subtitle;
}

abstract final class ExifWatermarkRenderer {
  /// Renders an image + optional color filter/`.cube` LUT + EXIF watermark frame
  /// into real PNG bytes via `dart:ui` so exported photos can be saved directly
  /// to Gallery, shared to WeChat/RedNote, or served via Guest Drop.
  static Future<Uint8List> renderCompositePng({
    required Uint8List sourceImageBytes,
    required WatermarkStyle style,
    required CameraBrand brand,
    required String filename,
    CameraExifInfo? exif,
    ColorFilterPreset? filterPreset,
    double filterIntensity = 1.0,
    bool crossBrandMatch = true,
  }) async {
    var workingBytes = sourceImageBytes;
    if (filterPreset != null &&
        !filterPreset.isIdentity &&
        filterIntensity > 0.001) {
      workingBytes = await PhotoFilterEngine.renderFilteredPng(
        sourceImageBytes: sourceImageBytes,
        preset: filterPreset,
        intensity: filterIntensity,
        sourceCameraBrand: brand,
        crossBrandMatch: crossBrandMatch,
      );
    }

    if (style == WatermarkStyle.none) {
      return workingBytes;
    }

    final decoded = await _decodeUiImage(workingBytes);
    final imgW = decoded.width.toDouble();
    final imgH = decoded.height.toDouble();
    final brandColor = Color(brand.accentHex);
    final modelTitle = _resolveModelTitle(brand, exif);
    final paramsLine = _resolveParamsLine(exif, filename);
    final brandTag = brand.englishName;

    final double outW;
    final double outH;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    switch (style) {
      case WatermarkStyle.classicWhite:
        final pad = (imgW * 0.045).clamp(16.0, 48.0);
        final footerH = (imgH * 0.24).clamp(64.0, 140.0);
        outW = imgW + pad * 2;
        outH = imgH + pad + footerH;

        canvas.drawRect(
          Rect.fromLTWH(0, 0, outW, outH),
          Paint()..color = const Color(0xFFFAFAFC),
        );
        canvas.drawImageRect(
          decoded,
          Rect.fromLTWH(0, 0, imgW, imgH),
          Rect.fromLTWH(pad, pad, imgW, imgH),
          Paint()..filterQuality = FilterQuality.high,
        );

        final footerTop = pad + imgH;
        canvas.drawCircle(
          Offset(pad + 6, footerTop + footerH * 0.42),
          5,
          Paint()..color = brandColor,
        );
        _paintText(
          canvas,
          modelTitle,
          Offset(pad + 18, footerTop + footerH * 0.24),
          color: const Color(0xFF111827),
          fontSize: (footerH * 0.24).clamp(13.0, 22.0),
          fontWeight: FontWeight.w700,
          maxWidth: imgW * 0.56,
        );
        _paintText(
          canvas,
          paramsLine,
          Offset(pad + 18, footerTop + footerH * 0.56),
          color: const Color(0xFF6B7280),
          fontSize: (footerH * 0.17).clamp(10.0, 15.0),
          fontWeight: FontWeight.w500,
          maxWidth: imgW * 0.68,
        );
        _paintText(
          canvas,
          brandTag,
          Offset(outW - pad - 120, footerTop + footerH * 0.35),
          color: const Color(0xFF111827),
          fontSize: (footerH * 0.20).clamp(11.0, 18.0),
          fontWeight: FontWeight.w800,
          maxWidth: 120,
          align: TextAlign.right,
        );

      case WatermarkStyle.darkFilm:
        final pad = (imgW * 0.03).clamp(12.0, 32.0);
        final footerH = (imgH * 0.22).clamp(60.0, 130.0);
        outW = imgW + pad * 2;
        outH = imgH + pad + footerH;

        canvas.drawRect(
          Rect.fromLTWH(0, 0, outW, outH),
          Paint()..color = const Color(0xFF0E1015),
        );
        canvas.drawImageRect(
          decoded,
          Rect.fromLTWH(0, 0, imgW, imgH),
          Rect.fromLTWH(pad, pad, imgW, imgH),
          Paint()..filterQuality = FilterQuality.high,
        );

        final footerTop = pad + imgH;
        canvas.drawRect(
          Rect.fromLTWH(pad, footerTop + footerH * 0.24, 4, footerH * 0.52),
          Paint()..color = brandColor,
        );
        _paintText(
          canvas,
          modelTitle,
          Offset(pad + 14, footerTop + footerH * 0.22),
          color: const Color(0xFFF9FAFB),
          fontSize: (footerH * 0.23).clamp(12.0, 21.0),
          fontWeight: FontWeight.w700,
          maxWidth: imgW * 0.62,
        );
        _paintText(
          canvas,
          paramsLine,
          Offset(pad + 14, footerTop + footerH * 0.55),
          color: const Color(0xFF9CA3AF),
          fontSize: (footerH * 0.16).clamp(10.0, 14.0),
          fontWeight: FontWeight.w500,
          maxWidth: imgW * 0.72,
        );
        _paintText(
          canvas,
          'SHUTTERDROP',
          Offset(outW - pad - 120, footerTop + footerH * 0.36),
          color: brandColor,
          fontSize: (footerH * 0.15).clamp(9.0, 14.0),
          fontWeight: FontWeight.w700,
          maxWidth: 120,
          align: TextAlign.right,
        );

      case WatermarkStyle.minimalBadge:
        outW = imgW;
        outH = imgH;
        canvas.drawImageRect(
          decoded,
          Rect.fromLTWH(0, 0, imgW, imgH),
          Rect.fromLTWH(0, 0, imgW, imgH),
          Paint()..filterQuality = FilterQuality.high,
        );
        final barH = (imgH * 0.16).clamp(36.0, 64.0);
        canvas.drawRect(
          Rect.fromLTWH(0, imgH - barH, imgW, barH),
          Paint()..color = const Color(0xAA0B0D12),
        );
        canvas.drawCircle(
          Offset(16, imgH - barH / 2),
          4.5,
          Paint()..color = brandColor,
        );
        _paintText(
          canvas,
          '$modelTitle  ·  $paramsLine',
          Offset(28, imgH - barH * 0.68),
          color: const Color(0xFFF9FAFB),
          fontSize: (barH * 0.32).clamp(10.0, 15.0),
          fontWeight: FontWeight.w600,
          maxWidth: imgW - 44,
        );

      case WatermarkStyle.none:
        return workingBytes;
    }

    final picture = recorder.endRecording();
    final outImage = await picture.toImage(outW.round(), outH.round());
    final byteData = await outImage.toByteData(format: ui.ImageByteFormat.png);
    decoded.dispose();
    outImage.dispose();
    if (byteData == null) {
      return workingBytes;
    }
    return byteData.buffer.asUint8List();
  }

  static Future<ui.Image> _decodeUiImage(Uint8List bytes) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromList(bytes, completer.complete);
    return completer.future;
  }

  static void _paintText(
    Canvas canvas,
    String text,
    Offset offset, {
    required Color color,
    required double fontSize,
    required FontWeight fontWeight,
    required double maxWidth,
    TextAlign align = TextAlign.left,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: fontSize,
          fontWeight: fontWeight,
          letterSpacing: 0.3,
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: align,
      maxLines: 1,
      ellipsis: '…',
    )..layout(minWidth: align == TextAlign.right ? maxWidth : 0, maxWidth: maxWidth);
    painter.paint(canvas, offset);
  }

  static String _resolveModelTitle(CameraBrand brand, CameraExifInfo? exif) {
    if (exif?.model != null && exif!.model!.isNotEmpty) {
      return exif.model!;
    }
    return brand.displayName;
  }

  static String _resolveParamsLine(CameraExifInfo? exif, String filename) {
    if (exif != null && exif.exposureSummary.isNotEmpty) {
      return exif.exposureSummary;
    }
    return '$filename · ShutterDrop';
  }
}

/// Live 60fps preview frame widget mirroring [ExifWatermarkRenderer] presets.
class WatermarkPreviewFrame extends StatelessWidget {
  const WatermarkPreviewFrame({
    super.key,
    required this.imageBytes,
    required this.style,
    required this.brand,
    required this.filename,
    this.exif,
    this.filterPreset,
    this.filterIntensity = 1.0,
    this.showOriginal = false,
    this.crossBrandMatch = true,
  });

  final Uint8List imageBytes;
  final WatermarkStyle style;
  final CameraBrand brand;
  final String filename;
  final CameraExifInfo? exif;
  final ColorFilterPreset? filterPreset;
  final double filterIntensity;
  final bool showOriginal;
  final bool crossBrandMatch;

  @override
  Widget build(BuildContext context) {
    final brandColor = Color(brand.accentHex);
    final modelTitle = ExifWatermarkRenderer._resolveModelTitle(brand, exif);
    final paramsLine = ExifWatermarkRenderer._resolveParamsLine(exif, filename);

    final effectivePreset = filterPreset ?? BuiltInFilterPresets.original;
    final photo = FilteredPhotoPreview(
      imageBytes: imageBytes,
      preset: effectivePreset,
      intensity: filterIntensity,
      showOriginal: showOriginal,
      sourceCameraBrand: brand,
      crossBrandMatch: crossBrandMatch,
      fit: BoxFit.contain,
      borderRadius: BorderRadius.circular(style == WatermarkStyle.none ? 12 : 4),
    );

    switch (style) {
      case WatermarkStyle.none:
        return photo;

      case WatermarkStyle.minimalBadge:
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            alignment: Alignment.bottomLeft,
            children: [
              photo,
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                color: const Color(0xBB0B0D12),
                child: Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: brandColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        '$modelTitle · $paramsLine',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFF9FAFB),
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );

      case WatermarkStyle.classicWhite:
      case WatermarkStyle.darkFilm:
        final isWhite = style == WatermarkStyle.classicWhite;
        final bg = isWhite ? const Color(0xFFFAFAFC) : const Color(0xFF0E1015);
        final fg = isWhite ? const Color(0xFF111827) : const Color(0xFFF9FAFB);
        final sub = isWhite ? const Color(0xFF6B7280) : const Color(0xFF9CA3AF);
        return Container(
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white12),
          ),
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              photo,
              const SizedBox(height: 10),
              Row(
                children: [
                  Container(
                    width: 4,
                    height: 26,
                    decoration: BoxDecoration(
                      color: brandColor,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          modelTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: fg,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          paramsLine,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: sub,
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    isWhite ? brand.englishName : 'SHUTTERDROP',
                    style: TextStyle(
                      color: isWhite ? fg : brandColor,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.9,
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
    }
  }
}
