import 'dart:math' as math;
import 'dart:typed_data';

import '../camera_contract.dart';
import 'nikon_np3_parser.dart';

/// Adobe `.cube` (1.0) 1D/3D LUT representation and CPU trilinear sampler.
class CubeLut {
  CubeLut({
    required this.title,
    required this.size,
    required this.is3d,
    required List<double> domainMin,
    required List<double> domainMax,
    required this.table,
  })  : domainMin = List<double>.unmodifiable(domainMin),
        domainMax = List<double>.unmodifiable(domainMax) {
    if (domainMin.length != 3 || domainMax.length != 3) {
      throw ArgumentError('domainMin and domainMax must have length 3');
    }
    final expectedLen = is3d ? size * size * size * 3 : size * 3;
    if (table.length != expectedLen) {
      throw ArgumentError(
        'LUT table length mismatch: got ${table.length}, expected $expectedLen',
      );
    }
  }

  final String title;
  final int size;
  final bool is3d;
  final List<double> domainMin;
  final List<double> domainMax;
  final Float32List table;

  /// Parses an Adobe `.cube` 1.0 text file (supporting both 3D and 1D LUTs).
  static CubeLut parse(String text, {String? fallbackTitle}) {
    String? title;
    int? lutSize;
    bool? is3d;
    var domainMin = <double>[0.0, 0.0, 0.0];
    var domainMax = <double>[1.0, 1.0, 1.0];
    final values = <double>[];

    final lines = text.split(RegExp(r'\r?\n'));
    for (var rawLine in lines) {
      final hashIndex = rawLine.indexOf('#');
      if (hashIndex != -1) {
        rawLine = rawLine.substring(0, hashIndex);
      }
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('TITLE')) {
        var rest = line.substring(5).trim();
        if (rest.startsWith('"') && rest.endsWith('"') && rest.length >= 2) {
          rest = rest.substring(1, rest.length - 1);
        }
        if (rest.isNotEmpty) {
          title = rest;
        }
        continue;
      }

      if (line.startsWith('LUT_3D_SIZE')) {
        if (is3d == false) {
          throw const FormatException('Cannot declare both 1D and 3D LUT sizes');
        }
        final parsed = int.tryParse(line.substring(11).trim());
        if (parsed == null || parsed < 2 || parsed > 65) {
          throw const FormatException('Invalid LUT_3D_SIZE (must be 2..65)');
        }
        lutSize = parsed;
        is3d = true;
        continue;
      }

      if (line.startsWith('LUT_1D_SIZE')) {
        if (is3d == true) {
          throw const FormatException('Cannot declare both 1D and 3D LUT sizes');
        }
        final parsed = int.tryParse(line.substring(11).trim());
        if (parsed == null || parsed < 2 || parsed > 4096) {
          throw const FormatException('Invalid LUT_1D_SIZE (must be 2..4096)');
        }
        lutSize = parsed;
        is3d = false;
        continue;
      }

      if (line.startsWith('DOMAIN_MIN')) {
        domainMin = _parseTriplet(line.substring(10).trim(), 'DOMAIN_MIN');
        continue;
      }

      if (line.startsWith('DOMAIN_MAX')) {
        domainMax = _parseTriplet(line.substring(10).trim(), 'DOMAIN_MAX');
        continue;
      }

      // Skip unrecognized metadata keywords such as LUT_1D_INPUT_RANGE.
      final firstChar = line.codeUnitAt(0);
      final looksNumeric = (firstChar >= 48 && firstChar <= 57) ||
          firstChar == 45 ||
          firstChar == 43 ||
          firstChar == 46;
      if (!looksNumeric) {
        continue;
      }

      final triplet = _parseTriplet(line, 'LUT entry');
      values.addAll(triplet);
    }

    if (lutSize == null || is3d == null) {
      throw const FormatException('Missing LUT_3D_SIZE or LUT_1D_SIZE header');
    }

    final expectedEntries = is3d ? lutSize * lutSize * lutSize : lutSize;
    if (values.length != expectedEntries * 3) {
      throw FormatException(
        'Expected $expectedEntries RGB triplets, got ${values.length ~/ 3}',
      );
    }

    for (var i = 0; i < 3; i++) {
      if (domainMax[i] <= domainMin[i]) {
        throw const FormatException('DOMAIN_MAX must be greater than DOMAIN_MIN');
      }
    }

