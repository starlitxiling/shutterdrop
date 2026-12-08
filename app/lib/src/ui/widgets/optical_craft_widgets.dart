import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

import '../../theme/shutterdrop_theme.dart';

/// Deduplicates adjacent brand prefixes such as "Nikon NIKON Z 5" -> "NIKON Z 5".
String formatCleanCameraModel(String rawModel, CameraBrand brand) {
  final trimmed = rawModel.trim();
  if (trimmed.isEmpty) {
    return brand == CameraBrand.generic
        ? 'CAMERA'
        : brand.englishName.toUpperCase();
  }
  final tokens = trimmed.split(RegExp(r'\s+'));
  if (tokens.length >= 2 && tokens[0].toLowerCase() == tokens[1].toLowerCase()) {
    return tokens.sublist(1).join(' ');
  }
  return trimmed;
}

/// Compact anodized metal monogram for the 5 camera brands.
String brandMonogram(CameraBrand brand) => switch (brand) {
      CameraBrand.nikon => 'NK',
      CameraBrand.hasselblad => 'HB',
      CameraBrand.sony => 'α',
      CameraBrand.canon => 'CN',
      CameraBrand.fujifilm => 'FJ',
      CameraBrand.generic => 'CM',
    };

/// Consistent tactile card decoration with warm shadow in Light mode and
/// grounded depth in Dark mode.
BoxDecoration buildTactileCardDecoration(
  ShutterDropPalette c, {
  double radius = 20,
}) {
  return BoxDecoration(
    color: c.surface,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: c.border, width: 1),
    boxShadow: c.isDark
        ? [
            BoxShadow(
              color: c.shadowColor,
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
          ]
        : [
            BoxShadow(
              color: c.shadowColor,
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
            BoxShadow(
              color: c.shadowColor.withValues(alpha: 0.05),
              blurRadius: 3,
              offset: const Offset(0, 1),
            ),
          ],
  );
}

/// Editorial card container with specular top edge highlight in Dark mode and
/// warm layered paper elevation in Light mode.
class TactileSurfaceCard extends StatelessWidget {
  const TactileSurfaceCard({
    super.key,
    required this.child,
    this.radius = 20,
    this.padding,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final body = Material(
      type: MaterialType.transparency,
      child: padding != null ? Padding(padding: padding!, child: child) : child,
    );

    return DecoratedBox(
      decoration: buildTactileCardDecoration(c, radius: radius),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: clipBehavior,
        child: c.isDark
            ? Stack(
                children: [
                  body,
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 1,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              Colors.transparent,
                              c.specularHighlight,
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              )
            : body,
      ),
    );
  }
}

/// Smoothly fades out the right edge of horizontal pill strips so labels never
/// look hard-clipped on narrow viewports.
class EdgeFadeScrollView extends StatelessWidget {
  const EdgeFadeScrollView({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      shaderCallback: (Rect bounds) => const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [Colors.white, Colors.white, Colors.transparent],
        stops: [0.0, 0.82, 1.0],
      ).createShader(bounds),
      blendMode: BlendMode.dstIn,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: padding.add(const EdgeInsets.only(right: 18)),
        child: child,
      ),
    );
  }
}

/// Dynamic theme-aware bottom sheet shell container (prevents backgroundColor lock).
class EditorialModalSheetScaffold extends StatelessWidget {
  const EditorialModalSheetScaffold({
    super.key,
    required this.child,
    this.heightFactor,
  });

  final Widget child;
  final double? heightFactor;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final content = DecoratedBox(
      decoration: BoxDecoration(
        color: c.canvas,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(
            color: c.isDark ? c.specularHighlight : c.border,
            width: 1,
          ),
        ),
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: child,
      ),
    );
    if (heightFactor == null) {
      return content;
    }
    return FractionallySizedBox(
      heightFactor: heightFactor,
      child: content,
    );
  }
}

/// 36x36 anodized metal monogram badge for camera brands.
class BrandMonogramBadge extends StatelessWidget {
  const BrandMonogramBadge({
    super.key,
    required this.brand,
    this.size = 36,
  });

  final CameraBrand brand;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final color = c.forBrand(brand);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: c.isDark ? 0.18 : 0.11),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: color.withValues(alpha: 0.34),
          width: 1,
        ),
      ),
      child: Text(
        brandMonogram(brand),
        style: TextStyle(
          fontSize: size * 0.36,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
          color: color,
        ),
      ),
    );
  }
}

