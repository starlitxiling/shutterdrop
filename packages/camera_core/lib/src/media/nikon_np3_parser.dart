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

  Map<String, Object?> toJson() => <String, Object?>{
        'hue': hue,
        'chroma': chroma,
        'brightness': brightness,
      };

  static Np3ColorChannelAdj fromJson(Map<String, Object?> map) {
    return Np3ColorChannelAdj(
      hue: ((map['hue'] as num?)?.round() ?? 0).clamp(-100, 100),
      chroma: ((map['chroma'] as num?)?.round() ?? 0).clamp(-100, 100),
      brightness: ((map['brightness'] as num?)?.round() ?? 0).clamp(-100, 100),
    );
  }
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

  Map<String, Object?> toJson() => <String, Object?>{
        'hueDegrees': hueDegrees,
        'chroma': chroma,
        'brightness': brightness,
      };

  static Np3ColorWheel fromJson(Map<String, Object?> map) {
    return Np3ColorWheel(
      hueDegrees: ((map['hueDegrees'] as num?)?.toDouble() ?? 0.0) % 360.0,
      chroma: ((map['chroma'] as num?)?.round() ?? 0).clamp(0, 100),
      brightness: ((map['brightness'] as num?)?.round() ?? 0).clamp(-100, 100),
    );
  }
}