    return CubeLut(
      title: (title == null || title.isEmpty)
          ? (fallbackTitle ?? 'Custom LUT')
          : title,
      size: lutSize,
      is3d: is3d,
      domainMin: domainMin,
      domainMax: domainMax,
      table: Float32List.fromList(values),
    );
  }

  static List<double> _parseTriplet(String raw, String label) {
    final parts = raw.trim().split(RegExp(r'\s+'));
    if (parts.length < 3) {
      throw FormatException('Invalid $label triplet: "$raw"');
    }
    final r = double.tryParse(parts[0]);
    final g = double.tryParse(parts[1]);
    final b = double.tryParse(parts[2]);
    if (r == null || g == null || b == null) {
      throw FormatException('Non-numeric $label triplet: "$raw"');
    }
    return <double>[r, g, b];
  }

  /// Programmatically constructs a 3D `.cube` LUT using normalized RGB [0, 1].
  static CubeLut buildAnalytical3dLut({
    required String title,
    int size = 9,
    required (double, double, double) Function(double r, double g, double b)
        transform,
  }) {
    final table = Float32List(size * size * size * 3);
    final denom = size - 1;
    var offset = 0;
    // Adobe .cube order: R varies fastest, G second, B slowest.
    for (var b = 0; b < size; b++) {
      final fb = b / denom;
      for (var g = 0; g < size; g++) {
        final fg = g / denom;
        for (var r = 0; r < size; r++) {
          final fr = r / denom;
          final (nr, ng, nb) = transform(fr, fg, fb);
          table[offset++] = nr.clamp(0.0, 1.0);
          table[offset++] = ng.clamp(0.0, 1.0);
          table[offset++] = nb.clamp(0.0, 1.0);
        }
      }
    }
    return CubeLut(
      title: title,
      size: size,
      is3d: true,
      domainMin: const [0.0, 0.0, 0.0],
      domainMax: const [1.0, 1.0, 1.0],
      table: table,
    );
  }

  /// Evaluates normalized RGB [0..1] through this LUT via trilinear (3D) or
  /// per-channel linear (1D) interpolation.
  (double, double, double) sample(double r, double g, double b) {
    final nr = ((r - domainMin[0]) / (domainMax[0] - domainMin[0])).clamp(0.0, 1.0);
    final ng = ((g - domainMin[1]) / (domainMax[1] - domainMin[1])).clamp(0.0, 1.0);
    final nb = ((b - domainMin[2]) / (domainMax[2] - domainMin[2])).clamp(0.0, 1.0);

    if (!is3d) {
      return (
        _sample1dChannel(nr, 0),
        _sample1dChannel(ng, 1),
        _sample1dChannel(nb, 2),
      );
    }

    final maxIdx = size - 1;
    final rx = nr * maxIdx;
    final gx = ng * maxIdx;
    final bx = nb * maxIdx;

    final r0 = rx.floor().clamp(0, maxIdx);
    final g0 = gx.floor().clamp(0, maxIdx);
    final b0 = bx.floor().clamp(0, maxIdx);
    final r1 = math.min(r0 + 1, maxIdx);
    final g1 = math.min(g0 + 1, maxIdx);
    final b1 = math.min(b0 + 1, maxIdx);

    final dr = rx - r0;
    final dg = gx - g0;
    final db = bx - b0;

    final c000 = _index3d(r0, g0, b0);
    final c100 = _index3d(r1, g0, b0);
    final c010 = _index3d(r0, g1, b0);
    final c110 = _index3d(r1, g1, b0);
    final c001 = _index3d(r0, g0, b1);
    final c101 = _index3d(r1, g0, b1);
    final c011 = _index3d(r0, g1, b1);
    final c111 = _index3d(r1, g1, b1);

    final outR = _trilerp(
      table[c000],
      table[c100],
      table[c010],
      table[c110],
      table[c001],
      table[c101],
      table[c011],
      table[c111],
      dr,
      dg,
      db,
    );
    final outG = _trilerp(
      table[c000 + 1],
      table[c100 + 1],
      table[c010 + 1],
      table[c110 + 1],
      table[c001 + 1],
      table[c101 + 1],
      table[c011 + 1],
      table[c111 + 1],
      dr,
      dg,
      db,
    );
    final outB = _trilerp(
      table[c000 + 2],
      table[c100 + 2],
      table[c010 + 2],
      table[c110 + 2],
      table[c001 + 2],
      table[c101 + 2],
      table[c011 + 2],
      table[c111 + 2],
      dr,
      dg,
      db,
    );

    return (
      outR.clamp(0.0, 1.0),
      outG.clamp(0.0, 1.0),
      outB.clamp(0.0, 1.0),
    );
  }

  int _index3d(int r, int g, int b) => (b * size * size + g * size + r) * 3;

  double _sample1dChannel(double v, int channel) {
    final maxIdx = size - 1;
    final x = v * maxIdx;
    final i0 = x.floor().clamp(0, maxIdx);
    final i1 = math.min(i0 + 1, maxIdx);
    final frac = x - i0;
    final v0 = table[i0 * 3 + channel];
    final v1 = table[i1 * 3 + channel];
    return (v0 + (v1 - v0) * frac).clamp(0.0, 1.0);
  }

  static double _trilerp(
    double c000,
    double c100,
    double c010,
    double c110,
    double c001,
    double c101,
    double c011,
    double c111,
    double dr,
    double dg,
    double db,
  ) {
    final c00 = c000 + (c100 - c000) * dr;
    final c10 = c010 + (c110 - c010) * dr;
    final c01 = c001 + (c101 - c001) * dr;
    final c11 = c011 + (c111 - c011) * dr;
    final c0 = c00 + (c10 - c00) * dg;
    final c1 = c01 + (c11 - c01) * dg;
    return c0 + (c1 - c0) * db;
  }

  /// Applies this LUT in-place on packed RGBA8888 bytes while preserving alpha.
  void applyToRgbaInPlace(Uint8List rgba, {double intensity = 1.0}) {
    final t = intensity.clamp(0.0, 1.0);
    if (t <= 0.0001) return;
    final inv = 1.0 - t;
    final len = rgba.length - (rgba.length % 4);
    for (var i = 0; i < len; i += 4) {
      final sr = rgba[i] / 255.0;
      final sg = rgba[i + 1] / 255.0;
      final sb = rgba[i + 2] / 255.0;
      final (lr, lg, lb) = sample(sr, sg, sb);
      rgba[i] = ((sr * inv + lr * t) * 255.0).round().clamp(0, 255);
      rgba[i + 1] = ((sg * inv + lg * t) * 255.0).round().clamp(0, 255);
      rgba[i + 2] = ((sb * inv + lb * t) * 255.0).round().clamp(0, 255);
    }
  }

  /// Serializes this LUT back into standard Adobe `.cube` 1.0 text.
  String toCubeText() {
    final sb = StringBuffer()
      ..writeln('TITLE "${title.replaceAll('"', '')}"')
      ..writeln(is3d ? 'LUT_3D_SIZE $size' : 'LUT_1D_SIZE $size')
      ..writeln(
        'DOMAIN_MIN ${domainMin[0]} ${domainMin[1]} ${domainMin[2]}',
      )
      ..writeln(
        'DOMAIN_MAX ${domainMax[0]} ${domainMax[1]} ${domainMax[2]}',
      );
    for (var i = 0; i < table.length; i += 3) {
      sb.writeln(
        '${table[i].toStringAsFixed(6)} '
        '${table[i + 1].toStringAsFixed(6)} '
        '${table[i + 2].toStringAsFixed(6)}',
      );
    }
    return sb.toString();
  }
}

