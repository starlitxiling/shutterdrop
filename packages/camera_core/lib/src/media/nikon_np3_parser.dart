import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'cube_lut.dart';

/// Per-hue adjustment in Nikon Flexible Color Picture Control (`.NP3`).
class Np3ColorChannelAdj {
  const Np3ColorChannelAdj({
    this.hue = 0,
    this.chroma = 0,
    this.brightness = 0,
  });

  /// Signed delta (`-100..100`).
  final int hue;

  /// Signed delta (`-100..100`).
  final int chroma;

  /// Signed delta (`-100..100`).
  final int brightness;

  bool get isNeutral => hue == 0 && chroma == 0 && brightness == 0;
}

/// 3-way color grading wheel (Shadows / Midtones / Highlights) in `.NP3`.
class Np3ColorWheel {
  const Np3ColorWheel({
    this.hueDegrees = 0,
    this.chroma = 0,
    this.brightness = 0,
  });

  /// Hue angle `[0..360)`.
  final double hueDegrees;

  /// Chroma strength `[0..100]`.
  final int chroma;

  /// Brightness offset `[-100..100]`.
  final int brightness;

  bool get isNeutral => chroma == 0 && brightness == 0;
}

/// Nikon Imaging Cloud / NX Studio Flexible Color recipe (`.NP3`) model
/// that compiles to a real 3D [CubeLut] for Z5 & all ShutterDrop cameras.
class NikonNp3Recipe {
  const NikonNp3Recipe({
    required this.name,
    this.description = '',
    this.contrast = 0,
    this.brightness = 0,
    this.saturation = 0,
    this.clarity = 0,
    this.highlights = 0,
    this.shadows = 0,
    this.colorBlender = const <String, Np3ColorChannelAdj>{},
    this.shadowsWheel = const Np3ColorWheel(),
    this.midtonesWheel = const Np3ColorWheel(),
    this.highlightsWheel = const Np3ColorWheel(),
    this.gradingBlending = 50,
    this.gradingBalance = 0,
    this.toneCurvePoints = const <(double, double)>[],
  });

  static const List<String> channelOrder = <String>[
    'red',
    'orange',
    'yellow',
    'green',
    'cyan',
    'blue',
    'purple',
    'magenta',
  ];

  static const Map<String, double> _channelCentersDeg = <String, double>{
    'red': 0.0,
    'orange': 30.0,
    'yellow': 60.0,
    'green': 125.0,
    'cyan': 180.0,
    'blue': 235.0,
    'purple': 278.0,
    'magenta': 320.0,
  };

  final String name;
  final String description;
  final double contrast;
  final double brightness;
  final double saturation;
  final double clarity;
  final double highlights;
  final double shadows;
  final Map<String, Np3ColorChannelAdj> colorBlender;
  final Np3ColorWheel shadowsWheel;
  final Np3ColorWheel midtonesWheel;
  final Np3ColorWheel highlightsWheel;
  final double gradingBlending;
  final double gradingBalance;
  final List<(double x, double y)> toneCurvePoints;