/// Nikon Imaging Cloud / NX Studio Flexible Color recipe (`.NP3`) & Lightroom
/// `.xmp` unified parametric grading model.
///
/// Compiles into a `33³` tetrahedral 3D [CubeLut] using:
/// - Linear sRGB + OKLab perceptual luminance/chroma/hue color space
/// - Photometric panchromatic silver-halide channel weights for monochrome
/// - Endpoint-anchored Bernstein shadow/highlight kernels & gamma brightness
/// - Fritsch–Carlson monotonic cubic Hermite spline (PCHIP) tone curves
/// - Toe & shoulder rolled-off 3-way split-toning wheels
/// - Hue-preserving OKLab gamut roll-off so skin tones and highlights stay clean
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
    this.whites = 0,
    this.blacks = 0,
    this.temperature = 0,
    this.tint = 0,
    this.blackLift = 0.0,
    this.isMonochrome = false,
    this.monochromeWeights,
    this.colorBlender = const <String, Np3ColorChannelAdj>{},
    this.shadowsWheel = const Np3ColorWheel(),
    this.midtonesWheel = const Np3ColorWheel(),
    this.highlightsWheel = const Np3ColorWheel(),
    this.gradingBlending = 50,
    this.gradingBalance = 0,
    this.toneCurvePoints = const <(double, double)>[],
    this.redCurvePoints = const <(double, double)>[],
    this.greenCurvePoints = const <(double, double)>[],
    this.blueCurvePoints = const <(double, double)>[],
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
  final double whites;
  final double blacks;

  /// Relative white-balance warm/cool shift (`-100..100`).
  final double temperature;

  /// Relative green/magenta white-balance tint (`-100..100`).
  final double tint;

  /// Explicit matte-film black floor lift (`0.0..0.12`, default `0.0`).
  /// Keeps D-max pure black anchored unless intentionally lifted for faded-matte looks.
  final double blackLift;

  /// Forces photometric monochrome output when `true` (also triggered when
  /// [saturation] <= -99.5 or [monochromeWeights] is provided).
  final bool isMonochrome;

  /// Optional panchromatic silver-halide linear-light channel weights `(wR, wG, wB)`.
  /// Automatically normalized to sum to `1.0`.
  final (double r, double g, double b)? monochromeWeights;

  final Map<String, Np3ColorChannelAdj> colorBlender;
  final Np3ColorWheel shadowsWheel;
  final Np3ColorWheel midtonesWheel;
  final Np3ColorWheel highlightsWheel;
  final double gradingBlending;
  final double gradingBalance;
  final List<(double x, double y)> toneCurvePoints;
  final List<(double x, double y)> redCurvePoints;
  final List<(double x, double y)> greenCurvePoints;
  final List<(double x, double y)> blueCurvePoints;

  bool get effectiveMonochrome =>
      isMonochrome || monochromeWeights != null || saturation <= -99.5;

  /// Compiles this recipe into a high-precision 3D [CubeLut] (default `33³`).
  CubeLut compileToCubeLut({int size = 33}) {
    final masterCurve = _PchipCurve.tryBuild(toneCurvePoints);
    final redCurve = _PchipCurve.tryBuild(redCurvePoints);
    final greenCurve = _PchipCurve.tryBuild(greenCurvePoints);
    final blueCurve = _PchipCurve.tryBuild(blueCurvePoints);

    final mono = effectiveMonochrome;
    var wR = 0.2126;
    var wG = 0.7152;
    var wB = 0.0722;
    if (monochromeWeights != null) {
      final (rawR, rawG, rawB) = monochromeWeights!;
      final sum = rawR + rawG + rawB;
      if (sum > 1e-6) {
        wR = rawR / sum;
        wG = rawG / sum;
        wB = rawB / sum;
      }
    }

    // Precompute unit OKLab chroma directions for the 3 grading wheels.
    final shTintDir = shadowsWheel.isNeutral
        ? (0.0, 0.0)
        : _wheelOklabDir(shadowsWheel.hueDegrees);
    final midTintDir = midtonesWheel.isNeutral
        ? (0.0, 0.0)
        : _wheelOklabDir(midtonesWheel.hueDegrees);
    final hiTintDir = highlightsWheel.isNeutral
        ? (0.0, 0.0)
        : _wheelOklabDir(highlightsWheel.hueDegrees);

    final hasToneWork = contrast != 0 ||
        brightness != 0 ||
        highlights != 0 ||
        shadows != 0 ||
        whites != 0 ||
        blacks != 0 ||
        blackLift > 0 ||
        masterCurve != null;
    final hasWb = temperature != 0 || tint != 0;
    final hasWheels = !shadowsWheel.isNeutral ||
        !midtonesWheel.isNeutral ||
        !highlightsWheel.isNeutral;
    final clampedBlackLift = blackLift.clamp(0.0, 0.12);
    final gammaExp = brightness != 0
        ? math.pow(2.0, -(brightness / 100.0) * 0.45).toDouble()
        : 1.0;

    return CubeLut.buildAnalytical3dLut(
      title: name,
      size: size,
      transform: (r, g, b) {
        var outR = r;
        var outG = g;
        var outB = b;

        // Optional per-channel RGB curves (Lightroom ToneCurvePV2012Red/Green/Blue).
        if (redCurve != null) outR = redCurve.eval(outR);
        if (greenCurve != null) outG = greenCurve.eval(outG);
        if (blueCurve != null) outB = blueCurve.eval(outB);

        // Linear sRGB conversion for physically accurate WB and monochrome weighting.
        var linR = _srgbToLinear(outR);
        var linG = _srgbToLinear(outG);
        var linB = _srgbToLinear(outB);

        // Step 0: Relative White Balance (temperature / tint) in linear light,
        // rolled off gently near pure white so white highlights stay clean.
        if (hasWb) {
          final ySrgb = (0.2126 * outR + 0.7152 * outG + 0.0722 * outB)
              .clamp(0.0, 1.0);
          final wbEnv = 1.0 - 0.85 * _smoothstep(0.86, 1.0, ySrgb);
          final tempShift = (temperature / 100.0) * 0.24 * wbEnv;
          final tintShift = (tint / 100.0) * 0.16 * wbEnv;
          final gR = (1.0 + tempShift + tintShift * 0.35).clamp(0.55, 1.55);
          final gG = (1.0 - tintShift * 0.70).clamp(0.55, 1.55);
          final gB = (1.0 - tempShift + tintShift * 0.35).clamp(0.55, 1.55);
          // Normalize luminance gain so WB shift doesn't overexpose/underexpose.
          final lumNorm = 0.2126 * gR + 0.7152 * gG + 0.0722 * gB;
          linR = (linR * gR / lumNorm).clamp(0.0, 1.0);
          linG = (linG * gG / lumNorm).clamp(0.0, 1.0);
          linB = (linB * gB / lumNorm).clamp(0.0, 1.0);
          outR = _linearToSrgb(linR);
          outG = _linearToSrgb(linG);
          outB = _linearToSrgb(linB);
        }

        // Step 1: Photometric Monochrome conversion (replaces broken HSL (max+min)/2!).
        if (mono) {
          final yLin = (wR * linR + wG * linG + wB * linB).clamp(0.0, 1.0);
          var ySrgb = _linearToSrgb(yLin);
          if (hasToneWork) {
            ySrgb = _shapeToneLuminance(
              ySrgb,
              masterCurve: masterCurve,
              gammaExp: gammaExp,
            );
          }
          // Monochrome still honors optional subtle split-toning wheels (e.g. selenium/warmtone).
          if (hasWheels) {
            final l0 = _srgbToOklabL(ySrgb);
            var okL = l0;
            var okA = 0.0;
            var okB = 0.0;
            (okL, okA, okB) = _applyAllWheelsOklab(
              okL,
              okA,
              okB,
              shTintDir,
              midTintDir,
              hiTintDir,
            );
            final (wr, wg, wb) = _oklabToSrgbGamutSafe(okL, okA, okB);
            return _applyBlackLiftSrgb(wr, wg, wb, clampedBlackLift);
          }
          final v = ySrgb.clamp(0.0, 1.0);
          return _applyBlackLiftSrgb(v, v, v, clampedBlackLift);
        }

        // Capture intuitive HSV hue/sat before OKLab transform for 8-channel blender.
        final (hsvH, hsvS) = _rgbToHueSat(outR, outG, outB);

        // Convert to perceptual OKLab (L in [0..1], a, b).
        var (okL, okA, okB) = _linearSrgbToOklab(linR, linG, linB);
        final origL = okL;

        // Step 2: Endpoint-anchored Tone Shaping on perceptual luminance L.
        if (hasToneWork) {
          final targetL = _shapeToneLuminance(
            okL,
            masterCurve: masterCurve,
            gammaExp: gammaExp,
          );
          // Scale chroma smoothly with luminance change so shadow lifts stay rich
          // (no gray plastic wash) and compressed highlights desaturate organically.
          if (origL > 1e-4) {
            final ratio = (targetL / origL).clamp(0.5, 1.8);
            final chromaScale = math.pow(ratio, 0.32).toDouble().clamp(0.80, 1.16);
            okA *= chromaScale;
            okB *= chromaScale;
          }
          okL = targetL;
        }

        // Step 3: 8-channel Color Blender & global Saturation in OKLab.
        if (colorBlender.isNotEmpty || saturation != 0) {
          var okC = math.sqrt(okA * okA + okB * okB);
          var okH = math.atan2(okB, okA);

          if (colorBlender.isNotEmpty && okC > 1e-4 && hsvS > 0.01) {
            var hueShiftDeg = 0.0;
            var chromaDelta = 0.0;
            var lumShift = 0.0;

            for (final entry in colorBlender.entries) {
              final adj = entry.value;
              if (adj.isNeutral) continue;
              final center = _channelCentersDeg[entry.key];
              if (center == null) continue;
              final dist = _angularDistanceDeg(hsvH, center);
              if (dist >= 55.0) continue;
              final weight = 0.5 * (1.0 + math.cos(dist * math.pi / 55.0));
              final satScale = hsvS.clamp(0.0, 1.0);
              hueShiftDeg += (adj.hue / 100.0) * 24.0 * weight;
              chromaDelta += (adj.chroma / 100.0) * 0.44 * weight * satScale;
              lumShift += (adj.brightness / 100.0) * 0.095 * weight * satScale;
            }

            // Smooth gates protect pure black, pure white, and neutral grays.
            final chromaGate = _smoothstep(0.012, 0.055, okC);
            final lumGate = _smoothstep(0.03, 0.14, okL) *
                (1.0 - _smoothstep(0.88, 0.995, okL));

            okH += (hueShiftDeg * math.pi / 180.0) * chromaGate;
            okC = (okC * (1.0 + chromaDelta * chromaGate)).clamp(0.0, 0.42);
            okL = (okL + lumShift * chromaGate * lumGate).clamp(0.0, 1.0);
          }

          if (saturation != 0) {
            final satFactor = (1.0 + saturation / 100.0).clamp(0.0, 1.9);
            okC = (okC * satFactor).clamp(0.0, 0.42);
          }

          okA = okC * math.cos(okH);
          okB = okC * math.sin(okH);
        }

        // Step 4: 3-way Color Grading Wheels with Toe & Shoulder roll-off envelopes.
        if (hasWheels) {
          (okL, okA, okB) = _applyAllWheelsOklab(
            okL,
            okA,
            okB,
            shTintDir,
            midTintDir,
            hiTintDir,
          );
        }

        // Step 5: Hue-preserving gamut-safe OKLab -> Linear sRGB -> sRGB + optional matte black lift.
        final (sr, sg, sb) = _oklabToSrgbGamutSafe(okL, okA, okB);
        return _applyBlackLiftSrgb(sr, sg, sb, clampedBlackLift);
      },
    );
  }

  static (double, double, double) _applyBlackLiftSrgb(
    double r,
    double g,
    double b,
    double lift,
  ) {
    if (lift <= 0.0) return (r, g, b);
    final scale = 1.0 - lift;
    return (
      (lift + scale * r).clamp(0.0, 1.0),
      (lift + scale * g).clamp(0.0, 1.0),
      (lift + scale * b).clamp(0.0, 1.0),
    );
  }

  double _shapeToneLuminance(
    double yIn, {
    required _PchipCurve? masterCurve,
    required double gammaExp,
  }) {
    var y = yIn.clamp(0.0, 1.0);

    // 1. Custom PCHIP master tone curve (strictly monotonic, zero staircase).
    if (masterCurve != null) {
      y = masterCurve.eval(y);
    }

    // 2. Endpoint-anchored Gamma brightness (`0 -> 0`, `1 -> 1`).
    if (gammaExp != 1.0 && y > 0.0 && y < 1.0) {
      y = math.pow(y, gammaExp).toDouble().clamp(0.0, 1.0);
    }

    // 3. Endpoint-anchored Bernstein Shadows (peak at 0.25) & Highlights (peak at 0.75).
    if (shadows != 0 || highlights != 0) {
      final inv = 1.0 - y;
      final wSh = (64.0 / 27.0) * y * inv * inv * inv;
      final wHi = (64.0 / 27.0) * y * y * y * inv;
      y = (y + (shadows / 100.0) * 0.20 * wSh + (highlights / 100.0) * 0.20 * wHi)
          .clamp(0.0, 1.0);
    }

    // 4. Optional Lightroom Blacks & Whites soft shoulder/toe shaping.
    if (blacks != 0 || whites != 0) {
      final inv = 1.0 - y;
      final wBlk = inv * inv * inv * _smoothstep(0.0, 0.06, y);
      final wWht = y * y * y * (1.0 - _smoothstep(0.94, 1.0, y));
      y = (y + (blacks / 100.0) * 0.10 * wBlk + (whites / 100.0) * 0.10 * wWht)
          .clamp(0.0, 1.0);
    }

    // 5. Endpoint-anchored smooth S-curve contrast (`0 -> 0`, `1 -> 1`).
    if (contrast != 0) {
      final k = (contrast / 100.0) * 0.62;
      final sCurve = y * y * (3.0 - 2.0 * y);
      y = (y + (sCurve - y) * k).clamp(0.0, 1.0);
    }

    return y;
  }

  (double, double, double) _applyAllWheelsOklab(
    double okL,
    double okA,
    double okB,
    (double, double) shDir,
    (double, double) midDir,
    (double, double) hiDir,
  ) {
    final balanceShift = (gradingBalance / 100.0) * 0.18;
    final shifted = (okL + balanceShift).clamp(0.0, 1.0);

    // Toe & shoulder envelopes keep pure black (0) and pure white (1) clean.
    final toeEnv = _smoothstep(0.0, 0.10, okL);
    final shoulderEnv = 1.0 - 0.92 * _smoothstep(0.82, 1.0, okL);
    final blendFactor = (gradingBlending / 100.0).clamp(0.15, 1.0);

    final shW = math.pow(1.0 - shifted, 1.6).toDouble() * toeEnv * blendFactor;
    final hiW = math.pow(shifted, 1.6).toDouble() * shoulderEnv * blendFactor;
    final midW = (1.0 - (shifted - 0.5).abs() * 2.0).clamp(0.0, 1.0) *
        toeEnv *
        shoulderEnv *
        blendFactor;

    var l = okL;
    var a = okA;
    var b = okB;

    if (!shadowsWheel.isNeutral && shW > 1e-5) {
      final s = (shadowsWheel.chroma / 100.0) * 0.052 * shW;
      a += shDir.$1 * s;
      b += shDir.$2 * s;
      l = (l + (shadowsWheel.brightness / 100.0) * 0.075 * shW).clamp(0.0, 1.0);
    }
    if (!midtonesWheel.isNeutral && midW > 1e-5) {
      final s = (midtonesWheel.chroma / 100.0) * 0.052 * midW;
      a += midDir.$1 * s;
      b += midDir.$2 * s;
      l = (l + (midtonesWheel.brightness / 100.0) * 0.075 * midW).clamp(0.0, 1.0);
    }
    if (!highlightsWheel.isNeutral && hiW > 1e-5) {
      final s = (highlightsWheel.chroma / 100.0) * 0.050 * hiW;
      a += hiDir.$1 * s;
      b += hiDir.$2 * s;
      l = (l + (highlightsWheel.brightness / 100.0) * 0.070 * hiW).clamp(0.0, 1.0);
    }

    return (l, a, b);
  }

  /// Serializes this recipe to compact JSON (~300–600 bytes) for persistence.
  Map<String, Object?> toJson() => <String, Object?>{
        'name': name,
        'description': description,
        'contrast': contrast,
        'brightness': brightness,
        'saturation': saturation,
        'clarity': clarity,
        'highlights': highlights,
        'shadows': shadows,
        if (whites != 0) 'whites': whites,
        if (blacks != 0) 'blacks': blacks,
        if (temperature != 0) 'temperature': temperature,
        if (tint != 0) 'tint': tint,
        if (blackLift != 0) 'blackLift': blackLift,
        if (isMonochrome) 'isMonochrome': isMonochrome,
        if (monochromeWeights != null)
          'monochromeWeights': <double>[
            monochromeWeights!.$1,
            monochromeWeights!.$2,
            monochromeWeights!.$3,
          ],
        if (colorBlender.isNotEmpty)
          'colorBlender': <String, Object?>{
            for (final e in colorBlender.entries) e.key: e.value.toJson(),
          },
        if (!shadowsWheel.isNeutral) 'shadowsWheel': shadowsWheel.toJson(),
        if (!midtonesWheel.isNeutral) 'midtonesWheel': midtonesWheel.toJson(),
        if (!highlightsWheel.isNeutral)
          'highlightsWheel': highlightsWheel.toJson(),
        'gradingBlending': gradingBlending,
        'gradingBalance': gradingBalance,
        if (toneCurvePoints.isNotEmpty)
          'toneCurvePoints': <List<double>>[
            for (final p in toneCurvePoints) <double>[p.$1, p.$2],
          ],
        if (redCurvePoints.isNotEmpty)
          'redCurvePoints': <List<double>>[
            for (final p in redCurvePoints) <double>[p.$1, p.$2],
          ],
        if (greenCurvePoints.isNotEmpty)
          'greenCurvePoints': <List<double>>[
            for (final p in greenCurvePoints) <double>[p.$1, p.$2],
          ],
        if (blueCurvePoints.isNotEmpty)
          'blueCurvePoints': <List<double>>[
            for (final p in blueCurvePoints) <double>[p.$1, p.$2],
          ],
      };

  static NikonNp3Recipe fromJson(Map<String, Object?> map) {
    List<(double, double)> parseCurve(Object? raw) {
      if (raw is! List) return const <(double, double)>[];
      final out = <(double, double)>[];
      for (final item in raw) {
        if (item is List && item.length >= 2) {
          final x = (item[0] as num?)?.toDouble();
          final y = (item[1] as num?)?.toDouble();
          if (x != null && y != null) {
            out.add((x.clamp(0.0, 1.0), y.clamp(0.0, 1.0)));
          }
        }
      }
      return out;
    }

    (double, double, double)? parseMonoWeights(Object? raw) {
      if (raw is List && raw.length >= 3) {
        final r = (raw[0] as num?)?.toDouble();
        final g = (raw[1] as num?)?.toDouble();
        final b = (raw[2] as num?)?.toDouble();
        if (r != null && g != null && b != null) {
          return (r, g, b);
        }
      }
      return null;
    }

    final blender = <String, Np3ColorChannelAdj>{};
    final rawBlender = map['colorBlender'];
    if (rawBlender is Map) {
      for (final e in rawBlender.entries) {
        final rawVal = e.value;
        if (rawVal is Map) {
          final adj = Np3ColorChannelAdj.fromJson(
            rawVal.cast<String, Object?>(),
          );
          if (!adj.isNeutral) {
            blender[e.key.toString()] = adj;
          }
        }
      }
    }

    Np3ColorWheel parseWheel(Object? raw) {
      if (raw is Map) {
        return Np3ColorWheel.fromJson(raw.cast<String, Object?>());
      }
      return const Np3ColorWheel();
    }

    return NikonNp3Recipe(
      name: map['name']?.toString() ?? 'Custom Recipe',
      description: map['description']?.toString() ?? '',
      contrast: (map['contrast'] as num?)?.toDouble() ?? 0.0,
      brightness: (map['brightness'] as num?)?.toDouble() ?? 0.0,
      saturation: (map['saturation'] as num?)?.toDouble() ?? 0.0,
      clarity: (map['clarity'] as num?)?.toDouble() ?? 0.0,
      highlights: (map['highlights'] as num?)?.toDouble() ?? 0.0,
      shadows: (map['shadows'] as num?)?.toDouble() ?? 0.0,
      whites: (map['whites'] as num?)?.toDouble() ?? 0.0,
      blacks: (map['blacks'] as num?)?.toDouble() ?? 0.0,
      temperature: (map['temperature'] as num?)?.toDouble() ?? 0.0,
      tint: (map['tint'] as num?)?.toDouble() ?? 0.0,
      blackLift: (map['blackLift'] as num?)?.toDouble() ?? 0.0,
      isMonochrome: map['isMonochrome'] == true,
      monochromeWeights: parseMonoWeights(map['monochromeWeights']),
      colorBlender: blender,
      shadowsWheel: parseWheel(map['shadowsWheel']),
      midtonesWheel: parseWheel(map['midtonesWheel']),
      highlightsWheel: parseWheel(map['highlightsWheel']),
      gradingBlending: (map['gradingBlending'] as num?)?.toDouble() ?? 50.0,
      gradingBalance: (map['gradingBalance'] as num?)?.toDouble() ?? 0.0,
      toneCurvePoints: parseCurve(map['toneCurvePoints']),
      redCurvePoints: parseCurve(map['redCurvePoints']),
      greenCurvePoints: parseCurve(map['greenCurvePoints']),
      blueCurvePoints: parseCurve(map['blueCurvePoints']),
    );
  }

  /// Serializes this recipe to a binary Nikon `.NP3`/`.NCP`-layout buffer
  /// using the standard `"NCP\0"` header magic expected by NX Studio & cameras.
  Uint8List encodeToNp3Bytes() {
    final buf = Uint8List(900);
    // Standard Nikon Picture Control header magic ("NCP\0") + version tag.
    buf.setRange(0, 4, [0x4E, 0x43, 0x50, 0x00]); // "NCP\0"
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
    buf[0x142] = encSigned(effectiveMonochrome ? -100 : saturation);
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

  // --- Color Space & Interpolation Math Helpers ---

  static double _smoothstep(double edge0, double edge1, double x) {
    final t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
  }

  static double _srgbToLinear(double c) {
    final x = c.clamp(0.0, 1.0);
    if (x <= 0.04045) return x / 12.92;
    return math.pow((x + 0.055) / 1.055, 2.4).toDouble();
  }

  static double _linearToSrgb(double c) {
    final x = c.clamp(0.0, 1.0);
    if (x <= 0.0031308) return 12.92 * x;
    return (1.055 * math.pow(x, 1.0 / 2.4).toDouble() - 0.055).clamp(0.0, 1.0);
  }

  static double _cbrt(double x) {
    if (x <= 0.0) return 0.0;
    return math.pow(x, 1.0 / 3.0).toDouble();
  }

  static double _srgbToOklabL(double graySrgb) {
    final lin = _srgbToLinear(graySrgb);
    return _cbrt(lin);
  }

  static (double l, double a, double b) _linearSrgbToOklab(
    double r,
    double g,
    double b,
  ) {
    final l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
    final m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
    final s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;

    final l_ = _cbrt(l);
    final m_ = _cbrt(m);
    final s_ = _cbrt(s);

    return (
      0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
      1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
      0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_,
    );
  }

  static (double r, double g, double b) _oklabToLinearSrgb(
    double l,
    double a,
    double b,
  ) {
    final l_ = l + 0.3963377774 * a + 0.2158037573 * b;
    final m_ = l - 0.1055613458 * a - 0.0638541728 * b;
    final s_ = l - 0.0894841775 * a - 1.2914855480 * b;

    final ll = l_ * l_ * l_;
    final mm = m_ * m_ * m_;
    final ss = s_ * s_ * s_;

    return (
      4.0767416621 * ll - 3.3077115913 * mm + 0.2309699292 * ss,
      -1.2684380046 * ll + 2.6097574011 * mm - 0.3413193965 * ss,
      -0.0041960863 * ll - 0.7034186147 * mm + 1.7076147010 * ss,
    );
  }

  /// Converts OKLab `(l, a, b)` to sRGB `[0..1]` with C¹ smooth soft-knee chroma
  /// roll-off approaching the sRGB gamut boundary (prevents abrupt single-channel
  /// clipping and dark-channel sRGB gamma cliffs on saturated greens/neons).
  static (double, double, double) _oklabToSrgbGamutSafe(
    double l,
    double a,
    double b,
  ) {
    final clampedL = l.clamp(0.0, 1.0);
    if (clampedL <= 1e-6) return (0.0, 0.0, 0.0);
    if (clampedL >= 1.0 - 1e-6) return (1.0, 1.0, 1.0);

    bool inGamut(double sr, double sg, double sb) =>
        sr >= 0.0 &&
        sr <= 1.0 &&
        sg >= 0.0 &&
        sg <= 1.0 &&
        sb >= 0.0 &&
        sb <= 1.0;

    // Fast path: well inside sRGB gamut (all grays, skin tones, normal chroma).
    const kneeRatio = 0.80;
    const probeScale = 1.0 / kneeRatio; // 1.25
    final (pr, pg, pb) = _oklabToLinearSrgb(
      clampedL,
      a * probeScale,
      b * probeScale,
    );
    if (inGamut(pr, pg, pb)) {
      final (lr, lg, lb) = _oklabToLinearSrgb(clampedL, a, b);
      return (_linearToSrgb(lr), _linearToSrgb(lg), _linearToSrgb(lb));
    }

    // Near or outside sRGB gamut boundary: find exact gamut scale `gBound` in [0, probeScale]
    // and apply a C¹ hyperbolic soft-knee from `0.80 * gBound` up to `gBound`.
    var lo = 0.0;
    var hi = probeScale;
    for (var iter = 0; iter < 14; iter++) {
      final mid = 0.5 * (lo + hi);
      final (tr, tg, tb) = _oklabToLinearSrgb(clampedL, a * mid, b * mid);
      if (inGamut(tr, tg, tb)) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final gBound = lo;
    final knee = gBound * kneeRatio;
    final headroom = gBound - knee;
    final double scale;
    if (headroom <= 1e-6) {
      scale = gBound;
    } else if (1.0 <= knee) {
      scale = 1.0;
    } else {
      final excess = 1.0 - knee;
      scale = knee + headroom * (excess / (excess + headroom));
    }

    final (lr, lg, lb) = _oklabToLinearSrgb(clampedL, a * scale, b * scale);
    return (
      _linearToSrgb(lr),
      _linearToSrgb(lg),
      _linearToSrgb(lb),
    );
  }

  static (double a, double b) _wheelOklabDir(double hueDegrees) {
    final (tr, tg, tb) = _hslToRgb(hueDegrees, 1.0, 0.5);
    final (_, a, b) = _linearSrgbToOklab(
      _srgbToLinear(tr),
      _srgbToLinear(tg),
      _srgbToLinear(tb),
    );
    final mag = math.sqrt(a * a + b * b);
    if (mag < 1e-6) return (0.0, 0.0);
    return (a / mag, b / mag);
  }

  static double _angularDistanceDeg(double a, double b) {
    final diff = (a - b).abs() % 360.0;
    return diff > 180.0 ? 360.0 - diff : diff;
  }

  static (double h, double s) _rgbToHueSat(double r, double g, double b) {
    final maxV = math.max(r, math.max(g, b));
    final minV = math.min(r, math.min(g, b));
    final d = maxV - minV;
    if (d < 1e-6) return (0.0, 0.0);
    final s = maxV > 1e-6 ? d / maxV : 0.0;
    double h;
    if (maxV == r) {
      h = (g - b) / d + (g < b ? 6.0 : 0.0);
    } else if (maxV == g) {
      h = (b - r) / d + 2.0;
    } else {
      h = (r - g) / d + 4.0;
    }
    return ((h * 60.0) % 360.0, s.clamp(0.0, 1.0));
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
    final hk = ((h % 360.0) + 360.0) % 360.0 / 360.0;
    return (
      hue2rgb(p, q, hk + 1 / 3).clamp(0.0, 1.0),
      hue2rgb(p, q, hk).clamp(0.0, 1.0),
      hue2rgb(p, q, hk - 1 / 3).clamp(0.0, 1.0),
    );
  }
}

/// Fritsch–Carlson Piecewise Cubic Hermite Interpolating Polynomial (PCHIP).
/// Guarantees C¹ smoothness, strict monotonicity (zero overshoot/ringing),
/// and exact identity on collinear control points.
class _PchipCurve {
  _PchipCurve._(this._xs, this._ys, this._ms);

  final List<double> _xs;
  final List<double> _ys;
  final List<double> _ms;

  static _PchipCurve? tryBuild(List<(double, double)> rawPoints) {
    if (rawPoints.length < 2) return null;
    final sorted = List<(double, double)>.from(rawPoints)
      ..sort((a, b) => a.$1.compareTo(b.$1));

    // Deduplicate x values (keep latest y for matching x).
    final xs = <double>[];
    final ys = <double>[];
    for (final (rawX, rawY) in sorted) {
      final x = rawX.clamp(0.0, 1.0);
      final y = rawY.clamp(0.0, 1.0);
      if (xs.isNotEmpty && (x - xs.last).abs() < 1e-6) {
        ys[ys.length - 1] = y;
      } else {
        xs.add(x);
        ys.add(y);
      }
    }
    final n = xs.length;
    if (n < 2) return null;

    final h = List<double>.filled(n - 1, 0.0);
    final d = List<double>.filled(n - 1, 0.0);
    for (var i = 0; i < n - 1; i++) {
      h[i] = xs[i + 1] - xs[i];
      d[i] = (ys[i + 1] - ys[i]) / h[i];
    }

    final m = List<double>.filled(n, 0.0);
    if (n == 2) {
      m[0] = d[0];
      m[1] = d[0];
      return _PchipCurve._(xs, ys, m);
    }

    // Interior tangents via weighted harmonic mean (Fritsch-Carlson / Brodlie).
    for (var i = 1; i < n - 1; i++) {
      if (d[i - 1] * d[i] > 0.0) {
        final w1 = 2.0 * h[i] + h[i - 1];
        final w2 = h[i] + 2.0 * h[i - 1];
        m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i]);
      } else {
        m[i] = 0.0;
      }
    }

    // Endpoint tangents via non-centered 3-point formula clamped for monotonicity.
    double endpointSlope(double h0, double h1, double d0, double d1) {
      var s = ((2.0 * h0 + h1) * d0 - h0 * d1) / (h0 + h1);
      if (s * d0 <= 0.0) {
        s = 0.0;
      } else if (d0 * d1 <= 0.0 && s.abs() > 3.0 * d0.abs()) {
        s = 3.0 * d0;
      }
      return s;
    }

    m[0] = endpointSlope(h[0], h[1], d[0], d[1]);
    m[n - 1] = endpointSlope(h[n - 2], h[n - 3], d[n - 2], d[n - 3]);
    return _PchipCurve._(xs, ys, m);
  }

  double eval(double x) {
    if (x <= _xs.first) return _ys.first;
    if (x >= _xs.last) return _ys.last;
    var lo = 0;
    var hi = _xs.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (_xs[mid] <= x) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final h = _xs[hi] - _xs[lo];
    if (h <= 1e-9) return _ys[lo];
    final t = ((x - _xs[lo]) / h).clamp(0.0, 1.0);
    final t2 = t * t;
    final t3 = t2 * t;
    final h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
    final h10 = t3 - 2.0 * t2 + t;
    final h01 = -2.0 * t3 + 3.0 * t2;
    final h11 = t3 - t2;
    return (h00 * _ys[lo] +
            h10 * h * _ms[lo] +
            h01 * _ys[hi] +
            h11 * h * _ms[hi])
        .clamp(0.0, 1.0);
  }
}

/// Binary parser for Nikon Flexible Color Picture Control (`.NP3`/`.NCP`) files.
abstract final class NikonNp3Parser {
  static bool looksLikeNp3(Uint8List bytes, {String? filename}) {
    if (filename != null &&
        (filename.toLowerCase().endsWith('.np3') ||
            filename.toLowerCase().endsWith('.ncp'))) {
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
    // Distinguish unset zero-padding byte (`0x00` -> default 50.0) from
    // explicit user value `0` (`0x80` = 128 -> 0.0)!
    final blendingByte = 0x180 < bytes.length ? bytes[0x180] : 0;
    final gradingBlending = blendingByte == 0
        ? 50.0
        : (blendingByte - 128).clamp(0, 100).toDouble();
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