/// Filter preset backed by either a GPU-fast 4x5 color matrix or a `.cube` LUT.
class ColorFilterPreset {
  const ColorFilterPreset({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.category,
    this.sourceBrand,
    this.isCustom = false,
    this.colorMatrix,
    this.lut,
    this.accentHex = 0xFFFF6B35,
  });

  final String id;
  final String name;
  final String subtitle;
  final String category;

  /// Native camera brand for cross-brand color science adaptation (`null` = universal).
  final CameraBrand? sourceBrand;
  final bool isCustom;
  final List<double>? colorMatrix;
  final CubeLut? lut;
  final int accentHex;

  bool get isIdentity => colorMatrix == null && lut == null;
}

abstract final class BuiltInFilterPresets {
  static const List<String> categories = <String>[
    '全部',
    '尼康云创',
    '富士胶片',
    '索尼创意',
    '哈苏自然',
    '佳能人像',
    '经典胶片',
    '自定义',
  ];

  static const original = ColorFilterPreset(
    id: 'original',
    name: '原片直出',
    subtitle: '无调色保持直出',
    category: '原片',
    accentHex: 0xFF98A2B3,
  );

  static const hncs = ColorFilterPreset(
    id: 'hncs',
    name: '哈苏 HNCS',
    subtitle: '自然色彩通透质感',
    category: '哈苏自然',
    sourceBrand: CameraBrand.hasselblad,
    accentHex: 0xFFFF7A2F,
    colorMatrix: <double>[
      1.06, -0.02, -0.02, 0, 2,
      -0.01, 1.05, -0.01, 0, 2,
      -0.02, 0.01, 1.07, 0, 1,
      0, 0, 0, 1, 0,
    ],
  );