  /// Compiles this Nikon Flexible Color recipe into a trilinear 3D [CubeLut].
  CubeLut compileToCubeLut({int size = 11}) {
    final sortedCurve = List<(double, double)>.from(toneCurvePoints)
      ..sort((a, b) => a.$1.compareTo(b.$1));

    return CubeLut.buildAnalytical3dLut(
      title: name,
      size: size,
      transform: (r, g, b) {
        // 1. Tone curve + shadows/highlights + contrast + brightness
        var lum = 0.299 * r + 0.587 * g + 0.114 * b;
        var outR = r;
        var outG = g;
        var outB = b;

        if (sortedCurve.length >= 2) {
          outR = _evalCurve(outR, sortedCurve);
          outG = _evalCurve(outG, sortedCurve);
          outB = _evalCurve(outB, sortedCurve);
        }

        if (highlights != 0 || shadows != 0 || contrast != 0 || brightness != 0) {
          final hiW = math.pow(lum.clamp(0.0, 1.0), 1.8).toDouble();
          final shW = math.pow((1.0 - lum).clamp(0.0, 1.0), 1.8).toDouble();
          final lumDelta =
              (highlights / 100.0) * 0.22 * hiW +
              (shadows / 100.0) * 0.22 * shW +
              (brightness / 100.0) * 0.14;

          double toneChannel(double v) {
            var x = (v + lumDelta).clamp(0.0, 1.0);
            if (contrast != 0) {
              final k = (contrast / 100.0) * 0.65;
              final sCurve = x * x * (3.0 - 2.0 * x);
              x = (x + (sCurve - x) * k).clamp(0.0, 1.0);
            }
            return x;
          }

          outR = toneChannel(outR);
          outG = toneChannel(outG);
          outB = toneChannel(outB);
        }

        // 2. 8-channel HSL Color Blender
        if (colorBlender.isNotEmpty || saturation != 0) {
          var (h, s, l) = _rgbToHsl(outR, outG, outB);
          if (colorBlender.isNotEmpty && s > 0.01) {
            var hueShift = 0.0;
            var chromaDelta = 0.0;
            var lumShift = 0.0;

            for (final entry in colorBlender.entries) {
              final adj = entry.value;
              if (adj.isNeutral) continue;
              final center = _channelCentersDeg[entry.key];
              if (center == null) continue;
              final dist = _angularDistanceDeg(h, center);
              if (dist >= 55.0) continue;
              // Raised-cosine angular falloff across 55 degrees.
              final weight = 0.5 * (1.0 + math.cos(dist * math.pi / 55.0));
              final satScale = s.clamp(0.0, 1.0);
              hueShift += (adj.hue / 100.0) * 28.0 * weight;
              chromaDelta += (adj.chroma / 100.0) * 0.55 * weight * satScale;
              lumShift += (adj.brightness / 100.0) * 0.14 * weight * satScale;
            }

            h = (h + hueShift) % 360.0;
            if (h < 0) h += 360.0;
            s = (s * (1.0 + chromaDelta)).clamp(0.0, 1.0);
            l = (l + lumShift).clamp(0.0, 1.0);
          }

          if (saturation != 0) {
            s = (s * (1.0 + saturation / 100.0)).clamp(0.0, 1.0);
          }
          (outR, outG, outB) = _hslToRgb(h, s, l);
        }

        // 3. 3-way Color Grading wheels (Shadows / Midtones / Highlights)
        if (!shadowsWheel.isNeutral ||
            !midtonesWheel.isNeutral ||
            !highlightsWheel.isNeutral) {
          lum = 0.299 * outR + 0.587 * outG + 0.114 * outB;
          final balanceShift = (gradingBalance / 100.0) * 0.2;
          final shiftedLum = (lum + balanceShift).clamp(0.0, 1.0);
          final shWeight = math.pow((1.0 - shiftedLum), 1.6).toDouble();
          final hiWeight = math.pow(shiftedLum, 1.6).toDouble();
          final midWeight = (1.0 - (shiftedLum - 0.5).abs() * 2.0).clamp(0.0, 1.0);
          final blendFactor = (gradingBlending / 100.0).clamp(0.15, 1.0);

          (outR, outG, outB) = _applyWheelTint(
            outR,
            outG,
            outB,
            shadowsWheel,
            shWeight * blendFactor,
          );
          (outR, outG, outB) = _applyWheelTint(
            outR,
            outG,
            outB,
            midtonesWheel,
            midWeight * blendFactor,
          );
          (outR, outG, outB) = _applyWheelTint(
            outR,
            outG,
            outB,
            highlightsWheel,
            hiWeight * blendFactor,
          );
        }

        return (
          outR.clamp(0.0, 1.0),
          outG.clamp(0.0, 1.0),
          outB.clamp(0.0, 1.0),
        );
      },
    );
  }

