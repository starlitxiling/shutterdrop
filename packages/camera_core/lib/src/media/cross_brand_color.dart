import 'dart:typed_data';

import '../camera_contract.dart';

/// Mild source-camera color science neutralization so cross-brand recipes
/// (e.g., applying a Fujifilm film sim to Nikon/Sony, or Nikon Cloud to Hasselblad)
/// stay balanced without double-saturation or shadow tint clash.
abstract final class CrossBrandColorProfile {
  /// Returns a 20-element 4x5 RGBA color matrix to normalize [sourceBrand]'s
  /// baseline JPEG/embedded-preview rendering before applying a [targetBrand] recipe.
  /// Returns `null` when both brands match or either is [CameraBrand.generic].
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
      // Slightly clean Nikon warm yellow-green midtone cast
      CameraBrand.nikon => const <double>[
          0.99, 0.00, 0.01, 0, 0,
          0.00, 0.985, 0.015, 0, -1,
          0.01, 0.00, 1.02, 0, 1,
          0, 0, 0, 1, 0,
        ],
      // Gently warm Sony cyan-green shadow push
      CameraBrand.sony => const <double>[
          1.02, 0.00, -0.01, 0, 1,
          0.00, 0.98, 0.01, 0, -1,
          -0.01, 0.01, 1.01, 0, 0,
          0, 0, 0, 1, 0,
        ],
      // Slightly soften Fujifilm's already stylized film saturation (~0.92x)
      CameraBrand.fujifilm => const <double>[
          0.94, 0.04, 0.02, 0, 0,
          0.03, 0.94, 0.03, 0, 0,
          0.02, 0.04, 0.94, 0, 0,
          0, 0, 0, 1, 0,
        ],
      // Softly balance Canon warm-magenta skin push
      CameraBrand.canon => const <double>[
          0.985, 0.01, 0.005, 0, -1,
          0.005, 1.01, 0.00, 0, 1,
          0.00, 0.005, 1.01, 0, 1,
          0, 0, 0, 1, 0,
        ],
      // Hasselblad HNCS is a neutral colorimetric baseline; ultra-light clarity
      CameraBrand.hasselblad => const <double>[
          1.00, 0.00, 0.00, 0, 0,
          0.00, 1.00, 0.00, 0, 0,
          0.00, 0.00, 1.01, 0, 0,
          0, 0, 0, 1, 0,
        ],
      CameraBrand.generic => null,
    };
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
      CameraBrand.nikon => '已中和尼康偏暖黄绿底色，更自然衔接 $targetName 影调',
      CameraBrand.sony => '已柔化索尼阴影青绿倾向，防肤色发灰 · 适配 $targetName',
      CameraBrand.fujifilm => '已轻度收敛富士机内直出饱和度，防止叠色过曝',
      CameraBrand.canon => '已微调佳能偏红品红肤色倾向，还原 $targetName 质感',
      CameraBrand.hasselblad => '哈苏 HNCS 底色最中性通透，可直接无损跨品牌套色',
      CameraBrand.generic => '跨品牌智能色彩均衡已启用',
    };
  }

  /// Applies a 20-element 4x5 RGBA color matrix in-place on packed RGBA8888 pixels.
  static void applyMatrixToRgbaInPlace(Uint8List rgba, List<double> matrix) {
    if (matrix.length < 20) return;
    final len = rgba.length - (rgba.length % 4);
    for (var i = 0; i < len; i += 4) {
      final r = rgba[i].toDouble();
      final g = rgba[i + 1].toDouble();
      final b = rgba[i + 2].toDouble();
      final a = rgba[i + 3].toDouble();

      final nr = matrix[0] * r + matrix[1] * g + matrix[2] * b + matrix[3] * a + matrix[4];
      final ng = matrix[5] * r + matrix[6] * g + matrix[7] * b + matrix[8] * a + matrix[9];
      final nb = matrix[10] * r + matrix[11] * g + matrix[12] * b + matrix[13] * a + matrix[14];

      rgba[i] = nr.round().clamp(0, 255);
      rgba[i + 1] = ng.round().clamp(0, 255);
      rgba[i + 2] = nb.round().clamp(0, 255);
    }
  }
}