  static const classicChrome = ColorFilterPreset(
    id: 'classic_chrome',
    name: '富士 CC',
    subtitle: '经典负片低饱和纪实',
    category: '富士胶片',
    sourceBrand: CameraBrand.fujifilm,
    accentHex: 0xFF00A86B,
    colorMatrix: <double>[
      0.92, 0.08, 0.02, 0, -4,
      0.03, 0.94, 0.05, 0, -2,
      0.02, 0.07, 0.98, 0, 4,
      0, 0, 0, 1, 0,
    ],
  );

  static const fujiAcros = ColorFilterPreset(
    id: 'fuji_acros',
    name: '富士 ACROS',
    subtitle: '细腻胶片银盐黑白',
    category: '富士胶片',
    sourceBrand: CameraBrand.fujifilm,
    accentHex: 0xFFCBD5E1,
    colorMatrix: <double>[
      0.26, 0.62, 0.14, 0, -8,
      0.26, 0.62, 0.14, 0, -8,
      0.26, 0.62, 0.14, 0, -8,
      0, 0, 0, 1, 0,
    ],
  );

  static const sonyVivid2 = ColorFilterPreset(
    id: 'sony_vv2_vivid',
    name: '索尼 VV2',
    subtitle: 'Sony 明亮通透鲜艳直出',
    category: '索尼创意',
    sourceBrand: CameraBrand.sony,
    accentHex: 0xFFF26522,
    colorMatrix: <double>[
      1.12, -0.04, -0.02, 0, 4,
      -0.02, 1.10, -0.02, 0, 4,
      -0.03, -0.01, 1.12, 0, 4,
      0, 0, 0, 1, 0,
    ],
  );

  static const portra400 = ColorFilterPreset(
    id: 'portra_400',
    name: 'Portra 400',
    subtitle: '人像暖肤柔和光影',
    category: '经典胶片',
    accentHex: 0xFFF5B731,
    colorMatrix: <double>[
      1.10, 0.06, -0.04, 0, 8,
      0.02, 1.04, 0.00, 0, 4,
      -0.03, 0.02, 0.92, 0, -2,
      0, 0, 0, 1, 0,
    ],
  );

  static const kodakGold = ColorFilterPreset(
    id: 'kodak_gold',
    name: 'Gold 200',
    subtitle: '阳光琥珀复古暖调',
    category: '经典胶片',
    accentHex: 0xFFEAB308,
    colorMatrix: <double>[
      1.14, 0.04, -0.06, 0, 10,
      0.04, 1.03, -0.03, 0, 4,
      -0.05, 0.00, 0.86, 0, -6,
      0, 0, 0, 1, 0,
    ],
  );

  static const cinestill800t = ColorFilterPreset(
    id: 'cinestill_800t',
    name: '800T 夜景',
    subtitle: '冷青暗部电影钨丝感',
    category: '经典胶片',
    accentHex: 0xFF38BDF8,
    colorMatrix: <double>[
      0.96, -0.02, 0.08, 0, -6,
      0.02, 1.02, 0.06, 0, 2,
      0.06, 0.10, 1.12, 0, 12,
      0, 0, 0, 1, 0,
    ],
  );

  static const streetMono = ColorFilterPreset(
    id: 'street_mono',
    name: '森山黑白',
    subtitle: '高反差街头单色颗粒',
    category: '经典胶片',
    accentHex: 0xFFE5E7EB,
    colorMatrix: <double>[
      0.34, 0.66, 0.14, 0, -16,
      0.34, 0.66, 0.14, 0, -16,
      0.34, 0.66, 0.14, 0, -16,
      0, 0, 0, 1, 0,
    ],
  );