  /// Serializes this recipe to a binary Nikon `.NP3`-layout buffer.
  Uint8List encodeToNp3Bytes() {
    final buf = Uint8List(900);
    // Signature + version tag
    buf.setRange(0, 4, [0x4E, 0x50, 0x33, 0x00]); // "NP3\0"
    buf[4] = 0x03;
    buf[5] = 0x01;

    // Name (0x0010..0x004F) and Description (0x00B0..0x012F)
    final nameBytes = utf8.encode(name);
    final nameLen = math.min(nameBytes.length, 60);
    buf.setRange(0x10, 0x10 + nameLen, nameBytes.sublist(0, nameLen));

    final descBytes = utf8.encode(description);
    final descLen = math.min(descBytes.length, 110);
    buf.setRange(0xB0, 0xB0 + descLen, descBytes.sublist(0, descLen));

    // Core sliders encoded as 128 + value
    int encSigned(num v) => (128 + v.round()).clamp(1, 255);
    buf[0x52] = encSigned(0); // Sharpening neutral
    buf[0x92] = encSigned(clarity);
    buf[0x13E] = encSigned(contrast);
    buf[0x140] = encSigned(brightness);
    buf[0x142] = encSigned(saturation);
    buf[0x144] = encSigned(highlights);
    buf[0x146] = encSigned(shadows);

    // Color Blender 8 channels x 3 bytes starting at 0x0150
    for (var i = 0; i < channelOrder.length; i++) {
      final ch = colorBlender[channelOrder[i]] ?? const Np3ColorChannelAdj();
      final off = 0x0150 + i * 3;
      buf[off] = encSigned(ch.hue);
      buf[off + 1] = encSigned(ch.chroma);
      buf[off + 2] = encSigned(ch.brightness);
    }

    // Color Grading wheels (Shadows 0x168, Midtones 0x170, Highlights 0x178)
    void writeWheel(int off, Np3ColorWheel w) {
      final hueInt = w.hueDegrees.round() % 360;
      buf[off] = hueInt & 0xFF;
      buf[off + 1] = (hueInt >> 8) & 0xFF;
      buf[off + 2] = encSigned(w.chroma);
      buf[off + 3] = encSigned(w.brightness);
    }

    writeWheel(0x168, shadowsWheel);
    writeWheel(0x170, midtonesWheel);
    writeWheel(0x178, highlightsWheel);
    buf[0x180] = encSigned(gradingBlending);
    buf[0x182] = encSigned(gradingBalance);

    // Optional tone curve points starting at 0x0245: [count, (x*255, y*255)...]
    final ptCount = math.min(toneCurvePoints.length, 32);
    buf[0x245] = ptCount;
    for (var i = 0; i < ptCount; i++) {
      final (x, y) = toneCurvePoints[i];
      buf[0x246 + i * 2] = (x * 255.0).round().clamp(0, 255);
      buf[0x247 + i * 2] = (y * 255.0).round().clamp(0, 255);
    }

    return buf;
  }

  static (double, double, double) _applyWheelTint(
    double r,
    double g,
    double b,
    Np3ColorWheel wheel,
    double weight,
  ) {
    if (wheel.isNeutral || weight <= 0.0001) return (r, g, b);
    final (tr, tg, tb) = _hslToRgb(wheel.hueDegrees, 1.0, 0.5);
    final strength = (wheel.chroma / 100.0) * 0.24 * weight;
    final lumAdj = (wheel.brightness / 100.0) * 0.12 * weight;
    return (
      (r + (tr - 0.5) * strength + lumAdj).clamp(0.0, 1.0),
      (g + (tg - 0.5) * strength + lumAdj).clamp(0.0, 1.0),
      (b + (tb - 0.5) * strength + lumAdj).clamp(0.0, 1.0),
    );
  }