/// 18x18 precision shutter/aperture mark for the Shell masthead.
class ShutterApertureMark extends StatelessWidget {
  const ShutterApertureMark({
    super.key,
    required this.isConnected,
    this.size = 18,
  });

  final bool isConnected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.square(size),
        painter: _ShutterAperturePainter(
          ringColor: c.borderStrong,
          dotColor: isConnected ? c.success : c.accent,
        ),
      ),
    );
  }
}

class _ShutterAperturePainter extends CustomPainter {
  const _ShutterAperturePainter({
    required this.ringColor,
    required this.dotColor,
  });

  final Color ringColor;
  final Color dotColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = size.shortestSide / 2 - 1;
    final outerPaint = Paint()
      ..color = ringColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25;
    canvas.drawCircle(center, outerRadius, outerPaint);

    final innerPaint = Paint()
      ..color = ringColor.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75;
    canvas.drawCircle(center, outerRadius * 0.62, innerPaint);

    canvas.drawCircle(center, outerRadius * 0.31, Paint()..color = dotColor);
  }

  @override
  bool shouldRepaint(covariant _ShutterAperturePainter oldDelegate) =>
      oldDelegate.ringColor != ringColor || oldDelegate.dotColor != dotColor;
}

/// Embedded precision dark optical chamber with lens mount knurling, 6-blade
/// aperture iris, rangefinder corner reticles, and bayonet index telemetry.
class OpticalBayonetStage extends StatelessWidget {
  const OpticalBayonetStage({
    super.key,
    required this.eyebrow,
    required this.statusLabel,
    required this.telemetryRight,
    required this.accentColor,
    required this.isConnected,
    required this.isPaired,
  });

  final String eyebrow;
  final String statusLabel;
  final String telemetryRight;
  final Color accentColor;
  final bool isConnected;
  final bool isPaired;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final compact = MediaQuery.sizeOf(context).height < 680;
    final stageHeight = compact ? 108.0 : 136.0;
    final dotColor = isConnected
        ? c.success
        : (isPaired ? accentColor : c.accent);

