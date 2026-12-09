import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:test/test.dart';

/// Automated objective color-science regression gate covering:
/// 1. 256-step neutral gray ramp (D-max pure black, clean white point, monotonic Y,
///    zero CrossBrand neutral drift)
/// 2. 24-patch human skin-tone corridor (Fitzpatrick I–VI + East Asian fair/warm/highlight:
///    no red-channel hard clipping, healthy R > G >= B portrait corridor)
/// 3. Standard ColorChecker 24 patches + B&W panchromatic luminance separation
///    (Y(Green) > Y(Red) > Y(Blue) and Y(Green) - Y(Blue) >= 50/255)
/// 4. 360° continuous hue ring smoothness (no 3D LUT quantization cliffs)
/// 5. Intensity continuity & double-precision matrix composition
/// 6. `.NP3` `"NCP\0"` header + explicit `blending=0` + `.xmp` temperature/curve/grayscale
void main() {
  (int r, int g, int b) applyPresetPixel(
    ColorFilterPreset preset,
    int r,
    int g,
    int b, {
    double intensity = 1.0,
    CameraBrand? sourceBrand,
    bool crossBrand = false,
  }) {
    final rgba = Uint8List.fromList([r, g, b, 255]);
    if (preset.isIdentity || intensity <= 0.0001) {
      return (r, g, b);
    }
    List<double>? neutralize;
    if (crossBrand && sourceBrand != null && preset.sourceBrand != null) {
      neutralize = CrossBrandColorProfile.neutralizationMatrix(
        sourceBrand: sourceBrand,
        targetBrand: preset.sourceBrand!,
      );
    }

    if (preset.lut != null) {
      if (neutralize != null) {
        final scaledNeutral = _blendIdentity(neutralize, intensity);
        CrossBrandColorProfile.applyMatrixToRgbaInPlace(rgba, scaledNeutral);
      }
      preset.lut!.applyToRgbaInPlace(rgba, intensity: intensity);
      return (rgba[0], rgba[1], rgba[2]);
    }

    final targetMatrix = neutralize != null
        ? CrossBrandColorProfile.compose4x5Matrices(
            preset.colorMatrix!,
            neutralize,
          )
        : preset.colorMatrix!;
    final blended = _blendIdentity(targetMatrix, intensity);
    CrossBrandColorProfile.applyMatrixToRgbaInPlace(rgba, blended);
    return (rgba[0], rgba[1], rgba[2]);
  }

  double luma709(int r, int g, int b) =>
      (0.2126 * r + 0.7152 * g + 0.0722 * b);

  group('Color Science Gate 1: 256-step neutral gray ramp & CrossBrand conservation', () {
    const matteLiftIds = <String>{
      'sony_in_matte',
      'master_kawauchi',
      'fuji_eterna',
    };

    test('CrossBrandColorProfile strictly preserves every achromatic gray 0..255 with zero drift', () {
      expect(
        CrossBrandColorProfile.neutralizationMatrix(
          sourceBrand: CameraBrand.hasselblad,
          targetBrand: CameraBrand.fujifilm,
        ),
        isNull,
        reason: 'Hasselblad HNCS is already a neutral colorimetric baseline',
      );

      for (final src in const [
        CameraBrand.nikon,
        CameraBrand.sony,
        CameraBrand.fujifilm,
        CameraBrand.canon,
      ]) {
        final m = CrossBrandColorProfile.neutralizationMatrix(
          sourceBrand: src,
          targetBrand: CameraBrand.hasselblad,
        )!;
        for (var row = 0; row < 3; row++) {
          final sum = m[row * 5] + m[row * 5 + 1] + m[row * 5 + 2];
          expect(sum, closeTo(1.0, 1e-6), reason: '$src row $row sum != 1.0');
          expect(m[row * 5 + 4], 0.0, reason: '$src row $row offset != 0');
        }
        for (var v = 0; v <= 255; v++) {
          final rgba = Uint8List.fromList([v, v, v, 255]);
          CrossBrandColorProfile.applyMatrixToRgbaInPlace(rgba, m);
          expect(rgba[0], v, reason: '$src gray $v R drifted');
          expect(rgba[1], v, reason: '$src gray $v G drifted');
          expect(rgba[2], v, reason: '$src gray $v B drifted');
        }
      }
    });

    test('All 45 built-in presets anchor pure black/white and maintain monotonic gray luminance', () {
      for (final preset in BuiltInFilterPresets.all) {
        final (br, bg, bb) = applyPresetPixel(preset, 0, 0, 0);
        final (wr, wg, wb) = applyPresetPixel(preset, 255, 255, 255);
        final blackSpread = math.max(br, math.max(bg, bb)) - math.min(br, math.min(bg, bb));
        final whiteMin = math.min(wr, math.min(wg, wb));
        final whiteSpread = math.max(wr, math.max(wg, wb)) - whiteMin;

        if (!matteLiftIds.contains(preset.id)) {
          expect(
            math.max(br, math.max(bg, bb)),
            lessThanOrEqualTo(3),
            reason: '${preset.id} lifted pure black to ($br,$bg,$bb)',
          );
        } else {
          expect(
            math.max(br, math.max(bg, bb)),
            inInclusiveRange(4, 16),
            reason: 'Matte preset ${preset.id} should have controlled black lift, got ($br,$bg,$bb)',
          );
        }
        expect(
          blackSpread,
          lessThanOrEqualTo(1),
          reason: '${preset.id} tinted pure black ($br,$bg,$bb)',
        );

        expect(
          whiteMin,
          greaterThanOrEqualTo(248),
          reason: '${preset.id} dirtied pure white to ($wr,$wg,$wb)',
        );
        expect(
          whiteSpread,
          lessThanOrEqualTo(4),
          reason: '${preset.id} tinted pure white ($wr,$wg,$wb)',
        );

        // Monotonic luminance across 256-step gray ramp (allow ±1/255 rounding tolerance).
        var prevY = -1.0;
        for (var v = 0; v <= 255; v++) {
          final (r, g, b) = applyPresetPixel(preset, v, v, v);
          final y = luma709(r, g, b);
          expect(
            y,
            greaterThanOrEqualTo(prevY - 1.0),
            reason: '${preset.id} non-monotonic gray ramp at $v ($prevY -> $y)',
          );
          prevY = y;
        }
      }
    });
  });

  group('Color Science Gate 2: 24-patch skin-tone corridor & portrait safety', () {
    // Fitzpatrick I–VI + East Asian fair, warm, sunlit cheek, shaded skin (all <= 232).
    const skinPatches = <(String, int, int, int)>[
      ('EA Fair Cheek', 228, 188, 166),
      ('EA Porcelain', 224, 180, 158),
      ('EA Warm Neutral', 216, 170, 142),
      ('EA Soft Shadow', 178, 134, 108),
      ('EA Golden Hour', 230, 184, 148),
      ('EA Cool Indoor', 212, 174, 156),
      ('Fitz I Light', 232, 196, 178),
      ('Fitz I Rosy', 226, 182, 166),
      ('Fitz II Fair', 220, 176, 148),
      ('Fitz II Neutral', 210, 164, 136),
      ('Fitz III Olive', 198, 152, 118),
      ('Fitz III Warm', 204, 154, 116),
      ('Fitz III Shade', 162, 120, 92),
      ('Fitz IV Tan', 184, 134, 98),
      ('Fitz IV Golden', 190, 138, 96),
      ('Fitz IV Shade', 142, 100, 72),
      ('Fitz V Brown', 152, 102, 70),
      ('Fitz V Warm', 144, 94, 64),
      ('Fitz V Shade', 112, 74, 50),
      ('Fitz VI Deep', 106, 68, 48),
      ('Fitz VI Rich', 92, 58, 42),
      ('Fitz VI Highlight', 136, 92, 68),
      ('Backlit Rim Skin', 232, 192, 164),
      ('Studio Key Skin', 222, 176, 146),
    ];

    const portraitColorPresetIds = <String>{
      'portra_400',
      'canon_portrait_pink',
      'hasselblad_portrait',
      'nikon_rich_portrait',
      'fuji_astia',
      'master_hamada',
      'master_kawauchi',
      'master_editorial_skin',
      'master_iwai',
      'fuji_pro400h',
      'hncs',
    };

    test('Portrait presets keep R <= 253 (no hard highlight clipping) and healthy R > G >= B corridor', () {
      for (final id in portraitColorPresetIds) {
        final preset = BuiltInFilterPresets.all.firstWhere((p) => p.id == id);
        for (final (label, sr, sg, sb) in skinPatches) {
          final (r, g, b) = applyPresetPixel(preset, sr, sg, sb);
          expect(
            r,
            lessThanOrEqualTo(253),
            reason: '$id clipped skin R channel on $label ($sr,$sg,$sb) -> ($r,$g,$b)',
          );
          expect(
            r,
            greaterThan(g),
            reason: '$id violated R > G on $label -> ($r,$g,$b)',
          );
          expect(
            g,
            greaterThanOrEqualTo(b),
            reason: '$id violated G >= B on $label -> ($r,$g,$b)',
          );
        }
      }
    });

    test('CineStill 800T protects warm skin tones (never flips B > R purple zombie face)', () {
      final preset =
          BuiltInFilterPresets.all.firstWhere((p) => p.id == 'cinestill_800t');
      final (r, g, b) = applyPresetPixel(preset, 224, 180, 158);
      expect(r, greaterThan(b), reason: '800T turned skin purple: ($r,$g,$b)');
      expect(r, greaterThan(g), reason: '800T turned skin cyan/green: ($r,$g,$b)');
    });

    test('Canon Portrait Pink shifts Asian skin slightly peach-pink (not yellower!)', () {
      final canon = BuiltInFilterPresets.all
          .firstWhere((p) => p.id == 'canon_portrait_pink');
      // On warm East Asian skin (216, 170, 142), verify red/blue ratio stays clean
      // and yellow chroma is tamed rather than pushed toward yellow.
      final (r, g, b) = applyPresetPixel(canon, 216, 170, 142);
      expect(r, lessThanOrEqualTo(250));
      expect(r, greaterThan(g));
      expect(g, greaterThan(b));
      expect(canon.recipe!.colorBlender['orange']!.hue, lessThan(0));
      expect(canon.recipe!.colorBlender['yellow']!.chroma, lessThan(0));
    });
  });

  group('Color Science Gate 3: Monochrome panchromatic separation & 360° hue ring', () {
    const bwIds = <String>{
      'fuji_acros',
      'street_mono',
      'master_adams',
      'master_lindbergh',
      'kodak_trix_400',
      'ilford_hp5',
      'ricoh_gr_hi_bw',
      'leica_monochrom',
    };

    test('All 8 B&W presets produce true neutral gray with real Green > Red > Blue separation', () {
      for (final id in bwIds) {
        final preset = BuiltInFilterPresets.all.firstWhere((p) => p.id == id);
        final (rr, rg, rb) = applyPresetPixel(preset, 255, 0, 0);
        final (gr, gg, gb) = applyPresetPixel(preset, 0, 255, 0);
        final (br, bg, bb) = applyPresetPixel(preset, 0, 0, 255);

        // Must be strictly neutral gray.
        expect(rr, rg, reason: '$id red output not gray');
        expect(rg, rb, reason: '$id red output not gray');
        expect(gr, gg, reason: '$id green output not gray');
        expect(br, bb, reason: '$id blue output not gray');

        // Photometric panchromatic ordering: Green > Red > Blue with >= 50/255 separation!
        expect(
          gg,
          greaterThan(rr),
          reason: '$id failed Y(Green) > Y(Red): G=$gg, R=$rr',
        );
        expect(
          rr,
          greaterThan(bb),
          reason: '$id failed Y(Red) > Y(Blue): R=$rr, B=$bb',
        );
        expect(
          gg - bb,
          greaterThanOrEqualTo(50),
          reason: '$id collapsed Green-Blue separation: G=$gg, B=$bb',
        );
      }
    });

    test('360-degree hue ring has smooth 1-degree transitions (no 3D LUT quantization cliffs)', () {
      // Sample representative 33^3 presets across landscape, portrait, and film.
      for (final id in const [
        'nature_by_links',
        'portra_400',
        'fuji_classic_neg',
        'canon_portrait_pink',
        'cinestill_800t',
      ]) {
        final preset = BuiltInFilterPresets.all.firstWhere((p) => p.id == id);
        expect(preset.lut!.size, 33);
        (int, int, int)? prev;
        for (var deg = 0; deg < 360; deg++) {
          final (sr, sg, sb) = _hsvToRgbBytes(deg.toDouble(), 0.72, 0.78);
          final cur = applyPresetPixel(preset, sr, sg, sb);
          if (prev != null) {
            final maxJump = math.max(
              (cur.$1 - prev.$1).abs(),
              math.max((cur.$2 - prev.$2).abs(), (cur.$3 - prev.$3).abs()),
            );
            expect(
              maxJump,
              lessThanOrEqualTo(6),
              reason: '$id hue cliff at $deg°: $prev -> $cur (jump=$maxJump)',
            );
          }
          prev = cur;
        }
      }
    });

    test('Tetrahedral interpolation yields exact 0.00 neutral-axis bleed on analytical LUT', () {
      // Build a LUT where neutral diagonal is identity, while off-diagonal
      // color corners are wildly shifted. Tetrahedral interpolation MUST still
      // return exact neutral gray along (v, v, v)!
      final lut = CubeLut.buildAnalytical3dLut(
        title: 'Neutral Axis Purity',
        size: 9,
        transform: (r, g, b) {
          if ((r - g).abs() < 1e-6 && (g - b).abs() < 1e-6) {
            return (r, g, b);
          }
          return (
            (r * 0.2 + 0.8).clamp(0.0, 1.0),
            (g * 0.3).clamp(0.0, 1.0),
            (b * 0.5 + 0.4).clamp(0.0, 1.0),
          );
        },
      );
      for (var i = 0; i <= 255; i++) {
        final v = i / 255.0;
        final (or, og, ob) = lut.sample(v, v, v);
        expect(or, closeTo(v, 1e-5));
        expect(og, closeTo(v, 1e-5));
        expect(ob, closeTo(v, 1e-5));
      }
    });
  });

  group('Color Science Gate 4: Intensity continuity, PCHIP identity, NP3 & XMP fidelity', () {
    test('crossBrandMatch scales smoothly with intensity (2% differs <= 3/255 from raw)', () {
      for (final preset in const [
        BuiltInFilterPresets.hncs,
        BuiltInFilterPresets.classicChrome,
        BuiltInFilterPresets.sonyVivid2,
      ]) {
        for (final (sr, sg, sb) in const [
          (224, 180, 158),
          (40, 160, 80),
          (60, 110, 210),
        ]) {
          final (r, g, b) = applyPresetPixel(
            preset,
            sr,
            sg,
            sb,
            intensity: 0.02,
            sourceBrand: CameraBrand.nikon,
            crossBrand: true,
          );
          final maxDiff = math.max(
            (r - sr).abs(),
            math.max((g - sg).abs(), (b - sb).abs()),
          );
          expect(
            maxDiff,
            lessThanOrEqualTo(3),
            reason: '${preset.id} jumped at 2% intensity with crossBrandMatch: ($sr,$sg,$sb)->($r,$g,$b)',
          );
        }
      }
    });

    test('PCHIP tone curve returns exact identity on collinear control points (no smoothstep stairs)', () {
      const identityCurveRecipe = NikonNp3Recipe(
        name: 'Identity Curve',
        toneCurvePoints: <(double, double)>[
          (0.0, 0.0),
          (0.25, 0.25),
          (0.50, 0.50),
          (0.75, 0.75),
          (1.0, 1.0),
        ],
      );
      final lut = identityCurveRecipe.compileToCubeLut(size: 17);
      for (var i = 0; i <= 255; i += 5) {
        final v = i / 255.0;
        final (r, g, b) = lut.sample(v, v, v);
        expect(r, closeTo(v, 1e-3), reason: 'Collinear curve distorted at $v');
        expect(g, closeTo(v, 1e-3));
        expect(b, closeTo(v, 1e-3));
      }
    });

    test('NP3 writes NCP\\0 magic, preserves explicit blending=0, and roundtrips JSON cleanly', () {
      const recipe = NikonNp3Recipe(
        name: 'Zero Blend Test',
        contrast: 10,
        gradingBlending: 0,
        blackLift: 0.025,
        temperature: 12,
        tint: -6,
        monochromeWeights: (0.30, 0.60, 0.10),
        toneCurvePoints: <(double, double)>[(0.0, 0.0), (0.5, 0.55), (1.0, 1.0)],
      );
      final bytes = recipe.encodeToNp3Bytes();
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'NCP\x00');
      expect(NikonNp3Parser.looksLikeNp3(bytes), isTrue);
      final parsed = NikonNp3Parser.parse(bytes);
      expect(parsed.gradingBlending, 0.0);

      final roundtrip = NikonNp3Recipe.fromJson(recipe.toJson());
      expect(roundtrip.name, 'Zero Blend Test');
      expect(roundtrip.gradingBlending, 0.0);
      expect(roundtrip.blackLift, closeTo(0.025, 1e-6));
      expect(roundtrip.temperature, 12.0);
      expect(roundtrip.tint, -6.0);
      expect(roundtrip.monochromeWeights, (0.30, 0.60, 0.10));
      expect(roundtrip.toneCurvePoints.length, 3);
    });

    test('XmpPresetParser extracts temperature/tint, whites/blacks, RGB curves, and grayscale mode', () {
      const xmp = '''
<x:xmpmeta xmlns:x="adobe:ns:meta/">
 <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  <rdf:Description rdf:about=""
    xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
    crs:IncrementalTemperature="+18"
    crs:IncrementalTint="-8"
    crs:Whites2012="+12"
    crs:Blacks2012="-14"
    crs:ColorGradeShadowLum="-10"
    crs:ColorGradeHighlightLum="+6"
    crs:ConvertToGrayscale="True"
    crs:GrayMixerRed="+40"
    crs:GrayMixerBlue="-30">
   <crs:ToneCurvePV2012>
    <rdf:Seq>
     <rdf:li>0, 8</rdf:li>
     <rdf:li>128, 134</rdf:li>
     <rdf:li>255, 250</rdf:li>
    </rdf:Seq>
   </crs:ToneCurvePV2012>
   <crs:ToneCurvePV2012Blue>
    <rdf:Seq>
     <rdf:li>0, 10</rdf:li>
     <rdf:li>255, 245</rdf:li>
    </rdf:Seq>
   </crs:ToneCurvePV2012Blue>
  </rdf:Description>
 </rdf:RDF>
</x:xmpmeta>
''';
      final recipe = XmpPresetParser.parse(xmp, fallbackName: 'BW Film');
      expect(recipe.temperature, 18.0);
      expect(recipe.tint, -8.0);
      expect(recipe.whites, 12.0);
      expect(recipe.blacks, -14.0);
      expect(recipe.shadowsWheel.brightness, -10);
      expect(recipe.highlightsWheel.brightness, 6);
      expect(recipe.isMonochrome, isTrue);
      expect(recipe.monochromeWeights, isNotNull);
      expect(recipe.toneCurvePoints.length, 3);
      expect(recipe.blueCurvePoints.length, 2);

      // Compiled LUT must output neutral monochrome!
      final lut = recipe.compileToCubeLut(size: 17);
      final (r, g, b) = lut.sample(0.8, 0.2, 0.1);
      expect((r - g).abs(), lessThan(0.01));
      expect((g - b).abs(), lessThan(0.01));
    });
  });
}

List<double> _blendIdentity(List<double> m, double t) {
  if (t >= 0.9999) return List<double>.from(m, growable: false);
  const id = <double>[
    1, 0, 0, 0, 0,
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 1, 0,
  ];
  return List<double>.generate(
    20,
    (i) => id[i] + (m[i] - id[i]) * t,
    growable: false,
  );
}

(int, int, int) _hsvToRgbBytes(double h, double s, double v) {
  final c = v * s;
  final x = c * (1 - ((h / 60.0) % 2 - 1).abs());
  final m = v - c;
  double r = 0, g = 0, b = 0;
  if (h < 60) {
    r = c; g = x;
  } else if (h < 120) {
    r = x; g = c;
  } else if (h < 180) {
    g = c; b = x;
  } else if (h < 240) {
    g = x; b = c;
  } else if (h < 300) {
    r = x; b = c;
  } else {
    r = c; b = x;
  }
  return (
    ((r + m) * 255).round().clamp(0, 255),
    ((g + m) * 255).round().clamp(0, 255),
    ((b + m) * 255).round().clamp(0, 255),
  );
}
