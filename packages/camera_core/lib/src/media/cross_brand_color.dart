import 'dart:typed_data';

import '../camera_contract.dart';

/// Gray-axis-conserving source-camera color science neutralization so cross-brand
/// recipes (e.g., applying a Fujifilm film sim to Nikon/Sony, or Nikon Cloud to Canon)
/// stay balanced without shifting white balance or double-saturating.
///
/// Every non-null matrix strictly preserves achromatic grays (`rowSum == 1.0`,
/// `offset == 0.0`) so neutral blacks, mid-grays, and pure whites (`0..255`)
/// suffer zero chromatic drift.
abstract final class CrossBrandColorProfile {
  /// Returns a 20-element 4x5 RGBA color matrix to normalize [sourceBrand]'s
  /// baseline JPEG/embedded-preview rendering before applying a [targetBrand] recipe.
  /// Returns `null` when both brands match, either is [CameraBrand.generic],
  /// or [sourceBrand] is [CameraBrand.hasselblad] (already neutral colorimetric HNCS).
  static List<double>? neutralizationMatrix({
    required CameraBrand sourceBrand,
    required CameraBrand targetBrand,
  }) {
    if (sourceBrand == targetBrand ||
        sourceBrand == CameraBrand.generic ||
        targetBrand == CameraBrand.generic) {
      return null;
    }
    return switch (sourceBrand) {
      // Gently neutralize Nikon midtone warm yellow-green chroma (row sums === 1.000)
      CameraBrand.nikon => const <double>[
          0.980, 0.015, 0.005, 0, 0,
          0.010, 0.975, 0.015, 0, 0,
          0.005, 0.020, 0.975, 0, 0,
          0, 0, 0, 1, 0,
        ],
      // Gently tame Sony high-chroma green-cyan tendency (row sums === 1.000)
      CameraBrand.sony => const <double>[
          0.990, 0.010, 0.000, 0, 0,
          0.008, 0.984, 0.008, 0, 0,
          0.000, 0.012, 0.988, 0, 0,
          0, 0, 0, 1, 0,
        ],
      // Softly attenuate Fujifilm's already stylized in-camera saturation (row sums === 1.000)
      CameraBrand.fujifilm => const <double>[
          0.950, 0.035, 0.015, 0, 0,
          0.025, 0.950, 0.025, 0, 0,
          0.015, 0.035, 0.950, 0, 0,
          0, 0, 0, 1, 0,
        ],
      // Lightly balance Canon warm-red chroma push (row sums === 1.000)
      CameraBrand.canon => const <double>[
          0.975, 0.020, 0.005, 0, 0,
          0.012, 0.980, 0.008, 0, 0,
          0.008, 0.012, 0.980, 0, 0,
          0, 0, 0, 1, 0,
        ],
      // Hasselblad HNCS is already a neutral colorimetric reference baseline.
      CameraBrand.hasselblad => null,
      CameraBrand.generic => null,
    };
  }

  /// Composes two 4x5 RGBA affine color matrices in double precision:
  /// returns `M = second ∘ first`, equivalent to applying [first] then [second]
  /// without intermediate 8-bit quantization.
  static List<double> compose4x5Matrices(
    List<double> second,
    List<double> first,
  ) {
    if (second.length < 20 || first.length < 20) {
      throw ArgumentError('Both color matrices must have 20 elements');
    }
    final out = List<double>.filled(20, 0.0);
    for (var r = 0; r < 4; r++) {
      final ro = r * 5;
      for (var c = 0; c < 4; c++) {
        out[ro + c] = second[ro] * first[c] +
            second[ro + 1] * first[5 + c] +
            second[ro + 2] * first[10 + c] +
            second[ro + 3] * first[15 + c];
      }
      out[ro + 4] = second[ro] * first[4] +
          second[ro + 1] * first[9] +
          second[ro + 2] * first[14] +
          second[ro + 3] * first[19] +
          second[ro + 4];
    }
    return out;
  }

  /// Human-readable explanation of cross-brand color science adaptation.
  static String describeCompatibility({
    required CameraBrand sourceBrand,
    required CameraBrand targetBrand,
  }) {
    if (sourceBrand == targetBrand ||
        sourceBrand == CameraBrand.generic ||
        targetBrand == CameraBrand.generic) {
      return '同品牌原生色彩匹配';
    }
    final targetName = targetBrand.englishName;
    return switch (sourceBrand) {
      CameraBrand.nikon => '已守恒灰平衡并中和尼康底色，自然衔接 $targetName 影调',
      CameraBrand.sony => '已守恒灰平衡并柔化索尼青绿倾向，适配 $targetName',
      CameraBrand.fujifilm => '已守恒灰平衡并轻度收敛富士饱和度，防叠色过曝',
      CameraBrand.canon => '已守恒灰平衡并微调佳能偏红肤色，还原 $targetName',
      CameraBrand.hasselblad => '哈苏 HNCS 底色最中性通透，可直接无损跨品牌套色',
      CameraBrand.generic => '跨品牌智能色彩均衡已启用',
    };
  }

  /// Applies a 20-element 4x5 RGBA color matrix in-place on packed RGBA8888 pixels.
  static void applyMatrixToRgbaInPlace(Uint8List rgba, List<double> matrix) {
    if (matrix.length < 20) return;
    final m0 = matrix[0], m1 = matrix[1], m2 = matrix[2], m3 = matrix[3], m4 = matrix[4];
    final m5 = matrix[5], m6 = matrix[6], m7 = matrix[7], m8 = matrix[8], m9 = matrix[9];
    final m10 = matrix[10], m11 = matrix[11], m12 = matrix[12], m13 = matrix[13], m14 = matrix[14];
    final len = rgba.length - (rgba.length % 4);
    for (var i = 0; i < len; i += 4) {
      final r = rgba[i].toDouble();
      final g = rgba[i + 1].toDouble();
      final b = rgba[i + 2].toDouble();
      final a = rgba[i + 3].toDouble();

      final nr = m0 * r + m1 * g + m2 * b + m3 * a + m4;
      final ng = m5 * r + m6 * g + m7 * b + m8 * a + m9;
      final nb = m10 * r + m11 * g + m12 * b + m13 * a + m14;

      rgba[i] = nr.round().clamp(0, 255);
      rgba[i + 1] = ng.round().clamp(0, 255);
      rgba[i + 2] = nb.round().clamp(0, 255);
    }
  }
}