    return Container(
      height: stageHeight,
      decoration: BoxDecoration(
        color: c.instrumentPlate,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: c.isDark ? c.borderStrong : const Color(0x33F4EFE6),
          width: 0.9,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              painter: _OpticalBayonetPainter(
                inkColor: c.instrumentInk,
                dotColor: dotColor,
                glowColor: isConnected ? c.success : accentColor,
                isConnected: isConnected,
                isPaired: isPaired,
              ),
            ),
          ),
          // Top metallic lip highlight
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Colors.transparent,
                    const Color(0x26FFF8EE),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
          // Top telemetry header row
          Positioned(
            top: 12,
            left: 16,
            right: 16,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    eyebrow,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.6,
                      color: c.instrumentInk.withValues(alpha: 0.65),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0x1FFFFFFF),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0x24FFFFFF), width: 1),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 5.5,
                        height: 5.5,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        statusLabel,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: c.instrumentInk,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // Bottom exposure meter & telemetry readout row
          Positioned(
            bottom: 12,
            left: 16,
            right: 16,
            child: Row(
              children: [
                Text(
                  '-2 · · -1 · · 0 · · +1 · · +2',
                  style: TextStyle(
                    fontSize: 8.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.3,
                    color: c.instrumentInk.withValues(alpha: 0.35),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    telemetryRight,
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.2,
                      color: c.instrumentInk.withValues(alpha: 0.56),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OpticalBayonetPainter extends CustomPainter {
  const _OpticalBayonetPainter({
    required this.inkColor,
    required this.dotColor,
    required this.glowColor,
    required this.isConnected,
    required this.isPaired,
  });

  final Color inkColor;
  final Color dotColor;
  final Color glowColor;
  final bool isConnected;
  final bool isPaired;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // Off-center subtle optical lens-coating sheen (replaces flat background)
    final coatingPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.35, -0.55),
        radius: 1.15,
        colors: [
          glowColor.withValues(alpha: 0.14),
          Colors.transparent,
        ],
      ).createShader(rect);
    canvas.drawRect(rect, coatingPaint);

    // Corner rangefinder L-reticles (8dp inset, 8dp arms; text inset at 16dp clears brackets)
    const inset = 8.0;
    const arm = 8.0;
    final reticlePaint = Paint()
      ..color = inkColor.withValues(alpha: 0.28)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    // Top-left, top-right, bottom-left, bottom-right L brackets
    final corners = [
      (Offset(inset, inset), 1.0, 1.0),
      (Offset(size.width - inset, inset), -1.0, 1.0),
      (Offset(inset, size.height - inset), 1.0, -1.0),
      (Offset(size.width - inset, size.height - inset), -1.0, -1.0),
    ];
    for (final (origin, sx, sy) in corners) {
      canvas.drawLine(origin, origin + Offset(arm * sx, 0), reticlePaint);
      canvas.drawLine(origin, origin + Offset(0, arm * sy), reticlePaint);
    }

    // Center lens mount & iris
    final cx = size.width * 0.5;
    final cy = size.height * 0.52;
    final center = Offset(cx, cy);
    final rOuter = math.min(size.height * 0.37, 46.0);
    final rMount = rOuter * 0.80;
    final rIris = rOuter * 0.56;

    // 36 radial knurling ticks along outer dial ring
    final tickPaint = Paint()..style = PaintingStyle.stroke;
    for (var i = 0; i < 36; i++) {
      final angle = (i * 2 * math.pi) / 36 - math.pi / 2;
      final isMajor = i % 3 == 0;
      final tickLen = isMajor ? 5.2 : 2.8;
      tickPaint.strokeWidth = isMajor ? 1.1 : 0.7;
      tickPaint.color = inkColor.withValues(alpha: isMajor ? 0.34 : 0.18);
      final p1 = center + Offset(math.cos(angle) * rOuter, math.sin(angle) * rOuter);
      final p2 = center +
          Offset(math.cos(angle) * (rOuter - tickLen),
              math.sin(angle) * (rOuter - tickLen));
      canvas.drawLine(p1, p2, tickPaint);
    }

    // Mount ring hairline
    canvas.drawCircle(
      center,
      rMount,
      Paint()
        ..color = inkColor.withValues(alpha: 0.24)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );

    // 6-blade geometric aperture iris
    final irisFill = Paint()
      ..color = inkColor.withValues(alpha: 0.07)
      ..style = PaintingStyle.fill;
    final irisStroke = Paint()
      ..color = inkColor.withValues(alpha: 0.22)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85;
    final hexPath = Path();
    for (var i = 0; i < 6; i++) {
      final a = i * math.pi / 3;
      final outerPt =
          center + Offset(math.cos(a) * rIris, math.sin(a) * rIris);
      if (i == 0) {
        hexPath.moveTo(outerPt.dx, outerPt.dy);
      } else {
        hexPath.lineTo(outerPt.dx, outerPt.dy);
      }
      final bladeEnd = center +
          Offset(math.cos(a + 0.65) * (rIris * 0.42),
              math.sin(a + 0.65) * (rIris * 0.42));
      canvas.drawLine(outerPt, bladeEnd, irisStroke);
    }
    hexPath.close();
    canvas.drawPath(hexPath, irisFill);
    canvas.drawPath(hexPath, irisStroke);
    canvas.drawCircle(center, rIris * 0.34, irisStroke);

    // 12 o'clock Bayonet Index Dot
    final dotCenter = Offset(cx, cy - rMount - 6.0);
    if (isConnected) {
      canvas.drawCircle(
        dotCenter,
        8.5,
        Paint()..color = dotColor.withValues(alpha: 0.24),
      );
      // Center focus crosshair inside lens aperture
      final focusPaint = Paint()
        ..color = dotColor.withValues(alpha: 0.72)
        ..strokeWidth = 1.0;
      canvas.drawLine(
        center + const Offset(-4.5, 0),
        center + const Offset(4.5, 0),
        focusPaint,
      );
      canvas.drawLine(
        center + const Offset(0, -4.5),
        center + const Offset(0, 4.5),
        focusPaint,
      );
    } else if (isPaired) {
      // Subtle BLE standby dual arcs around bayonet index dot
      final arcPaint = Paint()
        ..color = dotColor.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1;
      for (final radius in [6.5, 9.5]) {
        canvas.drawArc(
          Rect.fromCircle(center: dotCenter, radius: radius),
          -math.pi * 0.72,
          math.pi * 0.44,
          false,
          arcPaint,
        );
      }
    }
    canvas.drawCircle(dotCenter, 3.2, Paint()..color = dotColor);
  }

  @override
  bool shouldRepaint(covariant _OpticalBayonetPainter oldDelegate) =>
      oldDelegate.inkColor != inkColor ||
      oldDelegate.dotColor != dotColor ||
      oldDelegate.glowColor != glowColor ||
      oldDelegate.isConnected != isConnected ||
      oldDelegate.isPaired != isPaired;
}

/// 35mm film-strip contact sheet artwork for Gallery empty state (Wildlight).
class ContactSheetEmptyArtwork extends StatelessWidget {
  const ContactSheetEmptyArtwork({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return Container(
      width: double.infinity,
      height: 108,
      decoration: BoxDecoration(
        color: const Color(0xFF1C140D),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: c.isDark ? const Color(0x28FFB464) : const Color(0x3318211A),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: c.shadowColor,
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox.expand(
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _ContactSheetEmptyPainter(
              sprocketColor: const Color(0x90EFE2CD),
              frameFill: const Color(0x14FFF4E0),
              frameBorder: const Color(0x2EFFD58C),
              brassColor: const Color(0xFFF2A64A),
              accentColor: ShutterDropPalette.ember,
            ),
          ),
        ),
      ),
    );
  }
}

class _ContactSheetEmptyPainter extends CustomPainter {
  const _ContactSheetEmptyPainter({
    required this.sprocketColor,
    required this.frameFill,
    required this.frameBorder,
    required this.brassColor,
    required this.accentColor,
  });

  final Color sprocketColor;
  final Color frameFill;
  final Color frameBorder;
  final Color brassColor;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Top & bottom 35mm sprocket holes
    const holeW = 7.0;
    const holeH = 4.5;
    const step = 15.0;
    final sprocketPaint = Paint()..color = sprocketColor;
    for (var x = 10.0; x < size.width - holeW - 8; x += step) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, 7.0, holeW, holeH),
          const Radius.circular(1.2),
        ),
        sprocketPaint,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, size.height - 7.0 - holeH, holeW, holeH),
          const Radius.circular(1.2),
        ),
        sprocketPaint,
      );
    }

    // 2. Three 3:2 empty contact frames + edge numbers 01A / 02A / 03A
    const outerPad = 14.0;
    const gap = 10.0;
    final availW = size.width - outerPad * 2 - gap * 2;
    final frameW = availW / 3;
    final frameH = size.height - 44.0;
    final topY = 18.0;

    final fillPaint = Paint()..color = frameFill;
    final strokePaint = Paint()
      ..color = frameBorder
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9;

    const labels = ['▸ 01A', '▸ 02A', '▸ 03A'];
    for (var i = 0; i < 3; i++) {
      final left = outerPad + i * (frameW + gap);
      final rect = Rect.fromLTWH(left, topY, frameW, frameH);
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      canvas.drawRRect(rrect, fillPaint);
      canvas.drawRRect(rrect, strokePaint);

      // Center loupe + hand-drawn grease-pencil circle inside frame 02A
      if (i == 1) {
        final cx = rect.center.dx;
        final cy = rect.center.dy;
        final crossPaint = Paint()
          ..color = brassColor
          ..strokeWidth = 1.1;
        canvas.drawLine(Offset(cx - 6, cy), Offset(cx + 6, cy), crossPaint);
        canvas.drawLine(Offset(cx, cy - 6), Offset(cx, cy + 6), crossPaint);
        final ringRect = Rect.fromCenter(
          center: Offset(cx, cy),
          width: frameW * 0.72,
          height: frameH * 0.78,
        );
        canvas.drawOval(
          ringRect,
          Paint()
            ..color = accentColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0
            ..strokeCap = StrokeCap.round,
        );
      }

      // Film edge number text
      final tp = TextPainter(
        text: TextSpan(
          text: labels[i],
          style: TextStyle(
            fontSize: 8.5,
            fontWeight: FontWeight.w700,
            color: brassColor,
            letterSpacing: 0.6,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(left + (frameW - tp.width) / 2, size.height - 23.5),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ContactSheetEmptyPainter oldDelegate) =>
      oldDelegate.sprocketColor != sprocketColor ||
      oldDelegate.frameFill != frameFill ||
      oldDelegate.frameBorder != frameBorder ||
      oldDelegate.brassColor != brassColor ||
      oldDelegate.accentColor != accentColor;
}

/// Aurora optical BLE radar viewport for Pairing Step 2 (Wildlight).
class OpticalRadarViewport extends StatelessWidget {
  const OpticalRadarViewport({
    super.key,
    required this.brandColor,
    required this.isScanning,
    required this.title,
    required this.subtitle,
  });

  final Color brandColor;
  final bool isScanning;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final compact = MediaQuery.sizeOf(context).height < 680;
    final radarSize = compact ? 82.0 : 124.0;
    final badgeSize = compact ? 36.0 : 46.0;
    return Container(
      padding: EdgeInsets.fromLTRB(
        18,
        compact ? 14 : 20,
        18,
        compact ? 14 : 20,
      ),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xD90E1813), Color(0xF00B0E0B)],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: const Color(0x388FE0A6),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: c.shadowColor,
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        children: [
          SizedBox(
            width: radarSize,
            height: radarSize,
            child: Stack(
              alignment: Alignment.center,
              children: [
                RepaintBoundary(
                  child: CustomPaint(
                    size: Size.square(radarSize),
                    painter: _OpticalRadarPainter(
                      ringColor: const Color(0xFF8FE0A6),
                      sweepColor: isScanning
                          ? const Color(0xFF8FE0A6)
                          : const Color(0x66A9AB9C),
                      isScanning: isScanning,
                    ),
                  ),
                ),
                Container(
                  width: badgeSize,
                  height: badgeSize,
                  decoration: BoxDecoration(
                    color: const Color(0xFF14110D),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: isScanning
                          ? ShutterDropPalette.ember
                          : brandColor.withValues(alpha: 0.6),
                      width: 1.4,
                    ),
                    boxShadow: isScanning
                        ? const [
                            BoxShadow(
                              color: Color(0x55FF6A2C),
                              blurRadius: 14,
                            ),
                          ]
                        : null,
                  ),
                  child: Icon(
                    Icons.bluetooth_searching_rounded,
                    size: compact ? 17 : 21,
                    color: isScanning
                        ? ShutterDropPalette.honey
                        : const Color(0xFFA9AB9C),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: compact ? 8 : 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: compact ? 14 : 15,
              fontWeight: FontWeight.w800,
              fontFamilyFallback: ShutterDropPalette.serifFontFallback,
              color: const Color(0xFFF2ECDF),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: compact ? 11.5 : 12.5,
              height: 1.45,
              color: const Color(0xBBA9AB9C),
            ),
          ),
        ],
      ),
    );
  }
}