  static double _evalCurve(double x, List<(double, double)> pts) {
    if (x <= pts.first.$1) return pts.first.$2;
    if (x >= pts.last.$1) return pts.last.$2;
    for (var i = 0; i < pts.length - 1; i++) {
      final (x0, y0) = pts[i];
      final (x1, y1) = pts[i + 1];
      if (x >= x0 && x <= x1) {
        final span = x1 - x0;
        if (span <= 1e-6) return y1;
        final t = ((x - x0) / span).clamp(0.0, 1.0);
        // Smoothstep easing between control nodes
        final smoothT = t * t * (3.0 - 2.0 * t);
        return (y0 + (y1 - y0) * smoothT).clamp(0.0, 1.0);
      }
    }
    return x;
  }

  static double _angularDistanceDeg(double a, double b) {
    final diff = (a - b).abs() % 360.0;
    return diff > 180.0 ? 360.0 - diff : diff;
  }

  static (double h, double s, double l) _rgbToHsl(double r, double g, double b) {
    final maxV = math.max(r, math.max(g, b));
    final minV = math.min(r, math.min(g, b));
    final l = (maxV + minV) / 2.0;
    if ((maxV - minV).abs() < 1e-6) {
      return (0.0, 0.0, l);
    }
    final d = maxV - minV;
    final s = l > 0.5 ? d / (2.0 - maxV - minV) : d / (maxV + minV);
    double h;
    if (maxV == r) {
      h = (g - b) / d + (g < b ? 6.0 : 0.0);
    } else if (maxV == g) {
      h = (b - r) / d + 2.0;
    } else {
      h = (r - g) / d + 4.0;
    }
    return (h * 60.0, s.clamp(0.0, 1.0), l.clamp(0.0, 1.0));
  }

  static (double r, double g, double b) _hslToRgb(double h, double s, double l) {
    if (s <= 1e-6) return (l, l, l);
    double hue2rgb(double p, double q, double t) {
      var tt = t;
      if (tt < 0) tt += 1;
      if (tt > 1) tt -= 1;
      if (tt < 1 / 6) return p + (q - p) * 6 * tt;
      if (tt < 1 / 2) return q;
      if (tt < 2 / 3) return p + (q - p) * (2 / 3 - tt) * 6;
      return p;
    }

    final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    final p = 2 * l - q;
    final hk = (h % 360.0) / 360.0;
    return (
      hue2rgb(p, q, hk + 1 / 3).clamp(0.0, 1.0),
      hue2rgb(p, q, hk).clamp(0.0, 1.0),
      hue2rgb(p, q, hk - 1 / 3).clamp(0.0, 1.0),
    );
  }
}

/// Binary parser for Nikon Flexible Color Picture Control (`.NP3`) files.
abstract final class NikonNp3Parser {
  static bool looksLikeNp3(Uint8List bytes, {String? filename}) {
    if (filename != null && filename.toLowerCase().endsWith('.np3')) {
      return bytes.length >= 388;
    }
    if (bytes.length < 388) return false;
    final magic = String.fromCharCodes(bytes.sublist(0, 3));
    return magic == 'NP3' || magic == 'NCP';
  }

