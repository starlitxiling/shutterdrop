import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import 'photo_filter_engine.dart';

enum WatermarkStyle {
  none('无水印', '原图直出'),
  nikonOfficial('尼康官方', '尼康黄标画框'),
  classicWhite('经典白边', '画廊留白框'),
  darkFilm('暗黑胶片', '哈苏/徕卡风'),
  minimalBadge('极简角标', '通透参数角标');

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
    PhotographerCard? photographerCard,
    int? maxEdge,
  }) async {
    final hasFilter = filterPreset != null &&
        !filterPreset.isIdentity &&
        filterIntensity > 0.001;

    if (style == WatermarkStyle.none) {
      if (!hasFilter) {
        return sourceImageBytes;
      }
      return PhotoFilterEngine.renderFilteredPng(
        sourceImageBytes: sourceImageBytes,
        preset: filterPreset,
        intensity: filterIntensity,
        maxPreviewWidth: maxEdge,
        sourceCameraBrand: brand,
        crossBrandMatch: crossBrandMatch,
      );
    }

    // Render filter directly into a GPU `ui.Image` when both filter and
    // watermark frame are enabled, skipping the intermediate ~20 MB PNG encode
    // and decode round-trip.
    ui.Image? filteredImage;
    if (hasFilter) {
      filteredImage = await PhotoFilterEngine.renderFilteredUiImage(
        sourceImageBytes: sourceImageBytes,
        preset: filterPreset,
        intensity: filterIntensity,
        maxPreviewWidth: maxEdge,
        sourceCameraBrand: brand,
        crossBrandMatch: crossBrandMatch,
      );
    }

    final decoded =
        filteredImage ?? await _decodeUiImage(sourceImageBytes, maxEdge: maxEdge);
    ui.Picture? picture;
    ui.Image? outImage;
    try {
      final imgW = decoded.width.toDouble();
      final imgH = decoded.height.toDouble();
      final brandColor = Color(brand.accentHex);
      final modelTitle = _resolveModelTitle(brand, exif);
      final paramsLine = _resolveParamsLine(exif, filename);
      final brandTag = brand.englishName;
      final creditText = (photographerCard != null &&
              photographerCard.enabled &&
              photographerCard.stampOnWatermarkFrame &&
              photographerCard.hasVisibleContent)
          ? photographerCard.watermarkCreditText
          : '';

      final double outW;
      final double outH;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);

    switch (style) {
      case WatermarkStyle.nikonOfficial:
        final shortSide = math.min(imgW, imgH);
        final pad = math.max(8.0, imgW * 0.036);
        final footerH = math.max(
          36.0,
          math.max(shortSide * 0.16, imgW * 0.115),
        );
        outW = imgW + pad * 2;
        outH = imgH + pad + footerH;

        canvas.drawRect(
          Rect.fromLTWH(0, 0, outW, outH),
          Paint()..color = const Color(0xFFFFFFFF),
        );
        canvas.drawImageRect(
          decoded,
          Rect.fromLTWH(0, 0, imgW, imgH),
          Rect.fromLTWH(pad, pad, imgW, imgH),
          Paint()..filterQuality = FilterQuality.high,
        );

        final footerTop = pad + imgH;
        final footerCenterY = footerTop + footerH * 0.5;
        final badgeSize = math.min(footerH * 0.54, imgW * 0.125);
        final badgeRect = Rect.fromLTWH(
          pad,
          footerCenterY - badgeSize / 2,
          badgeSize,
          badgeSize,
        );
        _paintNikonBadge(canvas, badgeRect);

        final gap = math.max(4.0, badgeSize * 0.28);
        final dividerW = math.max(1.0, badgeSize * 0.032);
        final dividerH = badgeSize * 0.84;
        final dividerX = badgeRect.right + gap;
        canvas.drawRect(
          Rect.fromLTWH(
            dividerX,
            footerCenterY - dividerH / 2,
            dividerW,
            dividerH,
          ),
          Paint()..color = const Color(0xFFE4E4E7),
        );

        final leftStartX = dividerX + dividerW + gap;
        final availW = math.max(20.0, (pad + imgW) - leftStartX);
        final colGap = math.max(6.0, imgW * 0.024);
        final leftMaxW = math.max(10.0, (availW - colGap) * 0.47);
        final rightMaxW = math.max(10.0, (availW - colGap) * 0.53);
        final rightStartX = (pad + imgW) - rightMaxW;

        final lensLine = _resolveLensLine(exif);
        final nikonParamsLine = _resolveNikonExposureLine(exif, filename);
        final nikonCaption = _resolveNikonRightCaption(exif);

        final titleSize = math.max(6.5, badgeSize * 0.36);
        final subSize = math.max(5.0, badgeSize * 0.24);
        final paramsSize = math.max(5.5, badgeSize * 0.30);
        final captionSize = math.max(5.0, badgeSize * 0.23);
        final lineGap = math.max(1.5, badgeSize * 0.08);

        final modelPainter = _layoutText(
          modelTitle,
          color: const Color(0xFF18181B),
          fontSize: titleSize,
          fontWeight: FontWeight.w700,
          maxWidth: leftMaxW,
          letterSpacing: 0.2,
        );
        try {
          if (lensLine != null) {
            final lensPainter = _layoutText(
              lensLine,
              color: const Color(0xFF71717A),
              fontSize: subSize,
              fontWeight: FontWeight.w500,
              maxWidth: leftMaxW,
              letterSpacing: 0.1,
            );
            try {
              final leftBlockH =
                  modelPainter.height + lineGap + lensPainter.height;
              final leftTopY = footerCenterY - leftBlockH / 2;
              modelPainter.paint(canvas, Offset(leftStartX, leftTopY));
              lensPainter.paint(
                canvas,
                Offset(leftStartX, leftTopY + modelPainter.height + lineGap),
              );
            } finally {
              lensPainter.dispose();
            }
          } else {
            modelPainter.paint(
              canvas,
              Offset(leftStartX, footerCenterY - modelPainter.height / 2),
            );
          }
        } finally {
          modelPainter.dispose();
        }

        final paramsPainter = _layoutText(
          nikonParamsLine,
          color: const Color(0xFF18181B),
          fontSize: paramsSize,
          fontWeight: FontWeight.w600,
          maxWidth: rightMaxW,
          align: TextAlign.right,
          letterSpacing: 0.15,
          tabularFigures: true,
        );
        final captionPainter = _layoutText(
          nikonCaption,
          color: const Color(0xFF71717A),
          fontSize: captionSize,
          fontWeight: FontWeight.w500,
          maxWidth: rightMaxW,
          align: TextAlign.right,
          letterSpacing: 0.45,
          tabularFigures: true,
        );
        try {
          final rightBlockH =
              paramsPainter.height + lineGap + captionPainter.height;
          final rightShiftY = creditText.isNotEmpty ? footerH * 0.06 : 0.0;
          final rightTopY = footerCenterY - rightBlockH / 2 - rightShiftY;
          paramsPainter.paint(canvas, Offset(rightStartX, rightTopY));
          captionPainter.paint(
            canvas,
            Offset(rightStartX, rightTopY + paramsPainter.height + lineGap),
          );
        } finally {
          paramsPainter.dispose();
          captionPainter.dispose();
        }

      case WatermarkStyle.classicWhite:
        final shortSide = math.min(imgW, imgH);
        final pad = math.max(8.0, imgW * 0.042);
        final footerH = math.max(
          40.0,
          math.max(shortSide * 0.18, imgW * 0.125),
        );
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
        final footerCenterY = footerTop + footerH * 0.5;
        final dotRadius = math.max(3.0, footerH * 0.036);
        final dotGap = math.max(6.0, footerH * 0.09);
        final textStartX = pad + dotRadius * 2 + dotGap;
        final brandMaxW = math.max(48.0, imgW * 0.28);
        final colGap = math.max(8.0, imgW * 0.02);
        final leftMaxW = math.max(
          20.0,
          (pad + imgW - brandMaxW - colGap) - textStartX,
        );
        final titleSize = math.max(9.0, footerH * 0.21);
        final paramsSize = math.max(7.0, footerH * 0.145);
        final brandSize = math.max(8.0, footerH * 0.175);
        final lineGap = math.max(2.0, footerH * 0.05);

        canvas.drawCircle(
          Offset(pad + dotRadius, footerCenterY),
          dotRadius,
          Paint()..color = brandColor,
        );
        final titlePainter = _layoutText(
          modelTitle,
          color: const Color(0xFF111827),
          fontSize: titleSize,
          fontWeight: FontWeight.w700,
          maxWidth: leftMaxW,
        );
        final paramsPainter = _layoutText(
          paramsLine,
          color: const Color(0xFF6B7280),
          fontSize: paramsSize,
          fontWeight: FontWeight.w500,
          maxWidth: leftMaxW,
        );
        final brandPainter = _layoutText(
          brandTag,
          color: const Color(0xFF111827),
          fontSize: brandSize,
          fontWeight: FontWeight.w800,
          maxWidth: brandMaxW,
          align: TextAlign.right,
        );
        try {
          final leftBlockH =
              titlePainter.height + lineGap + paramsPainter.height;
          final leftTopY = footerCenterY - leftBlockH / 2;
          titlePainter.paint(canvas, Offset(textStartX, leftTopY));
          paramsPainter.paint(
            canvas,
            Offset(textStartX, leftTopY + titlePainter.height + lineGap),
          );
          final brandY = creditText.isNotEmpty
              ? footerTop + footerH * 0.22
              : footerCenterY - brandPainter.height / 2;
          brandPainter.paint(
            canvas,
            Offset(outW - pad - brandMaxW, brandY),
          );
        } finally {
          titlePainter.dispose();
          paramsPainter.dispose();
          brandPainter.dispose();
        }

      case WatermarkStyle.darkFilm:
        final shortSide = math.min(imgW, imgH);
        final pad = math.max(6.0, imgW * 0.03);
        final footerH = math.max(
          38.0,
          math.max(shortSide * 0.165, imgW * 0.118),
        );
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
        final footerCenterY = footerTop + footerH * 0.5;
        final barW = math.max(2.5, imgW * 0.005);
        final accentBarH = footerH * 0.52;
        final barGap = math.max(6.0, footerH * 0.10);
        final textStartX = pad + barW + barGap;
        final brandMaxW = math.max(56.0, imgW * 0.28);
        final colGap = math.max(8.0, imgW * 0.02);
        final leftMaxW = math.max(
          20.0,
          (pad + imgW - brandMaxW - colGap) - textStartX,
        );
        final titleSize = math.max(9.0, footerH * 0.21);
        final paramsSize = math.max(7.0, footerH * 0.145);
        final brandSize = math.max(7.5, footerH * 0.145);
        final lineGap = math.max(2.0, footerH * 0.05);

        canvas.drawRect(
          Rect.fromLTWH(
            pad,
            footerCenterY - accentBarH / 2,
            barW,
            accentBarH,
          ),
          Paint()..color = brandColor,
        );
        final titlePainter = _layoutText(
          modelTitle,
          color: const Color(0xFFF9FAFB),
          fontSize: titleSize,
          fontWeight: FontWeight.w700,
          maxWidth: leftMaxW,
        );
        final paramsPainter = _layoutText(
          paramsLine,
          color: const Color(0xFF9CA3AF),
          fontSize: paramsSize,
          fontWeight: FontWeight.w500,
          maxWidth: leftMaxW,
        );
        final brandPainter = _layoutText(
          'SHUTTERDROP',
          color: brandColor,
          fontSize: brandSize,
          fontWeight: FontWeight.w700,
          maxWidth: brandMaxW,
          align: TextAlign.right,
        );
        try {
          final leftBlockH =
              titlePainter.height + lineGap + paramsPainter.height;
          final leftTopY = footerCenterY - leftBlockH / 2;
          titlePainter.paint(canvas, Offset(textStartX, leftTopY));
          paramsPainter.paint(
            canvas,
            Offset(textStartX, leftTopY + titlePainter.height + lineGap),
          );
          final brandY = creditText.isNotEmpty
              ? footerTop + footerH * 0.22
              : footerCenterY - brandPainter.height / 2;
          brandPainter.paint(
            canvas,
            Offset(outW - pad - brandMaxW, brandY),
          );
        } finally {
          titlePainter.dispose();
          paramsPainter.dispose();
          brandPainter.dispose();
        }

      case WatermarkStyle.minimalBadge:
        outW = imgW;
        outH = imgH;
        canvas.drawImageRect(
          decoded,
          Rect.fromLTWH(0, 0, imgW, imgH),
          Rect.fromLTWH(0, 0, imgW, imgH),
          Paint()..filterQuality = FilterQuality.high,
        );
        final shortSide = math.min(imgW, imgH);
        final barH = math.max(
          24.0,
          math.max(shortSide * 0.075, imgW * 0.055),
        );
        final barTop = imgH - barH;
        final barCenterY = barTop + barH * 0.5;
        final padX = math.max(10.0, imgW * 0.026);
        final dotRadius = math.max(3.0, barH * 0.095);
        final textStartX = padX + dotRadius * 2 + math.max(6.0, barH * 0.16);
        final fontSize = math.max(8.0, barH * 0.32);

        canvas.drawRect(
          Rect.fromLTWH(0, barTop, imgW, barH),
          Paint()..color = const Color(0xAA0B0D12),
        );
        canvas.drawCircle(
          Offset(padX + dotRadius, barCenterY),
          dotRadius,
          Paint()..color = brandColor,
        );

        var reservedRightW = 0.0;
        if (creditText.isNotEmpty) {
          final creditFontSize = math.max(7.0, barH * 0.27);
          final maxCreditW = math.max(20.0, imgW * 0.38);
          final creditPainter = _layoutText(
            creditText,
            color: const Color(0xDDF3EDE0),
            fontSize: creditFontSize,
            fontWeight: FontWeight.w600,
            maxWidth: maxCreditW,
            align: TextAlign.right,
          );
          try {
            final actualCreditW = math.min(creditPainter.width, maxCreditW);
            reservedRightW = actualCreditW + math.max(10.0, imgW * 0.025);
            creditPainter.paint(
              canvas,
              Offset(
                imgW - padX - maxCreditW,
                barCenterY - creditPainter.height / 2,
              ),
            );
          } finally {
            creditPainter.dispose();
          }
        }

        final leftMaxW = math.max(
          20.0,
          (imgW - padX - reservedRightW) - textStartX,
        );
        final leftPainter = _layoutText(
          '$modelTitle  ·  $paramsLine',
          color: const Color(0xFFF9FAFB),
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          maxWidth: leftMaxW,
        );
        try {
          leftPainter.paint(
            canvas,
            Offset(textStartX, barCenterY - leftPainter.height / 2),
          );
        } finally {
          leftPainter.dispose();
        }

      case WatermarkStyle.none:
        return sourceImageBytes;
    }

    // Optional photographer corner stamp when user enabled `在画框上落款` (Opus v0.5.1 §4.2).
    // `minimalBadge` renders its credit directly inside the bottom bar with reserved spacing.
    if (creditText.isNotEmpty && style != WatermarkStyle.minimalBadge) {
      final isDarkFrame = style == WatermarkStyle.darkFilm;
      final padX = math.max(8.0, outW * 0.032);
      final creditFontSize = math.max(7.0, math.min(outW, outH) * 0.0155);
      final creditMaxW = outW * 0.52;
      final creditPainter = _layoutText(
        creditText,
        color: isDarkFrame
            ? const Color(0xBBF3EDE0)
            : const Color(0x994B5563),
        fontSize: creditFontSize,
        fontWeight: FontWeight.w600,
        maxWidth: creditMaxW,
        align: TextAlign.right,
      );
      try {
        final bottomMargin = math.max(4.0, math.min(outW, outH) * 0.012);
        final creditY = outH - creditPainter.height - bottomMargin;
        creditPainter.paint(
          canvas,
          Offset(outW - padX - creditMaxW, creditY),
        );
      } finally {
        creditPainter.dispose();
      }
    }

      picture = recorder.endRecording();
      outImage = await picture.toImage(outW.round(), outH.round());
      final byteData =
          await outImage.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        throw StateError('图像编码失败');
      }
      return byteData.buffer.asUint8List();
    } finally {
      outImage?.dispose();
      picture?.dispose();
      decoded.dispose();
    }
  }

  static Future<ui.Image> _decodeUiImage(Uint8List bytes, {int? maxEdge}) async {
    if (maxEdge == null || maxEdge <= 0) {
      final completer = Completer<ui.Image>();
      ui.decodeImageFromList(bytes, completer.complete);
      return completer.future;
    }
    int? targetW;
    int? targetH;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width;
      final h = descriptor.height;
      final longest = math.max(w, h);
      if (longest > maxEdge) {
        if (w >= h) {
          targetW = maxEdge;
        } else {
          targetH = maxEdge;
        }
      }
    } catch (_) {
      targetW = maxEdge;
    } finally {
      descriptor?.dispose();
      buffer?.dispose();
    }
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: targetW,
      targetHeight: targetH,
    );
    try {
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
    }
  }

  static TextPainter _layoutText(
    String text, {
    required Color color,
    required double fontSize,
    required FontWeight fontWeight,
    required double maxWidth,
    TextAlign align = TextAlign.left,
    double letterSpacing = 0.3,
    bool tabularFigures = false,
  }) {
    final safeMaxW = math.max(1.0, maxWidth);
    return TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: fontSize,
          fontWeight: fontWeight,
          letterSpacing: letterSpacing,
          fontFeatures:
              tabularFigures ? const [FontFeature.tabularFigures()] : null,
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: align,
      maxLines: 1,
      ellipsis: '…',
    )..layout(minWidth: align == TextAlign.right ? safeMaxW : 0, maxWidth: safeMaxW);
  }

  static void _paintNikonBadge(Canvas canvas, Rect rect) {
    final radius = Radius.circular(rect.width * 0.14);
    final rrect = RRect.fromRectAndRadius(rect, radius);

    canvas.save();
    canvas.clipRRect(rrect);

    // Base iconic Nikon yellow fill
    canvas.drawRect(rect, Paint()..color = const Color(0xFFFFE600));

    // Subtle diagonal light-ray accent bands radiating across the badge
    canvas.save();
    canvas.translate(rect.left + rect.width * 0.5, rect.top + rect.height * 0.5);
    canvas.rotate(-0.36);
    final span = rect.width * 1.6;
    final stripes = <(double offset, double thickness, double alpha)>[
      (-0.46, 0.11, 0.34),
      (-0.26, 0.08, 0.24),
      (-0.08, 0.06, 0.16),
      (0.10, 0.05, 0.12),
      (0.28, 0.07, 0.18),
    ];
    for (final (yRatio, hRatio, alpha) in stripes) {
      canvas.drawRect(
        Rect.fromLTWH(
          -span / 2,
          rect.height * yRatio,
          span,
          rect.height * hRatio,
        ),
        Paint()..color = Colors.white.withValues(alpha: alpha),
      );
    }
    canvas.restore();

    // Bold italic heavy black Nikon wordmark centered inside the badge
    final maxTextW = rect.width * 0.86;
    var fontSize = rect.width * 0.31;
    TextPainter makeWordmark(double size) => TextPainter(
          text: TextSpan(
            text: 'Nikon',
            style: TextStyle(
              color: const Color(0xFF111111),
              fontSize: size,
              fontWeight: FontWeight.w900,
              fontStyle: FontStyle.italic,
              letterSpacing: -size * 0.03,
              height: 1.0,
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();

    var wordmark = makeWordmark(fontSize);
    try {
      if (wordmark.width > maxTextW && wordmark.width > 0) {
        final scaledSize = fontSize * (maxTextW / wordmark.width);
        wordmark.dispose();
        wordmark = makeWordmark(scaledSize);
      }
      wordmark.paint(
        canvas,
        Offset(
          rect.left + (rect.width - wordmark.width) / 2,
          rect.top + (rect.height - wordmark.height) / 2,
        ),
      );
    } finally {
      wordmark.dispose();
    }
    canvas.restore();
  }

  static String _resolveModelTitle(CameraBrand brand, CameraExifInfo? exif) {
    if (exif?.model != null && exif!.model!.isNotEmpty) {
      return exif.model!;
    }
    return brand.displayName;
  }

  static String? _resolveLensLine(CameraExifInfo? exif) {
    final lens = exif?.lensModel?.trim();
    if (lens != null && lens.isNotEmpty) {
      return lens;
    }
    return null;
  }

  static String _resolveParamsLine(CameraExifInfo? exif, String filename) {
    if (exif != null && exif.exposureSummary.isNotEmpty) {
      return exif.exposureSummary;
    }
    return '$filename · ShutterDrop';
  }

  static String _resolveNikonExposureLine(
    CameraExifInfo? exif,
    String filename,
  ) {
    if (exif != null) {
      final parts = <String>[
        if (exif.focalLength != null && exif.focalLength!.isNotEmpty)
          exif.focalLength!,
        if (exif.aperture != null && exif.aperture!.isNotEmpty) exif.aperture!,
        if (exif.shutterSpeed != null && exif.shutterSpeed!.isNotEmpty)
          exif.shutterSpeed!,
        if (exif.iso != null && exif.iso! > 0) 'ISO ${exif.iso}',
      ];
      if (parts.isNotEmpty) {
        return parts.join('  ');
      }
    }
    return filename;
  }

  static String _resolveNikonRightCaption(CameraExifInfo? exif) {
    final dt = exif?.dateTaken;
    if (dt != null) {
      final y = dt.year.toString().padLeft(4, '0');
      final m = dt.month.toString().padLeft(2, '0');
      final d = dt.day.toString().padLeft(2, '0');
      final hh = dt.hour.toString().padLeft(2, '0');
      final mm = dt.minute.toString().padLeft(2, '0');
      return '$y.$m.$d  $hh:$mm';
    }
    return 'NIKON Z';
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
    this.photographerCard,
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
  final PhotographerCard? photographerCard;

  @override
  Widget build(BuildContext context) {
    final brandColor = Color(brand.accentHex);
    final modelTitle = ExifWatermarkRenderer._resolveModelTitle(brand, exif);
    final paramsLine = ExifWatermarkRenderer._resolveParamsLine(exif, filename);
    final creditText = (photographerCard != null &&
            photographerCard!.enabled &&
            photographerCard!.stampOnWatermarkFrame &&
            photographerCard!.hasVisibleContent)
        ? photographerCard!.watermarkCreditText
        : '';

    final effectivePreset = filterPreset ?? BuiltInFilterPresets.original;
    final photo = FilteredPhotoPreview(
      imageBytes: imageBytes,
      preset: effectivePreset,
      intensity: filterIntensity,
      showOriginal: showOriginal,
      sourceCameraBrand: brand,
      crossBrandMatch: crossBrandMatch,
      fit: BoxFit.contain,
      borderRadius: BorderRadius.circular(
        switch (style) {
          WatermarkStyle.none => 12,
          WatermarkStyle.nikonOfficial => 2,
          _ => 4,
        },
      ),
    );

    switch (style) {
      case WatermarkStyle.none:
        return photo;

      case WatermarkStyle.nikonOfficial:
        final lensLine = ExifWatermarkRenderer._resolveLensLine(exif);
        final nikonParamsLine =
            ExifWatermarkRenderer._resolveNikonExposureLine(exif, filename);
        final nikonCaption =
            ExifWatermarkRenderer._resolveNikonRightCaption(exif);
        return Container(
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0x1418181B)),
          ),
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 11),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              photo,
              const SizedBox(height: 11),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const _NikonOfficialBadge(size: 30),
                  const SizedBox(width: 7),
                  Container(
                    width: 1,
                    height: 24,
                    color: const Color(0xFFE4E4E7),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    flex: 10,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          modelTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF18181B),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.15,
                            height: 1.2,
                          ),
                        ),
                        if (lensLine != null) ...[
                          const SizedBox(height: 1.5),
                          Text(
                            lensLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF71717A),
                              fontSize: 9,
                              fontWeight: FontWeight.w500,
                              height: 1.2,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 11,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          nikonParamsLine,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            color: Color(0xFF18181B),
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.1,
                            height: 1.2,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 1.5),
                        Text(
                          nikonCaption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            color: Color(0xFF71717A),
                            fontSize: 8.5,
                            fontWeight: FontWeight.w500,
                            letterSpacing: 0.4,
                            height: 1.2,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (creditText.isNotEmpty) ...[
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    creditText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0x994B5563),
                      fontSize: 8,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        );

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
                    if (creditText.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 140),
                        child: Text(
                          creditText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            color: Color(0xDDF3EDE0),
                            fontSize: 9,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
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
              if (creditText.isNotEmpty) ...[
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    creditText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isWhite
                          ? const Color(0x994B5563)
                          : const Color(0xBBF3EDE0),
                      fontSize: 8.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
    }
  }
}

class _NikonOfficialBadge extends StatelessWidget {
  const _NikonOfficialBadge({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: const CustomPaint(painter: _NikonBadgePainter()),
    );
  }
}

class _NikonBadgePainter extends CustomPainter {
  const _NikonBadgePainter();

  @override
  void paint(Canvas canvas, Size size) {
    ExifWatermarkRenderer._paintNikonBadge(canvas, Offset.zero & size);
  }

  @override
  bool shouldRepaint(covariant _NikonBadgePainter oldDelegate) => false;
}