class _OpticalRadarPainter extends CustomPainter {
  const _OpticalRadarPainter({
    required this.ringColor,
    required this.sweepColor,
    required this.isScanning,
  });

  final Color ringColor;
  final Color sweepColor;
  final bool isScanning;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9;

    for (final factor in [0.94, 0.72, 0.52]) {
      ringPaint.color = ringColor.withValues(alpha: factor == 0.94 ? 0.55 : 0.75);
      canvas.drawCircle(center, (size.width / 2) * factor, ringPaint);
    }

    if (isScanning) {
      final sweepPaint = Paint()
        ..color = sweepColor.withValues(alpha: 0.24)
        ..style = PaintingStyle.fill;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: size.width * 0.47),
        -math.pi * 0.65,
        math.pi / 3,
        true,
        sweepPaint,
      );
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: size.width * 0.47),
        -math.pi * 0.65,
        math.pi / 3,
        false,
        Paint()
          ..color = sweepColor.withValues(alpha: 0.75)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _OpticalRadarPainter oldDelegate) =>
      oldDelegate.ringColor != ringColor ||
      oldDelegate.sweepColor != sweepColor ||
      oldDelegate.isScanning != isScanning;
}

/// Tactile optical dial slider with 21 etched vernier scale ticks & copper thumb.
class OpticalDialSlider extends StatelessWidget {
  const OpticalDialSlider({
    super.key,
    required this.sliderKey,
    required this.value,
    required this.onChanged,
  });