  static NikonNp3Recipe parse(Uint8List bytes, {String? fallbackName}) {
    if (bytes.length < 388) {
      throw FormatException(
        'Invalid .NP3 file (${bytes.length} bytes < 388 minimum bytes)',
      );
    }

    final cleanFallback = _stripExtension(fallbackName ?? 'Nikon Cloud .NP3');
    final headerName = _extractZeroTerminatedString(bytes, 0x10, 60) ??
        _scanPrintableTitle(bytes) ??
        cleanFallback;
    final headerDesc = _extractZeroTerminatedString(bytes, 0xB0, 110) ??
        'Nikon Imaging Cloud Flexible Color';

    int decSigned(int offset, {int min = -100, int max = 100}) {
      if (offset >= bytes.length) return 0;
      final raw = bytes[offset];
      if (raw == 0) return 0; // Unset / zero-padded byte in NX exports
      return (raw - 128).clamp(min, max);
    }

    final clarity = decSigned(0x92).toDouble();
    final contrast = decSigned(0x13E).toDouble();
    final brightness = decSigned(0x140).toDouble();
    final saturation = decSigned(0x142).toDouble();
    final highlights = decSigned(0x144).toDouble();
    final shadows = decSigned(0x146).toDouble();

    final blender = <String, Np3ColorChannelAdj>{};
    for (var i = 0; i < NikonNp3Recipe.channelOrder.length; i++) {
      final off = 0x0150 + i * 3;
      if (off + 2 >= bytes.length) break;
      final adj = Np3ColorChannelAdj(
        hue: decSigned(off),
        chroma: decSigned(off + 1),
        brightness: decSigned(off + 2),
      );
      if (!adj.isNeutral) {
        blender[NikonNp3Recipe.channelOrder[i]] = adj;
      }
    }

    Np3ColorWheel readWheel(int off) {
      if (off + 3 >= bytes.length) return const Np3ColorWheel();
      final rawHue = bytes[off] | (bytes[off + 1] << 8);
      final chroma = decSigned(off + 2, min: 0, max: 100);
      final bright = decSigned(off + 3);
      return Np3ColorWheel(
        hueDegrees: (rawHue % 360).toDouble(),
        chroma: chroma,
        brightness: bright,
      );
    }

    final shadowsWheel = readWheel(0x168);
    final midtonesWheel = readWheel(0x170);
    final highlightsWheel = readWheel(0x178);
    final rawBlending = decSigned(0x180, min: 0, max: 100);
    final gradingBlending = rawBlending == 0 ? 50.0 : rawBlending.toDouble();
    final gradingBalance = decSigned(0x182).toDouble();

    final curvePoints = <(double, double)>[];
    if (bytes.length > 0x246) {
      final ptCount = bytes[0x245];
      if (ptCount >= 2 && ptCount <= 32 && 0x246 + ptCount * 2 <= bytes.length) {
        for (var i = 0; i < ptCount; i++) {
          final x = bytes[0x246 + i * 2] / 255.0;
          final y = bytes[0x247 + i * 2] / 255.0;
          curvePoints.add((x, y));
        }
      }
    }

    return NikonNp3Recipe(
      name: headerName,
      description: headerDesc,
      contrast: contrast,
      brightness: brightness,
      saturation: saturation,
      clarity: clarity,
      highlights: highlights,
      shadows: shadows,
      colorBlender: blender,
      shadowsWheel: shadowsWheel,
      midtonesWheel: midtonesWheel,
      highlightsWheel: highlightsWheel,
      gradingBlending: gradingBlending,
      gradingBalance: gradingBalance,
      toneCurvePoints: curvePoints,
    );
  }

  static String? _extractZeroTerminatedString(
    Uint8List bytes,
    int offset,
    int maxLen,
  ) {
    if (offset >= bytes.length) return null;
    final endLimit = math.min(bytes.length, offset + maxLen);
    final slice = <int>[];
    for (var i = offset; i < endLimit; i++) {
      final b = bytes[i];
      if (b == 0) break;
      slice.add(b);
    }
    if (slice.isEmpty) return null;
    try {
      final decoded = utf8.decode(slice).trim();
      final printable = RegExp(r'^[\x20-\x7E\u4E00-\u9FFF·\-_ ]+$');
      if (decoded.length >= 2 && printable.hasMatch(decoded)) {
        return decoded;
      }
    } catch (_) {}
    return null;
  }

  static String? _scanPrintableTitle(Uint8List bytes) {
    final limit = math.min(bytes.length, 0x90);
    var run = <int>[];
    for (var i = 0x10; i < limit; i++) {
      final b = bytes[i];
      if (b >= 0x20 && b <= 0x7E) {
        run.add(b);
      } else {
        if (run.length >= 4) {
          return String.fromCharCodes(run).trim();
        }
        run = <int>[];
      }
    }
    if (run.length >= 4) {
      return String.fromCharCodes(run).trim();
    }
    return null;
  }

  static String _stripExtension(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }
}