  /// Nikon Imaging Cloud `Nature by Links` recipe (emulated for Z5 & all brands).
  static const NikonNp3Recipe natureByLinksRecipe = NikonNp3Recipe(
    name: 'Nature by Links',
    description: '尼康云创 · Links 自然通透风光与青翠植被配色',
    contrast: 12,
    brightness: 4,
    saturation: 10,
    highlights: -10,
    shadows: 14,
    colorBlender: <String, Np3ColorChannelAdj>{
      'green': Np3ColorChannelAdj(hue: -8, chroma: 18, brightness: 6),
      'yellow': Np3ColorChannelAdj(hue: 4, chroma: 10, brightness: 4),
      'cyan': Np3ColorChannelAdj(hue: -4, chroma: 10, brightness: 2),
      'blue': Np3ColorChannelAdj(hue: 2, chroma: 14, brightness: -2),
      'orange': Np3ColorChannelAdj(hue: 2, chroma: 6, brightness: 4),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 195, chroma: 8, brightness: 0),
    highlightsWheel: Np3ColorWheel(hueDegrees: 42, chroma: 12, brightness: 2),
    gradingBlending: 45,
    gradingBalance: 6,
  );

  static const NikonNp3Recipe _linksCoastalRecipe = NikonNp3Recipe(
    name: 'Links 滨海青调',
    description: '清透海风青蓝暗部 + 通透日光高光',
    contrast: 8,
    brightness: 3,
    saturation: 6,
    highlights: -8,
    shadows: 16,
    colorBlender: <String, Np3ColorChannelAdj>{
      'blue': Np3ColorChannelAdj(hue: -10, chroma: 16, brightness: 4),
      'cyan': Np3ColorChannelAdj(hue: -6, chroma: 14, brightness: 6),
      'orange': Np3ColorChannelAdj(hue: 4, chroma: 8, brightness: 6),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 188, chroma: 14, brightness: 0),
    highlightsWheel: Np3ColorWheel(hueDegrees: 48, chroma: 10, brightness: 0),
    gradingBlending: 55,
  );