  final Key sliderKey;
  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 2.4,
        activeTrackColor: c.accent,
        inactiveTrackColor: c.borderStrong,
        overlayColor: c.accent.withValues(alpha: 0.14),
        trackShape: _OpticalDialTrackShape(
          tickColor: c.textMuted.withValues(alpha: 0.52),
        ),
        thumbShape: _OpticalVernierThumbShape(
          bodyColor: c.ink,
          hairlineColor: c.accent,
          borderColor: c.borderStrong,
        ),
      ),
      child: Slider(
        key: sliderKey,
        value: value,
        min: 0.0,
        max: 1.0,
        divisions: 20,
        onChanged: onChanged,
      ),
    );
  }
}

class _OpticalDialTrackShape extends RoundedRectSliderTrackShape {
  const _OpticalDialTrackShape({required this.tickColor});

  final Color tickColor;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 0,
  }) {
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: 0,
    );

    final trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final tickPaint = Paint()
      ..color = tickColor
      ..strokeWidth = 0.9;
    const count = 20;
    for (var i = 0; i <= count; i++) {
      final x = trackRect.left + trackRect.width * (i / count);
      final isMajor = i == 0 || i == 10 || i == 20;
      final h = isMajor ? 6.5 : 3.8;
      context.canvas.drawLine(
        Offset(x, trackRect.bottom + 4),
        Offset(x, trackRect.bottom + 4 + h),
        tickPaint,
      );
    }
  }
}

