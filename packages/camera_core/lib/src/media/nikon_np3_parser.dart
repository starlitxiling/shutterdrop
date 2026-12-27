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
    this.exposureEv = 0.0,
    this.sharpening = 0.0,
    this.midRangeSharpening = 0.0,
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

  /// Physical linear-light exposure offset in EV stops (`-5.0..+5.0`).
  final double exposureEv;

  /// Nikon Picture Control sharpening (`-3.0..+9.0`, metadata / `.NP3` fidelity).
  final double sharpening;

  /// Nikon Picture Control mid-range sharpening (`-5.0..+5.0`, metadata / `.NP3` fidelity).
  final double midRangeSharpening;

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

  /// Returns `true` when this recipe produces an exact identity color transform
  /// (all color/tone sliders neutral, non-monochrome, neutral wheels/blender,
  /// and all 4 tone curves either unset or identity within `1e-4`).
  bool get isEffectivelyIdentity {
    if (effectiveMonochrome) return false;
    if (exposureEv != 0 ||
        contrast != 0 ||
        brightness != 0 ||
        saturation != 0 ||
        clarity != 0 ||
        highlights != 0 ||
        shadows != 0 ||
        whites != 0 ||
        blacks != 0 ||
        temperature != 0 ||
        tint != 0 ||
        blackLift != 0) {
      return false;
    }
    if (!shadowsWheel.isNeutral ||
        !midtonesWheel.isNeutral ||
        !highlightsWheel.isNeutral) {
      return false;
    }
    for (final adj in colorBlender.values) {
      if (!adj.isNeutral) return false;
    }
    return _isIdentityCurve(toneCurvePoints) &&
        _isIdentityCurve(redCurvePoints) &&
        _isIdentityCurve(greenCurvePoints) &&
        _isIdentityCurve(blueCurvePoints);
  }

  static bool _isIdentityCurve(List<(double, double)> pts) {
    if (pts.length < 2) return true;
    var minX = 1.0;
    var maxX = 0.0;
    for (final (x, y) in pts) {
      final cx = x.clamp(0.0, 1.0);
      final cy = y.clamp(0.0, 1.0);
      if ((cy - cx).abs() > 1e-4) return false;
      if (cx < minX) minX = cx;
      if (cx > maxX) maxX = cx;
    }
    return minX <= 1e-4 && maxX >= 1.0 - 1e-4;
  }

  /// Compiles this recipe into a high-precision 3D [CubeLut] (default `33³`).
  CubeLut compileToCubeLut({int size = 33}) {
    if (isEffectivelyIdentity) {
      return CubeLut.buildAnalytical3dLut(
        title: name,
        size: size,
        transform: (r, g, b) => (r, g, b),
      );
    }

    final masterCurve = _isIdentityCurve(toneCurvePoints)
        ? null
        : _PchipCurve.tryBuild(toneCurvePoints);
    final redCurve = _isIdentityCurve(redCurvePoints)
        ? null
        : _PchipCurve.tryBuild(redCurvePoints);
    final greenCurve = _isIdentityCurve(greenCurvePoints)
        ? null
        : _PchipCurve.tryBuild(greenCurvePoints);
    final blueCurve = _isIdentityCurve(blueCurvePoints)
        ? null
        : _PchipCurve.tryBuild(blueCurvePoints);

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

    final clampedExposureEv = exposureEv.clamp(-5.0, 5.0);
    final hasExposure = clampedExposureEv != 0.0;
    final exposureGain =
        hasExposure ? math.pow(2.0, clampedExposureEv).toDouble() : 1.0;

    final hasToneWork = contrast != 0 ||
        brightness != 0 ||
        clarity != 0 ||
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

        // Linear sRGB conversion for physically accurate exposure, WB, and monochrome.
        var linR = _srgbToLinear(outR);
        var linG = _srgbToLinear(outG);
        var linB = _srgbToLinear(outB);

        // Step 0a: Physical linear-light exposure (EV stops) with smooth highlight
        // shoulder roll-off above 0.78 linear so pure white stays anchored at 1.0.
        if (hasExposure) {
          linR = _applyExposureEvLinear(linR, clampedExposureEv, exposureGain);
          linG = _applyExposureEvLinear(linG, clampedExposureEv, exposureGain);
          linB = _applyExposureEvLinear(linB, clampedExposureEv, exposureGain);
          outR = _linearToSrgb(linR);
          outG = _linearToSrgb(linG);
          outB = _linearToSrgb(linB);
        }

        // Step 0b: Relative White Balance (temperature / tint) in linear light,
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
        final origC = math.sqrt(okA * okA + okB * okB);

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
            final chromaScale = ratio < 1.0
                ? ratio.clamp(0.60, 1.0)
                : math.pow(ratio, 0.32).toDouble().clamp(1.0, 1.16);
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
        // Only engage soft-knee gamut compression when chroma was actively boosted
        // (keeps unboosted in-gamut primaries at 0 LSB compression while preventing
        // sRGB 12.92x toe cliffs on saturation-boosted greens/neons).
        final finalC = math.sqrt(okA * okA + okB * okB);
        final softKnee = origC > 1e-4
            ? _smoothstep(1.0, 1.12, finalC / origC)
            : 0.0;
        final (sr, sg, sb) = _oklabToSrgbGamutSafe(
          okL,
          okA,
          okB,
          softKnee: softKnee,
        );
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

    // 6. Midtone local-presence S-slope for Clarity (`-100..+100`), zero at
    // pure black (0) and pure white (1) with smooth bell weighting in 0.15..0.85.
    if (clarity != 0) {
      final bell =
          _smoothstep(0.12, 0.35, y) * (1.0 - _smoothstep(0.65, 0.88, y));
      final sCurve = y * y * (3.0 - 2.0 * y);
      final k = (clarity.clamp(-100.0, 100.0) / 100.0) * 0.42;
      y = (y + (sCurve - y) * bell * k).clamp(0.0, 1.0);
    }

    return y;
  }

  static double _applyExposureEvLinear(double lin, double ev, double gain) {
    final x = lin * gain;
    if (ev <= 0.0) {
      return x.clamp(0.0, 1.0);
    }
    const knee = 0.78;
    if (x <= knee) return x;
    const headroom = 1.0 - knee;
    final u = x - knee;
    final uMax = math.max(gain - knee, 1e-6);
    final gU = u / (u + headroom);
    final gMax = uMax / (uMax + headroom);
    return (knee + headroom * (gU / gMax)).clamp(0.0, 1.0);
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
        if (exposureEv != 0) 'exposureEv': exposureEv,
        if (sharpening != 0) 'sharpening': sharpening,
        if (midRangeSharpening != 0) 'midRangeSharpening': midRangeSharpening,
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
      exposureEv:
          ((map['exposureEv'] as num?)?.toDouble() ?? 0.0).clamp(-5.0, 5.0),
      sharpening: (map['sharpening'] as num?)?.toDouble() ?? 0.0,
      midRangeSharpening:
          (map['midRangeSharpening'] as num?)?.toDouble() ?? 0.0,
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

  // Exact Nikon Flexible Color 0310 392-byte base template (name zeroed, neutral sliders).
  static const String _np3BaseTemplateBase64 =
      'TkNQAAAAAQAAAAAEMDMxMAAAAgAAAAAUAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAMAAAAAAgAgAAAEAAAAAAIAAAAABQAAAAAC/wEAAAYAAAAAAoAEAAAHAAAAAAKABAAACAAAAAAC/wQAAAkAAAAAAv8EAAAKAAAAAAL/BAAACwAAAAAC/wQAAAwAAAAAAv8AAAANAAAAAAL/AAAADgAAAAAC/wQAAA8AAAAAAv8BAAAQAAAAAAL/AQAAEQAAAAAC/wEAABIAAAAAAv8BAAATAAAAAAL/AQAAFAAAAAACgAEAABUAAAAAAv8KAAAWAAAAAAKABAAAFwAAAAAC/wQAABgAAAAAAv8EAAAZAAAAAAKAAQAAGgAAAAACgAEAABsAAAAAAoABAAAcAAAAAAKAAQAAHQAAAAACgAEAAB4AAAAAAoABAAAfAAAAAByAgICAgICAgICAgICAgICAgICAgICAgIABAQEAAAAgAAAAABSAAICAgACAgIAAgIABAQEAsgGAAQAAAAA=';

  static final Uint8List _np3BaseTemplate = base64Decode(_np3BaseTemplateBase64);

  static const List<int> _np3ToneCurveExtHeader = <int>[
    0x00, 0x00, 0x02, 0x42, 0x49, 0x30, 0x00, 0xFF, 0x00, 0xFF, 0x01, 0x00,
  ];

  /// Serializes this recipe to a genuine Nikon `0310` Flexible Color `.NP3`
  /// binary (392-byte base + optional variable comment chunk + optional
  /// 586-byte tone curve extension with control points & 257-entry raw LUT).
  Uint8List encodeToNp3Bytes() {
    final base = Uint8List.fromList(_np3BaseTemplate);

    // Name at 0x18 (up to 19 UTF-8 bytes, NUL-padded).
    final nameBytes = _encodeUtf8Truncated(name.replaceAll('\x00', ''), 19);
    base.setRange(0x18, 0x18 + nameBytes.length, nameBytes);

    // Sharpening, Mid-range sharpening, and Clarity (Nikon -5..+5 <-> -100..+100).
    base[0x52] = (0x80 + (sharpening.clamp(-3.0, 9.0) * 4.0).round()).clamp(0, 255);
    base[0xF2] =
        (0x80 + (midRangeSharpening.clamp(-5.0, 5.0) * 4.0).round()).clamp(0, 255);
    base[0x5C] =
        (0x80 + ((clarity.clamp(-100.0, 100.0) / 20.0) * 4.0).round()).clamp(0, 255);

    int encSigned(num v, {int min = -100, int max = 100}) =>
        0x80 + v.round().clamp(min, max);

    base[0x110] = encSigned(contrast);
    base[0x11A] = encSigned(highlights);
    base[0x124] = encSigned(shadows);
    base[0x12E] = encSigned(whites);
    base[0x138] = encSigned(blacks);
    base[0x142] = encSigned(effectiveMonochrome ? -100 : saturation);

    // Color Blender: 8 channels x 3 bytes starting at 0x14C.
    for (var i = 0; i < channelOrder.length; i++) {
      final ch = colorBlender[channelOrder[i]] ?? const Np3ColorChannelAdj();
      final off = 0x14C + i * 3;
      base[off] = encSigned(ch.hue);
      base[off + 1] = encSigned(ch.chroma);
      base[off + 2] = encSigned(ch.brightness);
    }

    // Color Grading: Highlights 0x170, Midtones 0x174, Shadows 0x178.
    void writeWheel(int off, Np3ColorWheel w) {
      final normHue = ((w.hueDegrees.round() % 360) + 360) % 360;
      base[off] = 0x80 + ((normHue >> 8) & 0x0F);
      base[off + 1] = normHue & 0xFF;
      base[off + 2] = encSigned(w.chroma, min: 0, max: 100);
      base[off + 3] = encSigned(w.brightness);
    }

    writeWheel(0x170, highlightsWheel);
    writeWheel(0x174, midtonesWheel);
    writeWheel(0x178, shadowsWheel);
    base[0x180] = encSigned(gradingBlending, min: 0, max: 100);
    base[0x182] = encSigned(gradingBalance);

    final hasToneCurve = toneCurvePoints.isNotEmpty;
    final cleanComment = description.replaceAll('\x00', '');
    final hasComment = cleanComment.isNotEmpty;

    if (hasToneCurve) {
      // Tone curve overrides tone sliders via Nikon 0x01 sentinel bytes.
      base[0x110] = 0x01;
      base[0x11A] = 0x01;
      base[0x124] = 0x01;
      base[0x12E] = 0x01;
      base[0x138] = 0x01;
    }

    Uint8List? commentPayload;
    if (hasComment) {
      base[0x185] = 0x01;
      base[0x186] = 0x01;
      base[0x187] = 0x00;
      var trimmed = cleanComment;
      if (trimmed.length > 256) {
        trimmed = trimmed.substring(0, 256);
        final lastUnit = trimmed.codeUnitAt(trimmed.length - 1);
        if (lastUnit >= 0xD800 && lastUnit <= 0xDBFF) {
          trimmed = trimmed.substring(0, trimmed.length - 1);
        }
      }
      final rawComment = utf8.encode(trimmed);
      final alignedLen =
          (rawComment.length + 1).isEven ? rawComment.length + 1 : rawComment.length + 2;
      commentPayload = Uint8List(alignedLen);
      commentPayload.setRange(0, rawComment.length, rawComment);
    } else if (hasToneCurve) {
      base[0x187] = 0x02;
    }

    final commentTotalLen =
        commentPayload != null ? 4 + commentPayload.length + 4 : 0;
    final toneCurveLen = hasToneCurve ? NikonNp3Parser._toneCurveExtensionLength : 0;
    final out = Uint8List(base.length + commentTotalLen + toneCurveLen);
    out.setRange(0, base.length, base);

    final view = ByteData.sublistView(out);
    var cursor = base.length;
    if (commentPayload != null) {
      view.setUint32(cursor, commentPayload.length, Endian.big);
      cursor += 4;
      out.setRange(cursor, cursor + commentPayload.length, commentPayload);
      cursor += commentPayload.length;
      view.setUint32(cursor, hasToneCurve ? 0x02 : 0x00, Endian.big);
      cursor += 4;
    }

    if (hasToneCurve) {
      final delta = cursor - NikonNp3Parser._baseLength;
      out.setRange(
        cursor,
        cursor + _np3ToneCurveExtHeader.length,
        _np3ToneCurveExtHeader,
      );
      final ptCount = math.min(toneCurvePoints.length, 20);
      out[0x194 + delta] = ptCount;
      for (var i = 0; i < ptCount; i++) {
        final (x, y) = toneCurvePoints[i];
        out[0x195 + delta + i * 2] = (x * 255.0).round().clamp(0, 255);
        out[0x196 + delta + i * 2] = (y * 255.0).round().clamp(0, 255);
      }
      final curve = _PchipCurve.tryBuild(toneCurvePoints);
      for (var i = 0; i < 257; i++) {
        final t = i / 256.0;
        final y = curve != null ? curve.eval(t) : t;
        final rawVal = (y * 32767.0).round().clamp(0, 32767);
        view.setUint16(0x1CC + delta + i * 2, rawVal, Endian.big);
      }
    }

    return out;
  }

  static List<int> _encodeUtf8Truncated(String text, int maxBytes) {
    final out = <int>[];
    for (final rune in text.runes) {
      final encoded = utf8.encode(String.fromCharCode(rune));
      if (out.length + encoded.length > maxBytes) break;
      out.addAll(encoded);
    }
    return out;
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

  /// Converts OKLab `(l, a, b)` to sRGB `[0..1]`.
  ///
  /// When [softKnee] is `0.0` (default / unboosted pixels), in-gamut colors
  /// (including pure sRGB primaries) return directly with zero chroma compression
  /// and out-of-gamut colors project cleanly onto the exact gamut boundary `[0..1]`.
  /// When chroma was actively boosted ([softKnee] in `(0..1]`), smoothly blends
  /// a C¹ hyperbolic soft-knee (`kneeRatio = 1 - 0.20 * softKnee`) so saturated
  /// boosts roll off smoothly without bouncing off the `12.92x` sRGB linear toe.
  static (double, double, double) _oklabToSrgbGamutSafe(
    double l,
    double a,
    double b, {
    double softKnee = 0.0,
  }) {
    final clampedL = l.clamp(0.0, 1.0);
    if (clampedL <= 1e-6) return (0.0, 0.0, 0.0);
    if (clampedL >= 1.0 - 1e-6) return (1.0, 1.0, 1.0);

    const eps = 1e-5;
    bool inGamut(double sr, double sg, double sb) =>
        sr >= -eps &&
        sr <= 1.0 + eps &&
        sg >= -eps &&
        sg <= 1.0 + eps &&
        sb >= -eps &&
        sb <= 1.0 + eps;

    final clampedKnee = softKnee.clamp(0.0, 1.0);
    if (clampedKnee <= 1e-6) {
      // Unboosted path: zero compression for any in-gamut color, continuous
      // exact-boundary projection for out-of-gamut colors.
      final (lr0, lg0, lb0) = _oklabToLinearSrgb(clampedL, a, b);
      if (inGamut(lr0, lg0, lb0)) {
        return (
          _linearToSrgb(lr0.clamp(0.0, 1.0)),
          _linearToSrgb(lg0.clamp(0.0, 1.0)),
          _linearToSrgb(lb0.clamp(0.0, 1.0)),
        );
      }
      var lo = 0.0;
      var hi = 1.0;
      for (var iter = 0; iter < 16; iter++) {
        final mid = 0.5 * (lo + hi);
        final (tr, tg, tb) = _oklabToLinearSrgb(clampedL, a * mid, b * mid);
        if (inGamut(tr, tg, tb)) {
          lo = mid;
        } else {
          hi = mid;
        }
      }
      final (lr, lg, lb) = _oklabToLinearSrgb(clampedL, a * lo, b * lo);
      return (
        _linearToSrgb(lr.clamp(0.0, 1.0)),
        _linearToSrgb(lg.clamp(0.0, 1.0)),
        _linearToSrgb(lb.clamp(0.0, 1.0)),
      );
    }

    // Chroma-boosted path: C¹ smooth hyperbolic soft-knee approaching sRGB gamut boundary.
    final kneeRatio = 1.0 - 0.20 * clampedKnee;
    final probeScale = 1.0 / kneeRatio;
    final (pr, pg, pb) = _oklabToLinearSrgb(
      clampedL,
      a * probeScale,
      b * probeScale,
    );
    if (inGamut(pr, pg, pb)) {
      final (lr0, lg0, lb0) = _oklabToLinearSrgb(clampedL, a, b);
      return (
        _linearToSrgb(lr0.clamp(0.0, 1.0)),
        _linearToSrgb(lg0.clamp(0.0, 1.0)),
        _linearToSrgb(lb0.clamp(0.0, 1.0)),
      );
    }

    var lo = 0.0;
    var hi = probeScale;
    for (var iter = 0; iter < 16; iter++) {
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
      _linearToSrgb(lr.clamp(0.0, 1.0)),
      _linearToSrgb(lg.clamp(0.0, 1.0)),
      _linearToSrgb(lb.clamp(0.0, 1.0)),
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

/// Binary parser for Nikon Flexible Color Picture Control (`0310` `.NP3`) files.
abstract final class NikonNp3Parser {
  static const int _baseLength = 392;
  static const int _toneCurveExtensionLength = 586;
  static const int _toneCurveChunkType = 0x02;

  static bool _hasValidMagic(Uint8List bytes) =>
      bytes.length >= 4 &&
      bytes[0] == 0x4E &&
      bytes[1] == 0x43 &&
      bytes[2] == 0x50 &&
      bytes[3] == 0x00;

  static bool _hasSupportedVersion(Uint8List bytes) =>
      bytes.length >= 0x10 &&
      bytes[0x0C] == 0x30 &&
      bytes[0x0D] == 0x33 &&
      bytes[0x0E] == 0x31 &&
      bytes[0x0F] == 0x30;

  static bool looksLikeNp3(Uint8List bytes, {String? filename}) {
    if (bytes.length < _baseLength) return false;
    return _hasValidMagic(bytes) && _hasSupportedVersion(bytes);
  }

  static NikonNp3Recipe parse(Uint8List bytes, {String? fallbackName}) {
    if (bytes.length < _baseLength) {
      throw FormatException(
        'Invalid .NP3 file (${bytes.length} bytes < $_baseLength minimum bytes)',
      );
    }
    if (!_hasValidMagic(bytes)) {
      throw const FormatException(
        'Invalid .NP3 magic header (expected "NCP\\0")',
      );
    }
    if (!_hasSupportedVersion(bytes)) {
      final ver = String.fromCharCodes(bytes.sublist(0x0C, 0x10));
      throw FormatException(
        'Unsupported .NP3 version "$ver" (only "0310" Flexible Color is supported)',
      );
    }

    final view = ByteData.sublistView(bytes);
    final cleanFallback = _stripExtension(fallbackName ?? 'Nikon Cloud .NP3');
    final headerName =
        _extractZeroTerminatedUtf8(bytes, 0x18, 19) ?? cleanFallback;

    // Optional variable-length comment chunk at 0x188 when flags 0x185 & 0x186 == 1.
    String description = '';
    int? toneCurveStart;
    final hasCommentFlag = bytes[0x185] == 0x01 && bytes[0x186] == 0x01;
    if (hasCommentFlag) {
      if (bytes.length < _baseLength + 8) {
        throw const FormatException('Truncated .NP3 comment chunk header');
      }
      final payloadLength = view.getUint32(_baseLength, Endian.big);
      if (payloadLength == 0 || payloadLength.isOdd) {
        throw FormatException(
          'Invalid .NP3 comment chunk payload length: $payloadLength',
        );
      }
      final payloadStart = _baseLength + 4;
      final payloadEnd = payloadStart + payloadLength;
      final nextChunkTypeOffset = payloadEnd;
      if (nextChunkTypeOffset + 4 > bytes.length) {
        throw const FormatException('Truncated .NP3 comment chunk payload');
      }
      var terminator = -1;
      for (var i = payloadStart; i < payloadEnd; i++) {
        if (bytes[i] == 0) {
          terminator = i;
          break;
        }
      }
      if (terminator == -1) {
        throw const FormatException('Unterminated .NP3 comment chunk payload');
      }
      for (var i = terminator; i < payloadEnd; i++) {
        if (bytes[i] != 0) {
          throw const FormatException(
            'Invalid non-zero padding in .NP3 comment chunk payload',
          );
        }
      }
      description = utf8.decode(
        bytes.sublist(payloadStart, terminator),
        allowMalformed: true,
      );
      final nextChunkType = view.getUint32(nextChunkTypeOffset, Endian.big);
      if (nextChunkType == _toneCurveChunkType) {
        final tcStart = nextChunkTypeOffset + 4;
        if (bytes.length < tcStart + _toneCurveExtensionLength) {
          throw const FormatException(
            'Truncated .NP3 tone curve extension after comment chunk',
          );
        }
        toneCurveStart = tcStart;
      }
    } else if (bytes[0x187] == _toneCurveChunkType) {
      if (bytes.length < _baseLength + _toneCurveExtensionLength) {
        throw const FormatException('Truncated .NP3 tone curve extension');
      }
      toneCurveStart = _baseLength;
    }

    final hasToneCurve = toneCurveStart != null;

    final sharpening = (bytes[0x52] - 0x80) / 4.0;
    final midRangeSharpening = (bytes[0xF2] - 0x80) / 4.0;
    final clarity =
        (((bytes[0x5C] - 0x80) / 4.0) * 20.0).clamp(-100.0, 100.0);

    // Custom tone curve overrides contrast, highlights, shadows, whites, and blacks.
    final double contrast;
    final double highlights;
    final double shadows;
    final double whites;
    final double blacks;
    if (hasToneCurve) {
      contrast = 0.0;
      highlights = 0.0;
      shadows = 0.0;
      whites = 0.0;
      blacks = 0.0;
    } else {
      contrast = (bytes[0x110] - 0x80).clamp(-100, 100).toDouble();
      highlights = (bytes[0x11A] - 0x80).clamp(-100, 100).toDouble();
      shadows = (bytes[0x124] - 0x80).clamp(-100, 100).toDouble();
      whites = (bytes[0x12E] - 0x80).clamp(-100, 100).toDouble();
      blacks = (bytes[0x138] - 0x80).clamp(-100, 100).toDouble();
    }

    final saturation = (bytes[0x142] - 0x80).clamp(-100, 100).toDouble();

    // Color Blender: 8 channels x 3 bytes starting at 0x14C.
    final blender = <String, Np3ColorChannelAdj>{};
    for (var i = 0; i < NikonNp3Recipe.channelOrder.length; i++) {
      final off = 0x14C + i * 3;
      final adj = Np3ColorChannelAdj(
        hue: (bytes[off] - 0x80).clamp(-100, 100),
        chroma: (bytes[off + 1] - 0x80).clamp(-100, 100),
        brightness: (bytes[off + 2] - 0x80).clamp(-100, 100),
      );
      if (!adj.isNeutral) {
        blender[NikonNp3Recipe.channelOrder[i]] = adj;
      }
    }

    // Color Grading: Highlights 0x170, Midtones 0x174, Shadows 0x178.
    Np3ColorWheel readWheel(int off) {
      final rawHue = ((bytes[off] & 0x0F) << 8) | bytes[off + 1];
      final chroma = (bytes[off + 2] - 0x80).clamp(0, 100);
      final bright = (bytes[off + 3] - 0x80).clamp(-100, 100);
      return Np3ColorWheel(
        hueDegrees: (rawHue % 360).toDouble(),
        chroma: chroma,
        brightness: bright,
      );
    }

    final highlightsWheel = readWheel(0x170);
    final midtonesWheel = readWheel(0x174);
    final shadowsWheel = readWheel(0x178);
    final gradingBlending = (bytes[0x180] - 0x80).clamp(0, 100).toDouble();
    final gradingBalance = (bytes[0x182] - 0x80).clamp(-100, 100).toDouble();

    // Tone curve control points (or fallback to 257-entry rawLUT if pointCount == 0).
    final curvePoints = <(double, double)>[];
    if (toneCurveStart != null) {
      final delta = toneCurveStart - _baseLength;
      final pointCount = bytes[0x194 + delta];
      if (pointCount > 20) {
        throw FormatException(
          'Invalid .NP3 tone curve point count: $pointCount (max 20)',
        );
      }
      if (pointCount > 0) {
        for (var i = 0; i < pointCount; i++) {
          final off = 0x195 + delta + i * 2;
          curvePoints.add((bytes[off] / 255.0, bytes[off + 1] / 255.0));
        }
      } else {
        // Fallback: sample key points from 257 big-endian uint16 rawLUT at 0x1CC + delta.
        final rawLut = List<int>.generate(
          257,
          (i) => view.getUint16(0x1CC + delta + i * 2, Endian.big),
          growable: false,
        );
        var hasNonZero = false;
        var differsFromIdentity = false;
        for (var i = 0; i < 257; i++) {
          final v = rawLut[i].clamp(0, 32767);
          if (v != 0) hasNonZero = true;
          if ((v / 32767.0 - i / 256.0).abs() > 1e-3) {
            differsFromIdentity = true;
          }
        }
        if (hasNonZero && differsFromIdentity) {
          for (var i = 0; i <= 256; i += 16) {
            curvePoints.add(
              (i / 256.0, rawLut[i].clamp(0, 32767) / 32767.0),
            );
          }
        }
      }
    }

    return NikonNp3Recipe(
      name: headerName,
      description: description,
      sharpening: sharpening,
      midRangeSharpening: midRangeSharpening,
      contrast: contrast,
      saturation: saturation,
      clarity: clarity,
      highlights: highlights,
      shadows: shadows,
      whites: whites,
      blacks: blacks,
      colorBlender: blender,
      shadowsWheel: shadowsWheel,
      midtonesWheel: midtonesWheel,
      highlightsWheel: highlightsWheel,
      gradingBlending: gradingBlending,
      gradingBalance: gradingBalance,
      toneCurvePoints: curvePoints,
    );
  }

  static String? _extractZeroTerminatedUtf8(
    Uint8List bytes,
    int offset,
    int maxLen,
  ) {
    if (offset >= bytes.length) return null;
    final endLimit = math.min(bytes.length, offset + maxLen);
    var end = offset;
    while (end < endLimit && bytes[end] != 0) {
      end++;
    }
    if (end == offset) return null;
    final decoded =
        utf8.decode(bytes.sublist(offset, end), allowMalformed: true).trim();
    return decoded.isEmpty ? null : decoded;
  }

  static String _stripExtension(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }
}