  static const NikonNp3Recipe _nikonCloudFilmRecipe = NikonNp3Recipe(
    name: '云创·日系负片',
    description: 'Nikon Imaging Cloud 柔和淡雅负片曲线',
    contrast: -8,
    brightness: 5,
    saturation: -8,
    highlights: -14,
    shadows: 20,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: 4, chroma: -8, brightness: 2),
      'green': Np3ColorChannelAdj(hue: 8, chroma: -10, brightness: 4),
      'blue': Np3ColorChannelAdj(hue: -8, chroma: 8, brightness: 2),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 175, chroma: 10, brightness: 2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 52, chroma: 8, brightness: 0),
    gradingBlending: 48,
  );

  static const NikonNp3Recipe _nikonRichPortraitRecipe = NikonNp3Recipe(
    name: '云创·浓郁人像',
    description: 'EXPEED 7 柔和肤色与通透暗部人像预设',
    contrast: 4,
    brightness: 4,
    saturation: 4,
    highlights: -12,
    shadows: 14,
    colorBlender: <String, Np3ColorChannelAdj>{
      'orange': Np3ColorChannelAdj(hue: 3, chroma: 10, brightness: 10),
      'red': Np3ColorChannelAdj(hue: 4, chroma: 6, brightness: 4),
      'yellow': Np3ColorChannelAdj(hue: -4, chroma: -6, brightness: 4),
    },
    highlightsWheel: Np3ColorWheel(hueDegrees: 38, chroma: 10, brightness: 2),
    gradingBlending: 40,
  );

  static const NikonNp3Recipe _fujiClassicNegRecipe = NikonNp3Recipe(
    name: '富士 Classic Neg',
    description: '高反差经典负片 · 青红撞色氛围感',
    contrast: 16,
    brightness: 2,
    saturation: -6,
    highlights: -10,
    shadows: -6,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: 8, chroma: 12, brightness: -4),
      'orange': Np3ColorChannelAdj(hue: -6, chroma: -8, brightness: 6),
      'green': Np3ColorChannelAdj(hue: 12, chroma: -16, brightness: -6),
      'cyan': Np3ColorChannelAdj(hue: -8, chroma: 14, brightness: 4),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 175, chroma: 14, brightness: -2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 38, chroma: 12, brightness: 0),
    gradingBlending: 58,
  );

  static const NikonNp3Recipe _fujiVelviaRecipe = NikonNp3Recipe(
    name: '富士 Velvia 鲜艳',
    description: '高饱和浓郁风光反转片质感',
    contrast: 18,
    saturation: 22,
    highlights: -6,
    shadows: 4,
    colorBlender: <String, Np3ColorChannelAdj>{
      'green': Np3ColorChannelAdj(hue: -4, chroma: 18, brightness: 4),
      'blue': Np3ColorChannelAdj(hue: 4, chroma: 16, brightness: -4),
      'magenta': Np3ColorChannelAdj(hue: -4, chroma: 12, brightness: 0),
    },
  );

  static const NikonNp3Recipe _sonyFlFilmRecipe = NikonNp3Recipe(
    name: '索尼 FL 胶片',
    description: 'Sony 创意外观 FL · 低饱和冷调质感',
    contrast: 10,
    brightness: 2,
    saturation: -10,
    highlights: -12,
    shadows: 12,
    colorBlender: <String, Np3ColorChannelAdj>{
      'green': Np3ColorChannelAdj(hue: 10, chroma: -14, brightness: 0),
      'blue': Np3ColorChannelAdj(hue: -6, chroma: 10, brightness: 4),
      'orange': Np3ColorChannelAdj(hue: 2, chroma: -4, brightness: 8),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 200, chroma: 10, brightness: 0),
    highlightsWheel: Np3ColorWheel(hueDegrees: 44, chroma: 8, brightness: 0),
    gradingBlending: 45,
  );

  static const NikonNp3Recipe _sonyInMatteRecipe = NikonNp3Recipe(
    name: '索尼 IN 拍立得',
    description: 'Sony 创意外观 IN · 柔和空气雾感胶片',
    contrast: -12,
    brightness: 6,
    saturation: -16,
    highlights: -16,
    shadows: 24,
    shadowsWheel: Np3ColorWheel(hueDegrees: 192, chroma: 10, brightness: 4),
    highlightsWheel: Np3ColorWheel(hueDegrees: 46, chroma: 10, brightness: 0),
    gradingBlending: 52,
  );

  static const NikonNp3Recipe _hasselbladXpanRecipe = NikonNp3Recipe(
    name: '哈苏 XPan 电影',
    description: '电影宽画幅青蓝暗部 + 通透肤色光影',
    contrast: 12,
    brightness: 2,
    saturation: 4,
    highlights: -10,
    shadows: 10,
    colorBlender: <String, Np3ColorChannelAdj>{
      'cyan': Np3ColorChannelAdj(hue: -6, chroma: 12, brightness: 4),
      'orange': Np3ColorChannelAdj(hue: 4, chroma: 6, brightness: 6),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 205, chroma: 14, brightness: -2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 40, chroma: 10, brightness: 2),
    gradingBlending: 50,
  );

  static const NikonNp3Recipe _hasselbladPortraitRecipe = NikonNp3Recipe(
    name: '哈苏柔和人像',
    description: 'HNCS 通透肤色过渡 + 高光柔滑收敛',
    contrast: -4,
    brightness: 4,
    saturation: 4,
    highlights: -14,
    shadows: 16,
    colorBlender: <String, Np3ColorChannelAdj>{
      'orange': Np3ColorChannelAdj(hue: 2, chroma: 6, brightness: 12),
      'red': Np3ColorChannelAdj(hue: 4, chroma: 4, brightness: 6),
    },
    highlightsWheel: Np3ColorWheel(hueDegrees: 38, chroma: 8, brightness: 2),
    gradingBlending: 42,
  );

  static const NikonNp3Recipe _canonPortraitPinkRecipe = NikonNp3Recipe(
    name: '佳能粉嫩人像',
    description: 'Canon 标志性粉嫩通透白皙肤色与蓝调天空',
    contrast: -6,
    brightness: 6,
    saturation: 4,
    highlights: -16,
    shadows: 20,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: 4, chroma: 6, brightness: 10),
      'orange': Np3ColorChannelAdj(hue: 6, chroma: 8, brightness: 18),
      'blue': Np3ColorChannelAdj(hue: -6, chroma: 10, brightness: 4),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 196, chroma: 8, brightness: 2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 34, chroma: 10, brightness: 2),
    gradingBlending: 46,
  );

  static const NikonNp3Recipe _canonEosCyanRecipe = NikonNp3Recipe(
    name: '佳能日系青蓝',
    description: 'Canon 清新糖水片 · 青蓝亮部通透肤质',
    contrast: -8,
    brightness: 6,
    saturation: -4,
    highlights: -14,
    shadows: 22,
    colorBlender: <String, Np3ColorChannelAdj>{
      'cyan': Np3ColorChannelAdj(hue: -4, chroma: 14, brightness: 8),
      'blue': Np3ColorChannelAdj(hue: -10, chroma: 12, brightness: 8),
      'orange': Np3ColorChannelAdj(hue: 4, chroma: -4, brightness: 14),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 190, chroma: 10, brightness: 2),
    gradingBlending: 44,
  );

  static final List<ColorFilterPreset> _cachedAll = _buildAll();

  static List<ColorFilterPreset> _buildAll() {
    final natureLinks = ColorFilterPreset(
      id: 'nature_by_links',
      name: 'Nature by Links',
      subtitle: '尼康云创 · Links 自然风光',
      category: '尼康云创',
      sourceBrand: CameraBrand.nikon,
      accentHex: 0xFFFFE600,
      lut: natureByLinksRecipe.compileToCubeLut(size: 11),
    );
    final linksCoastal = ColorFilterPreset(
      id: 'links_coastal',
      name: 'Links 滨海青调',
      subtitle: '尼康云创风 · 清透青蓝空气感',
      category: '尼康云创',
      sourceBrand: CameraBrand.nikon,
      accentHex: 0xFF2DD4BF,
      lut: _linksCoastalRecipe.compileToCubeLut(size: 11),
    );
    final cloudFilm = ColorFilterPreset(
      id: 'nikon_cloud_film',
      name: '云创·日系负片',
      subtitle: 'Nikon Cloud · 柔和高光空气感',
      category: '尼康云创',
      sourceBrand: CameraBrand.nikon,
      accentHex: 0xFF38BDF8,
      lut: _nikonCloudFilmRecipe.compileToCubeLut(size: 11),
    );
    final richPortrait = ColorFilterPreset(
      id: 'nikon_rich_portrait',
      name: '云创·浓郁人像',
      subtitle: 'Nikon Cloud · 奶油柔和肤色',
      category: '尼康云创',
      sourceBrand: CameraBrand.nikon,
      accentHex: 0xFFF5B731,
      lut: _nikonRichPortraitRecipe.compileToCubeLut(size: 11),
    );

    final fujiClassicNeg = ColorFilterPreset(
      id: 'fuji_classic_neg',
      name: '富士 Classic Neg',
      subtitle: '高反差经典负片 · 青红撞色',
      category: '富士胶片',
      sourceBrand: CameraBrand.fujifilm,
      accentHex: 0xFF00A86B,
      lut: _fujiClassicNegRecipe.compileToCubeLut(size: 11),
    );
    final fujiVelvia = ColorFilterPreset(
      id: 'fuji_velvia',
      name: '富士 Velvia',
      subtitle: '浓郁风光反转片配色',
      category: '富士胶片',
      sourceBrand: CameraBrand.fujifilm,
      accentHex: 0xFF00A86B,
      lut: _fujiVelviaRecipe.compileToCubeLut(size: 11),
    );

    final sonyFl = ColorFilterPreset(
      id: 'sony_fl_film',
      name: '索尼 FL 胶片',
      subtitle: 'Sony 创意外观 FL · 冷调胶片',
      category: '索尼创意',
      sourceBrand: CameraBrand.sony,
      accentHex: 0xFFF26522,
      lut: _sonyFlFilmRecipe.compileToCubeLut(size: 11),
    );
    final sonyIn = ColorFilterPreset(
      id: 'sony_in_matte',
      name: '索尼 IN 拍立得',
      subtitle: 'Sony 创意外观 IN · 空气雾感',
      category: '索尼创意',
      sourceBrand: CameraBrand.sony,
      accentHex: 0xFFF26522,
      lut: _sonyInMatteRecipe.compileToCubeLut(size: 11),
    );

    final hasselbladXpan = ColorFilterPreset(
      id: 'hasselblad_xpan',
      name: '哈苏 XPan 电影',
      subtitle: '宽画幅青蓝暗部电影感',
      category: '哈苏自然',
      sourceBrand: CameraBrand.hasselblad,
      accentHex: 0xFFFF5A1F,
      lut: _hasselbladXpanRecipe.compileToCubeLut(size: 11),
    );
    final hasselbladPortrait = ColorFilterPreset(
      id: 'hasselblad_portrait',
      name: '哈苏柔和人像',
      subtitle: 'HNCS 柔和通透人像过渡',
      category: '哈苏自然',
      sourceBrand: CameraBrand.hasselblad,
      accentHex: 0xFFFF5A1F,
      lut: _hasselbladPortraitRecipe.compileToCubeLut(size: 11),
    );

    final canonPortraitPink = ColorFilterPreset(
      id: 'canon_portrait_pink',
      name: '佳能粉嫩人像',
      subtitle: '白皙透亮粉嫩肤色风格',
      category: '佳能人像',
      sourceBrand: CameraBrand.canon,
      accentHex: 0xFFE01E26,
      lut: _canonPortraitPinkRecipe.compileToCubeLut(size: 11),
    );
    final canonEosCyan = ColorFilterPreset(
      id: 'canon_eos_cyan',
      name: '佳能日系青蓝',
      subtitle: '日系清新通透蓝调风格',
      category: '佳能人像',
      sourceBrand: CameraBrand.canon,
      accentHex: 0xFFE01E26,
      lut: _canonEosCyanRecipe.compileToCubeLut(size: 11),
    );

    return <ColorFilterPreset>[
      original,
      natureLinks,
      fujiClassicNeg,
      sonyFl,
      hncs,
      canonPortraitPink,
      linksCoastal,
      cloudFilm,
      richPortrait,
      classicChrome,
      fujiVelvia,
      fujiAcros,
      sonyIn,
      sonyVivid2,
      hasselbladXpan,
      hasselbladPortrait,
      canonEosCyan,
      portra400,
      kodakGold,
      cinestill800t,
      streetMono,
    ];
  }

  static List<ColorFilterPreset> get all => _cachedAll;

  /// Generates a binary `.NP3` buffer for `Nature by Links` for 1-tap demo import.
  static Uint8List sampleNatureByLinksNp3Bytes() =>
      natureByLinksRecipe.encodeToNp3Bytes();

  /// Built-in sample 3D LUT (Teal shadows + vibrant orange highlights).
  static String sampleTokyoCubeText() {
    final lut = CubeLut.buildAnalytical3dLut(
      title: 'Tokyo Neon 3D',
      size: 9,
      transform: (r, g, b) {
        final lum = 0.299 * r + 0.587 * g + 0.114 * b;
        final shadowWeight = (1.0 - lum).clamp(0.0, 1.0);
        final hiWeight = lum.clamp(0.0, 1.0);
        final nr = (r * 0.96 + hiWeight * 0.14 - shadowWeight * 0.08).clamp(0.0, 1.0);
        final ng = (g * 0.98 + shadowWeight * 0.04 + hiWeight * 0.03).clamp(0.0, 1.0);
        final nb = (b * 1.04 + shadowWeight * 0.14 - hiWeight * 0.05).clamp(0.0, 1.0);
        return (nr, ng, nb);
      },
    );
    return lut.toCubeText();
  }

  /// Built-in sample 3D LUT (Warm editorial golden film curve).
  static String sampleWarmFilmCubeText() {
    final lut = CubeLut.buildAnalytical3dLut(
      title: 'Kyoto Amber 3D',
      size: 9,
      transform: (r, g, b) {
        // Gentle S-curve with lifted warm blacks and golden midtones.
        double scurve(double v) => v * v * (3.0 - 2.0 * v);
        final nr = (0.04 + scurve(r) * 0.96).clamp(0.0, 1.0);
        final ng = (0.03 + scurve(g) * 0.92).clamp(0.0, 1.0);
        final nb = (0.01 + scurve(b) * 0.80).clamp(0.0, 1.0);
        return (nr, ng, nb);
      },
    );
    return lut.toCubeText();
  }
}