class _OpticalVernierThumbShape extends SliderComponentShape {
  const _OpticalVernierThumbShape({
    required this.bodyColor,
    required this.hairlineColor,
    required this.borderColor,
  });

  final Color bodyColor;
  final Color hairlineColor;
  final Color borderColor;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => const Size(12, 20);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final rect = Rect.fromCenter(center: center, width: 12, height: 20);
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(4));

    context.canvas.drawShadow(
      Path()..addRRect(rrect),
      const Color(0x40000000),
      3.5,
      false,
    );
    context.canvas.drawRRect(rrect, Paint()..color = bodyColor);
    context.canvas.drawRRect(
      rrect,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
    context.canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: center, width: 2.2, height: 11),
        const Radius.circular(1),
      ),
      Paint()..color = hairlineColor,
    );
  }
}

/// Curated offline landscape WebP assets bundled for the Wildlight theme.
abstract final class WildlightAssets {
  static const String cloudSea = 'assets/wildlight/cloud_sea.webp';
  static const String alpenglow = 'assets/wildlight/alpenglow.webp';
  static const String aurora = 'assets/wildlight/aurora.webp';
  static const String layeredMist = 'assets/wildlight/layered_mist.webp';
  static const String milkyWay = 'assets/wildlight/milky_way.webp';
  static const String snowPeak = 'assets/wildlight/snow_peak.webp';
  static const String emberSunset = 'assets/wildlight/ember_sunset.webp';
  static const String lakeBoat = 'assets/wildlight/lake_boat.webp';
  static const String desertMesa = 'assets/wildlight/desert_mesa.webp';
  static const String moraineLake = 'assets/wildlight/moraine_lake.webp';

  static String brandCardAsset(CameraBrand brand) => switch (brand) {
        CameraBrand.nikon => snowPeak,
        CameraBrand.sony => aurora,
        CameraBrand.canon => emberSunset,
        CameraBrand.fujifilm => lakeBoat,
        CameraBrand.hasselblad => desertMesa,
        CameraBrand.generic => moraineLake,
      };
}

/// Rotated vermilion seal badge ("野") paired with italic ShutterDrop wordmark.
class WildlightSealWordmark extends StatelessWidget {
  const WildlightSealWordmark({
    super.key,
    required this.onLightPhoto,
  });

  final bool onLightPhoto;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final wordColor =
        onLightPhoto ? const Color(0xFFFFF8EA) : c.textPrimary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Transform.rotate(
          angle: -0.087,
          child: Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: ShutterDropPalette.ember,
              borderRadius: BorderRadius.circular(5.5),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x4DFF6A2C),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: const Text(
              '野',
              style: TextStyle(
                fontSize: 11.5,
                height: 1,
                fontWeight: FontWeight.w900,
                color: Color(0xFFFFF3E6),
                fontFamilyFallback: ShutterDropPalette.serifFontFallback,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          'ShutterDrop',
          style: TextStyle(
            fontSize: 19.5,
            height: 1.05,
            fontStyle: FontStyle.italic,
            fontWeight: FontWeight.w500,
            letterSpacing: 0.2,
            color: wordColor,
            fontFamilyFallback: ShutterDropPalette.displayFontFallback,
            shadows: onLightPhoto
                ? const [
                    Shadow(
                      color: Color(0x55000000),
                      blurRadius: 8,
                      offset: Offset(0, 1),
                    ),
                  ]
                : null,
          ),
        ),
      ],
    );
  }
}

/// Frosted morning-mist or darkroom glass container with BackdropFilter.
class WildlightGlassBox extends StatelessWidget {
  const WildlightGlassBox({
    super.key,
    required this.child,
    this.isDarkGlass = true,
    this.borderRadius = 24,
    this.padding = EdgeInsets.zero,
    this.borderColor,
    this.backgroundColor,
  });

  final Widget child;
  final bool isDarkGlass;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final bg = backgroundColor ??
        (isDarkGlass ? const Color(0x88101612) : const Color(0xCCFFFCF4));
    final border = borderColor ??
        (isDarkGlass ? const Color(0x24FFFFFF) : const Color(0x99FFFFFF));
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(borderRadius),
            border: Border.all(color: border, width: 1),
          ),
          child: child,
        ),
      ),
    );
  }
}

enum WildlightButtonTone { amber, ember, moss }

/// Tactile dimensional gradient CTA button matching the Wildlight design system.
class WildlightGradientButton extends StatelessWidget {
  const WildlightGradientButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.tone = WildlightButtonTone.amber,
    this.height = 48,
    this.borderRadius = 14,
  });

  final String label;
  final VoidCallback? onPressed;
  final Widget? icon;
  final WildlightButtonTone tone;
  final double height;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final (topColor, bottomColor, fgColor, glowColor) = switch (tone) {
      WildlightButtonTone.amber => (
          const Color(0xFFFFBE5C),
          const Color(0xFFF0982A),
          const Color(0xFF2A1604),
          const Color(0x52F19A2C),
        ),
      WildlightButtonTone.ember => (
          const Color(0xFFFF8A4C),
          const Color(0xFFF25A1C),
          const Color(0xFF1D0700),
          const Color(0x52FF6A2C),
        ),
      WildlightButtonTone.moss => (
          const Color(0xFF25493A),
          const Color(0xFF132A1F),
          const Color(0xFFFFF8EA),
          const Color(0x45142B20),
        ),
    };

    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [topColor, bottomColor],
          ),
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(
            color: tone == WildlightButtonTone.moss
                ? const Color(0x26FFFFFF)
                : const Color(0x55FFFFFF),
            width: 0.9,
          ),
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: glowColor,
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(borderRadius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(borderRadius),
            child: SizedBox(
              height: height,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      IconTheme(
                        data: IconThemeData(color: fgColor, size: 18),
                        child: icon!,
                      ),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.2,
                          color: fgColor,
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
    );
  }
}

/// Subtle mountain topographic contour backdrop for Pairing & Settings.
class TopoContourBackdrop extends StatelessWidget {
  const TopoContourBackdrop({super.key, this.opacity = 0.22});

  final double opacity;

  @override
  Widget build(BuildContext context) {
    final c = context.sdColors;
    final lineColor = c.isDark
        ? const Color(0xFF8FE0A6).withValues(alpha: opacity * 0.7)
        : ShutterDropPalette.moss.withValues(alpha: opacity);
    return IgnorePointer(
      child: CustomPaint(
        painter: _TopoContourPainter(lineColor: lineColor),
      ),
    );
  }
}

class _TopoContourPainter extends CustomPainter {
  const _TopoContourPainter({required this.lineColor});

  final Color lineColor;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = lineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9;

    for (var i = 0; i < 4; i++) {
      final dy = size.height * (0.12 + i * 0.055);
      final path = Path()
        ..moveTo(-20, dy)
        ..cubicTo(
          size.width * 0.22,
          dy - 28,
          size.width * 0.45,
          dy + 26,
          size.width + 20,
          dy - 8,
        );
      canvas.drawPath(path, paint);
    }

    for (var i = 0; i < 4; i++) {
      final dy = size.height * (0.74 + i * 0.06);
      final path = Path()
        ..moveTo(-20, dy)
        ..cubicTo(
          size.width * 0.30,
          dy + 24,
          size.width * 0.68,
          dy - 28,
          size.width + 20,
          dy + 6,
        );
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _TopoContourPainter oldDelegate) =>
      oldDelegate.lineColor != lineColor;
}

/// Warm sunlit rays & soft foliage silhouette for Day Watermark Studio.
class SunRaysLeafBackdrop extends StatelessWidget {
  const SunRaysLeafBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        painter: _SunRaysLeafPainter(),
      ),
    );
  }
}

class _SunRaysLeafPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rayPaint = Paint()
      ..color = const Color(0x45FFF8E6)
      ..style = PaintingStyle.fill;
    for (var i = 0; i < 3; i++) {
      final startX = size.width * (0.12 + i * 0.32);
      final path = Path()
        ..moveTo(startX, 0)
        ..lineTo(startX + 44, 0)
        ..lineTo(startX - 50, size.height * 0.56)
        ..lineTo(startX - 96, size.height * 0.56)
        ..close();
      canvas.drawPath(path, rayPaint);
    }

    final leafPaint = Paint()
      ..color = const Color(0x141E2A18)
      ..style = PaintingStyle.fill;
    canvas.save();
    canvas.translate(size.width * 0.84, size.height * 0.14);
    for (final spec in [
      const Offset(-36, -24),
      const Offset(-18, 22),
      const Offset(8, -10),
    ]) {
      canvas.save();
      canvas.translate(spec.dx, spec.dy);
      canvas.rotate(-0.55);
      canvas.drawOval(
        const Rect.fromLTWH(-32, -10, 64, 20),
        leafPaint,
      );
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Organic darkroom grease-pencil circle mark for 35mm contact sheet selection.
class GreasePencilMarkPainter extends CustomPainter {
  const GreasePencilMarkPainter({
    required this.selected,
    required this.color,
  });

  final bool selected;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (!selected) return;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(w * 0.08, h * 0.52)
      ..cubicTo(w * 0.04, h * 0.14, w * 0.50, h * 0.04, w * 0.86, h * 0.14)
      ..cubicTo(w * 0.99, h * 0.24, w * 0.96, h * 0.82, w * 0.72, h * 0.92)
      ..cubicTo(w * 0.42, h * 0.99, w * 0.10, h * 0.88, w * 0.07, h * 0.56);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant GreasePencilMarkPainter oldDelegate) =>
      oldDelegate.selected != selected || oldDelegate.color != color;
}

/// Reusable 35mm perforated sprocket hole row painter for contact sheets and
/// Guest Drop film-strip thumbnail rails.
class FilmSprocketRowPainter extends CustomPainter {
  const FilmSprocketRowPainter({
    this.holeColor = const Color(0x8CEFE2CD),
    this.inset = 6.0,
  });

  final Color holeColor;
  final double inset;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = holeColor;
    const holeW = 7.0;
    const holeH = 4.5;
    const step = 15.0;
    for (var x = 8.0; x < size.width - holeW - 6; x += step) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, inset, holeW, holeH),
          const Radius.circular(1.2),
        ),
        paint,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, size.height - inset - holeH, holeW, holeH),
          const Radius.circular(1.2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant FilmSprocketRowPainter oldDelegate) =>
      oldDelegate.holeColor != holeColor || oldDelegate.inset != inset;
}

/// Unified Wildlight floating SnackBar (Opus v0.5.1 §1.3):
/// floats above the bottom dock and Activity Pill, 2.5s single-line copy,
/// optional single action button.
void showWildlightSnackBar(
  BuildContext context,
  String message, {
  String? actionLabel,
  VoidCallback? onAction,
  bool isError = false,
  double bottomMargin = 92,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final c = context.sdColors;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      behavior: SnackBarBehavior.floating,
      duration: const Duration(milliseconds: 2500),
      margin: EdgeInsets.fromLTRB(16, 0, 16, bottomMargin),
      elevation: 6,
      backgroundColor: isError
          ? c.danger
          : (c.isDark ? const Color(0xFF26231D) : const Color(0xFF1A2820)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isError
              ? Colors.white24
              : (c.isDark ? const Color(0x33FF6A2C) : const Color(0x26FFF8EA)),
          width: 1,
        ),
      ),
      content: Text(
        message,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: Color(0xFFFFF8EA),
        ),
      ),
      action: (actionLabel != null && onAction != null)
          ? SnackBarAction(
              label: actionLabel,
              textColor: ShutterDropPalette.honey,
              onPressed: onAction,
            )
          : null,
    ),
  );
}
