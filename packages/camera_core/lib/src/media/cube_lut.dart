import 'dart:math' as math;
import 'dart:typed_data';

import '../camera_contract.dart';
import 'nikon_np3_parser.dart';

/// Adobe `.cube` (1.0) 1D/3D LUT representation and CPU tetrahedral sampler.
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
    if (is3d ? (size < 2 || size > 256) : (size < 2 || size > 65536)) {
      throw ArgumentError(
        'Invalid ${is3d ? "3D" : "1D"} LUT size: $size',
      );
    }
    if (domainMin.length != 3 || domainMax.length != 3) {
      throw ArgumentError('domainMin and domainMax must have length 3');
    }
    for (var i = 0; i < 3; i++) {
      final span = domainMax[i] - domainMin[i];
      if (!domainMin[i].isFinite ||
          !domainMax[i].isFinite ||
          !span.isFinite ||
          span <= 0.0) {
        throw ArgumentError(
          'domainMax[$i] - domainMin[$i] must be finite and positive',
        );
      }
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
    int? domainMinLine;
    int? domainMaxLine;
    final values = <double>[];
    final f32Scratch = Float32List(1);

    final lines = text.split(RegExp(r'\r?\n'));
    for (var lineIdx = 0; lineIdx < lines.length; lineIdx++) {
      final lineNumber = lineIdx + 1;
      var rawLine = lines[lineIdx];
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
          throw FormatException(
            'Line $lineNumber: Cannot declare both 1D and 3D LUT sizes',
          );
        }
        final parsed = int.tryParse(line.substring(11).trim());
        if (parsed == null || parsed < 2 || parsed > 256) {
          throw FormatException(
            'Line $lineNumber: Invalid LUT_3D_SIZE (must be 2..256)',
          );
        }
        lutSize = parsed;
        is3d = true;
        continue;
      }

      if (line.startsWith('LUT_1D_SIZE')) {
        if (is3d == true) {
          throw FormatException(
            'Line $lineNumber: Cannot declare both 1D and 3D LUT sizes',
          );
        }
        final parsed = int.tryParse(line.substring(11).trim());
        if (parsed == null || parsed < 2 || parsed > 65536) {
          throw FormatException(
            'Line $lineNumber: Invalid LUT_1D_SIZE (must be 2..65536)',
          );
        }
        lutSize = parsed;
        is3d = false;
        continue;
      }

      if (line.startsWith('DOMAIN_MIN')) {
        domainMin = _parseTriplet(
          line.substring(10).trim(),
          'DOMAIN_MIN',
          lineNumber: lineNumber,
          f32Scratch: f32Scratch,
        );
        domainMinLine = lineNumber;
        continue;
      }

      if (line.startsWith('DOMAIN_MAX')) {
        domainMax = _parseTriplet(
          line.substring(10).trim(),
          'DOMAIN_MAX',
          lineNumber: lineNumber,
          f32Scratch: f32Scratch,
        );
        domainMaxLine = lineNumber;
        continue;
      }

      // Skip unrecognized metadata keywords such as LUT_1D_INPUT_RANGE, but never
      // skip non-finite float tokens like NaN / Infinity / -Infinity.
      final firstToken = line.split(RegExp(r'\s+')).first.toLowerCase();
      final isSpecialNonFinite = firstToken == 'nan' ||
          firstToken == '+nan' ||
          firstToken == '-nan' ||
          firstToken == 'inf' ||
          firstToken == '+inf' ||
          firstToken == '-inf' ||
          firstToken == 'infinity' ||
          firstToken == '+infinity' ||
          firstToken == '-infinity';
      final firstChar = line.codeUnitAt(0);
      final looksNumeric = isSpecialNonFinite ||
          (firstChar >= 48 && firstChar <= 57) ||
          firstChar == 45 ||
          firstChar == 43 ||
          firstChar == 46;
      if (!looksNumeric) {
        continue;
      }

      final triplet = _parseTriplet(
        line,
        'LUT entry',
        lineNumber: lineNumber,
        f32Scratch: f32Scratch,
      );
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
      final span = domainMax[i] - domainMin[i];
      if (!span.isFinite || span <= 0.0) {
        final errLine = domainMaxLine ?? domainMinLine;
        final prefix = errLine != null ? 'Line $errLine: ' : '';
        throw FormatException(
          '${prefix}DOMAIN_MAX must be greater than DOMAIN_MIN with a finite positive span',
        );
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

  static List<double> _parseTriplet(
    String raw,
    String label, {
    required int lineNumber,
    Float32List? f32Scratch,
  }) {
    final parts = raw.trim().split(RegExp(r'\s+'));
    if (parts.length < 3) {
      throw FormatException('Line $lineNumber: Invalid $label triplet: "$raw"');
    }
    final scratch = f32Scratch ?? Float32List(1);
    final out = <double>[];
    for (var i = 0; i < 3; i++) {
      final v = double.tryParse(parts[i]);
      if (v == null) {
        throw FormatException(
          'Line $lineNumber: Non-numeric $label value "${parts[i]}" in "$raw"',
        );
      }
      if (!v.isFinite) {
        throw FormatException(
          'Line $lineNumber: Non-finite $label value "${parts[i]}" in "$raw"',
        );
      }
      scratch[0] = v;
      if (!scratch[0].isFinite) {
        throw FormatException(
          'Line $lineNumber: Float32 overflow in $label value "${parts[i]}" in "$raw"',
        );
      }
      out.add(v);
    }
    return out;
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

  /// Evaluates normalized RGB `[0..1]` through this LUT via 6-tetrahedron
  /// tetrahedral interpolation (3D, zero neutral-axis cross-bleed & 4 vertex
  /// lookups) or per-channel linear interpolation (1D).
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

    final s = size;
    final maxIdx = s - 1;
    final rx = nr * maxIdx;
    final gx = ng * maxIdx;
    final bx = nb * maxIdx;

    final r0 = rx.floor().clamp(0, maxIdx);
    final g0 = gx.floor().clamp(0, maxIdx);
    final b0 = bx.floor().clamp(0, maxIdx);
    final r1 = r0 < maxIdx ? r0 + 1 : maxIdx;
    final g1 = g0 < maxIdx ? g0 + 1 : maxIdx;
    final b1 = b0 < maxIdx ? b0 + 1 : maxIdx;

    final dr = rx - r0;
    final dg = gx - g0;
    final db = bx - b0;

    final strideG = s * 3;
    final strideB = s * s * 3;
    final tbl = table;

    final c000 = b0 * strideB + g0 * strideG + r0 * 3;
    final c111 = b1 * strideB + g1 * strideG + r1 * 3;

    int ca;
    int cb;
    double w0, wa, wb, w1;

    if (dr >= dg) {
      if (dg >= db) {
        // dr >= dg >= db -> (c000, c100, c110, c111)
        ca = b0 * strideB + g0 * strideG + r1 * 3;
        cb = b0 * strideB + g1 * strideG + r1 * 3;
        w0 = 1.0 - dr;
        wa = dr - dg;
        wb = dg - db;
        w1 = db;
      } else if (dr >= db) {
        // dr >= db > dg -> (c000, c100, c101, c111)
        ca = b0 * strideB + g0 * strideG + r1 * 3;
        cb = b1 * strideB + g0 * strideG + r1 * 3;
        w0 = 1.0 - dr;
        wa = dr - db;
        wb = db - dg;
        w1 = dg;
      } else {
        // db > dr >= dg -> (c000, c001, c101, c111)
        ca = b1 * strideB + g0 * strideG + r0 * 3;
        cb = b1 * strideB + g0 * strideG + r1 * 3;
        w0 = 1.0 - db;
        wa = db - dr;
        wb = dr - dg;
        w1 = dg;
      }
    } else {
      if (db >= dg) {
        // db >= dg > dr -> (c000, c001, c011, c111)
        ca = b1 * strideB + g0 * strideG + r0 * 3;
        cb = b1 * strideB + g1 * strideG + r0 * 3;
        w0 = 1.0 - db;
        wa = db - dg;
        wb = dg - dr;
        w1 = dr;
      } else if (db >= dr) {
        // dg > db >= dr -> (c000, c010, c011, c111)
        ca = b0 * strideB + g1 * strideG + r0 * 3;
        cb = b1 * strideB + g1 * strideG + r0 * 3;
        w0 = 1.0 - dg;
        wa = dg - db;
        wb = db - dr;
        w1 = dr;
      } else {
        // dg > dr > db -> (c000, c010, c110, c111)
        ca = b0 * strideB + g1 * strideG + r0 * 3;
        cb = b0 * strideB + g1 * strideG + r1 * 3;
        w0 = 1.0 - dg;
        wa = dg - dr;
        wb = dr - db;
        w1 = db;
      }
    }

    final outR =
        w0 * tbl[c000] + wa * tbl[ca] + wb * tbl[cb] + w1 * tbl[c111];
    final outG =
        w0 * tbl[c000 + 1] + wa * tbl[ca + 1] + wb * tbl[cb + 1] + w1 * tbl[c111 + 1];
    final outB =
        w0 * tbl[c000 + 2] + wa * tbl[ca + 2] + wb * tbl[cb + 2] + w1 * tbl[c111 + 2];

    return (
      outR.isFinite ? outR.clamp(0.0, 1.0) : 0.0,
      outG.isFinite ? outG.clamp(0.0, 1.0) : 0.0,
      outB.isFinite ? outB.clamp(0.0, 1.0) : 0.0,
    );
  }

  double _sample1dChannel(double v, int channel) {
    final maxIdx = size - 1;
    final x = v * maxIdx;
    final i0 = x.floor().clamp(0, maxIdx);
    final i1 = math.min(i0 + 1, maxIdx);
    final frac = x - i0;
    final v0 = table[i0 * 3 + channel];
    final v1 = table[i1 * 3 + channel];
    final out = v0 + (v1 - v0) * frac;
    return out.isFinite ? out.clamp(0.0, 1.0) : 0.0;
  }

  /// Applies this LUT in-place on packed RGBA8888 bytes while preserving alpha.
  /// Uses inlined 6-tetrahedron lookup with zero per-pixel Record allocation.
  void applyToRgbaInPlace(Uint8List rgba, {double intensity = 1.0}) {
    applyTableToRgbaInPlace(
      rgba,
      table: table,
      size: size,
      is3d: is3d,
      domainMin: domainMin,
      domainMax: domainMax,
      intensity: intensity,
    );
  }

  /// Static isolate-friendly entry point so 4K export can run zero-copy in
  /// `Isolate.run(...)` without capturing a [CubeLut] object wrapper.
  static void applyTableToRgbaInPlace(
    Uint8List rgba, {
    required Float32List table,
    required int size,
    required bool is3d,
    List<double> domainMin = const <double>[0.0, 0.0, 0.0],
    List<double> domainMax = const <double>[1.0, 1.0, 1.0],
    double intensity = 1.0,
  }) {
    final t = intensity.clamp(0.0, 1.0);
    if (t <= 0.0001) return;
    final inv = 1.0 - t;
    final len = rgba.length - (rgba.length % 4);
    final maxIdx = size - 1;
    final dMinR = domainMin[0], dMinG = domainMin[1], dMinB = domainMin[2];
    final dSpanR = domainMax[0] - dMinR;
    final dSpanG = domainMax[1] - dMinG;
    final dSpanB = domainMax[2] - dMinB;
    if (size < 2 ||
        !dSpanR.isFinite ||
        dSpanR <= 0.0 ||
        !dSpanG.isFinite ||
        dSpanG <= 0.0 ||
        !dSpanB.isFinite ||
        dSpanB <= 0.0) {
      return;
    }
    final stdDomain = dMinR == 0.0 &&
        dMinG == 0.0 &&
        dMinB == 0.0 &&
        dSpanR == 1.0 &&
        dSpanG == 1.0 &&
        dSpanB == 1.0;

    if (!is3d) {
      final inv255 = 1.0 / 255.0;
      for (var i = 0; i < len; i += 4) {
        final sr = rgba[i] * inv255;
        final sg = rgba[i + 1] * inv255;
        final sb = rgba[i + 2] * inv255;
        final nr = stdDomain ? sr : ((sr - dMinR) / dSpanR).clamp(0.0, 1.0);
        final ng = stdDomain ? sg : ((sg - dMinG) / dSpanG).clamp(0.0, 1.0);
        final nb = stdDomain ? sb : ((sb - dMinB) / dSpanB).clamp(0.0, 1.0);

        final xr = nr * maxIdx;
        final r0 = xr.floor().clamp(0, maxIdx);
        final r1 = r0 < maxIdx ? r0 + 1 : maxIdx;
        final lr = table[r0 * 3] + (table[r1 * 3] - table[r0 * 3]) * (xr - r0);

        final xg = ng * maxIdx;
        final g0 = xg.floor().clamp(0, maxIdx);
        final g1 = g0 < maxIdx ? g0 + 1 : maxIdx;
        final lg =
            table[g0 * 3 + 1] + (table[g1 * 3 + 1] - table[g0 * 3 + 1]) * (xg - g0);

        final xb = nb * maxIdx;
        final b0 = xb.floor().clamp(0, maxIdx);
        final b1 = b0 < maxIdx ? b0 + 1 : maxIdx;
        final lb =
            table[b0 * 3 + 2] + (table[b1 * 3 + 2] - table[b0 * 3 + 2]) * (xb - b0);

        final clr = lr.isFinite ? lr.clamp(0.0, 1.0) : 0.0;
        final clg = lg.isFinite ? lg.clamp(0.0, 1.0) : 0.0;
        final clb = lb.isFinite ? lb.clamp(0.0, 1.0) : 0.0;
        rgba[i] = ((sr * inv + clr * t) * 255.0).round().clamp(0, 255);
        rgba[i + 1] = ((sg * inv + clg * t) * 255.0).round().clamp(0, 255);
        rgba[i + 2] = ((sb * inv + clb * t) * 255.0).round().clamp(0, 255);
      }
      return;
    }

    final strideG = size * 3;
    final strideB = size * size * 3;
    final scale255 = maxIdx / 255.0;
    final inv255 = 1.0 / 255.0;
    final invR = stdDomain ? scale255 : (maxIdx / (255.0 * dSpanR));
    final invG = stdDomain ? scale255 : (maxIdx / (255.0 * dSpanG));
    final invB = stdDomain ? scale255 : (maxIdx / (255.0 * dSpanB));
    final fullBlend = t >= 0.9999;

    for (var i = 0; i < len; i += 4) {
      final rawR = rgba[i];
      final rawG = rgba[i + 1];
      final rawB = rgba[i + 2];

      final double rx;
      final double gx;
      final double bx;
      if (stdDomain) {
        rx = rawR * scale255;
        gx = rawG * scale255;
        bx = rawB * scale255;
      } else {
        rx = ((rawR * inv255 - dMinR) / dSpanR).clamp(0.0, 1.0) * maxIdx;
        gx = ((rawG * inv255 - dMinG) / dSpanG).clamp(0.0, 1.0) * maxIdx;
        bx = ((rawB * inv255 - dMinB) / dSpanB).clamp(0.0, 1.0) * maxIdx;
      }
      // Keep invR/invG/invB referenced cleanly if stdDomain false (no unused warnings).
      assert(invR > 0 && invG > 0 && invB > 0);

      final r0 = rx.toInt();
      final g0 = gx.toInt();
      final b0 = bx.toInt();
      final r1 = r0 < maxIdx ? r0 + 1 : maxIdx;
      final g1 = g0 < maxIdx ? g0 + 1 : maxIdx;
      final b1 = b0 < maxIdx ? b0 + 1 : maxIdx;

      final dr = rx - r0;
      final dg = gx - g0;
      final db = bx - b0;

      final b0Off = b0 * strideB;
      final b1Off = b1 * strideB;
      final g0Off = g0 * strideG;
      final g1Off = g1 * strideG;
      final r0Off = r0 * 3;
      final r1Off = r1 * 3;

      final c000 = b0Off + g0Off + r0Off;
      final c111 = b1Off + g1Off + r1Off;

      int ca;
      int cb;
      double w0, wa, wb, w1;

      if (dr >= dg) {
        if (dg >= db) {
          ca = b0Off + g0Off + r1Off;
          cb = b0Off + g1Off + r1Off;
          w0 = 1.0 - dr;
          wa = dr - dg;
          wb = dg - db;
          w1 = db;
        } else if (dr >= db) {
          ca = b0Off + g0Off + r1Off;
          cb = b1Off + g0Off + r1Off;
          w0 = 1.0 - dr;
          wa = dr - db;
          wb = db - dg;
          w1 = dg;
        } else {
          ca = b1Off + g0Off + r0Off;
          cb = b1Off + g0Off + r1Off;
          w0 = 1.0 - db;
          wa = db - dr;
          wb = dr - dg;
          w1 = dg;
        }
      } else {
        if (db >= dg) {
          ca = b1Off + g0Off + r0Off;
          cb = b1Off + g1Off + r0Off;
          w0 = 1.0 - db;
          wa = db - dg;
          wb = dg - dr;
          w1 = dr;
        } else if (db >= dr) {
          ca = b0Off + g1Off + r0Off;
          cb = b1Off + g1Off + r0Off;
          w0 = 1.0 - dg;
          wa = dg - db;
          wb = db - dr;
          w1 = dr;
        } else {
          ca = b0Off + g1Off + r0Off;
          cb = b0Off + g1Off + r1Off;
          w0 = 1.0 - dg;
          wa = dg - dr;
          wb = dr - db;
          w1 = db;
        }
      }

      final lr = w0 * table[c000] + wa * table[ca] + wb * table[cb] + w1 * table[c111];
      final lg = w0 * table[c000 + 1] + wa * table[ca + 1] + wb * table[cb + 1] + w1 * table[c111 + 1];
      final lb = w0 * table[c000 + 2] + wa * table[ca + 2] + wb * table[cb + 2] + w1 * table[c111 + 2];

      final clr = lr.isFinite ? lr.clamp(0.0, 1.0) : 0.0;
      final clg = lg.isFinite ? lg.clamp(0.0, 1.0) : 0.0;
      final clb = lb.isFinite ? lb.clamp(0.0, 1.0) : 0.0;

      if (fullBlend) {
        rgba[i] = (clr * 255.0 + 0.5).toInt().clamp(0, 255);
        rgba[i + 1] = (clg * 255.0 + 0.5).toInt().clamp(0, 255);
        rgba[i + 2] = (clb * 255.0 + 0.5).toInt().clamp(0, 255);
      } else {
        final sr = rawR * inv255;
        final sg = rawG * inv255;
        final sb = rawB * inv255;
        rgba[i] = ((sr * inv + clr * t) * 255.0 + 0.5).toInt().clamp(0, 255);
        rgba[i + 1] = ((sg * inv + clg * t) * 255.0 + 0.5).toInt().clamp(0, 255);
        rgba[i + 2] = ((sb * inv + clb * t) * 255.0 + 0.5).toInt().clamp(0, 255);
      }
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

/// Filter preset backed by a GPU-fast 4x5 color matrix, direct [CubeLut],
/// or a compact parametric [NikonNp3Recipe] compiled lazily into a 3D LUT on first use.
class ColorFilterPreset {
  const ColorFilterPreset({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.category,
    this.sceneTag,
    this.sourceBrand,
    this.isCustom = false,
    this.colorMatrix,
    CubeLut? lut,
    this.recipe,
    this.recipeLutSize = 33,
    this.accentHex = 0xFFFF6B35,
  }) : _directLut = lut;

  static const int _maxCachedLuts = 16;
  static final Map<String, CubeLut> _lazyLutCache = <String, CubeLut>{};

  /// Removes a single preset's lazily compiled 3D LUT from cache (e.g. on delete).
  static void evictCachedLut(String id) {
    _lazyLutCache.remove(id);
  }

  /// Clears all lazily compiled 3D LUTs from cache.
  static void clearCachedLuts() {
    _lazyLutCache.clear();
  }

  final String id;
  final String name;
  final String subtitle;
  final String category;

  /// Optional scene badge such as `'拍景'`, `'拍人'`, or `'景&人'`.
  final String? sceneTag;

  /// Native camera brand for cross-brand color science adaptation (`null` = universal).
  final CameraBrand? sourceBrand;
  final bool isCustom;
  final List<double>? colorMatrix;
  final CubeLut? _directLut;
  final NikonNp3Recipe? recipe;
  final int recipeLutSize;
  final int accentHex;

  /// Lazily compiles and caches 3D LUTs from compact [recipe] structs on first access
  /// (bounded to 16 entries, evicting the oldest entry when full).
  CubeLut? get lut {
    if (_directLut != null) return _directLut;
    final r = recipe;
    if (r == null) return null;
    final cached = _lazyLutCache.remove(id);
    if (cached != null) {
      _lazyLutCache[id] = cached;
      return cached;
    }
    final compiled = r.compileToCubeLut(size: recipeLutSize);
    while (_lazyLutCache.length >= _maxCachedLuts) {
      _lazyLutCache.remove(_lazyLutCache.keys.first);
    }
    _lazyLutCache[id] = compiled;
    return compiled;
  }

  bool get isIdentity =>
      colorMatrix == null && _directLut == null && recipe == null;
}

abstract final class BuiltInFilterPresets {
  static const List<String> categories = <String>[
    '全部',
    '大师·拍景',
    '大师·拍人',
    '尼康云创',
    '富士胶片',
    '索尼创意',
    '哈苏自然',
    '佳能人像',
    '经典胶片',
    '理光·徕卡',
    '氛围电影',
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
    // Row sums === 1.000, zero offset: boosts color purity while anchoring gray/white.
    colorMatrix: <double>[
      1.04, -0.02, -0.02, 0, 0,
      -0.015, 1.03, -0.015, 0, 0,
      -0.015, -0.015, 1.03, 0, 0,
      0, 0, 0, 1, 0,
    ],
  );

  static const NikonNp3Recipe _classicChromeRecipe = NikonNp3Recipe(
    name: '富士 CC',
    description: '经典负片低饱和纪实 · 砖红克制、暗部扎实与深青天空',
    contrast: 14,
    saturation: -12,
    highlights: -10,
    shadows: -6,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: 6, chroma: -14, brightness: -4),
      'orange': Np3ColorChannelAdj(hue: 2, chroma: -8, brightness: 4),
      'green': Np3ColorChannelAdj(hue: 10, chroma: -24, brightness: -8),
      'blue': Np3ColorChannelAdj(hue: -10, chroma: -8, brightness: -10),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 195, chroma: 6, brightness: 0),
    gradingBlending: 46,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.20, 0.17),
      (0.50, 0.50),
      (0.82, 0.85),
      (1.0, 1.0),
    ],
  );

  static const classicChrome = ColorFilterPreset(
    id: 'classic_chrome',
    name: '富士 CC',
    subtitle: '经典负片低饱和纪实',
    category: '富士胶片',
    sceneTag: '拍景',
    sourceBrand: CameraBrand.fujifilm,
    accentHex: 0xFF00A86B,
    recipe: _classicChromeRecipe,
  );

  static const fujiAcros = ColorFilterPreset(
    id: 'fuji_acros',
    name: '富士 ACROS',
    subtitle: '细腻胶片银盐黑白',
    category: '富士胶片',
    sourceBrand: CameraBrand.fujifilm,
    accentHex: 0xFFCBD5E1,
    // Orthopanchromatic green-sensitized silver halide weights (0->0, 255->255).
    colorMatrix: <double>[
      0.25, 0.65, 0.135, 0, -5,
      0.25, 0.65, 0.135, 0, -5,
      0.25, 0.65, 0.135, 0, -5,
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
    // Row sums === 1.000, zero offset: vibrant separation without +6% highlight clip.
    colorMatrix: <double>[
      1.09, -0.06, -0.03, 0, 0,
      -0.03, 1.07, -0.04, 0, 0,
      -0.04, -0.05, 1.09, 0, 0,
      0, 0, 0, 1, 0,
    ],
  );

  static const NikonNp3Recipe _portra400Recipe = NikonNp3Recipe(
    name: 'Portra 400',
    description: 'Kodak Portra 400 · 干净白点、柔和高光滚降与暖蜜桃肤色',
    contrast: -4,
    brightness: 3,
    saturation: -2,
    highlights: -16,
    shadows: 12,
    colorBlender: <String, Np3ColorChannelAdj>{
      'orange': Np3ColorChannelAdj(hue: -2, chroma: -4, brightness: 8),
      'yellow': Np3ColorChannelAdj(hue: -8, chroma: -6, brightness: 4),
      'blue': Np3ColorChannelAdj(hue: -8, chroma: 6, brightness: 2),
    },
    midtonesWheel: Np3ColorWheel(hueDegrees: 36, chroma: 6, brightness: 0),
    gradingBlending: 48,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.25, 0.24),
      (0.75, 0.77),
      (1.0, 0.99),
    ],
  );

  static const portra400 = ColorFilterPreset(
    id: 'portra_400',
    name: 'Portra 400',
    subtitle: '人像暖肤柔和光影',
    category: '经典胶片',
    sceneTag: '拍人',
    accentHex: 0xFFF5B731,
    recipe: _portra400Recipe,
  );

  static const NikonNp3Recipe _kodakGoldRecipe = NikonNp3Recipe(
    name: 'Gold 200',
    description: 'Kodak Gold 200 · 阳光琥珀暖中调与干净白点守恒',
    contrast: 8,
    saturation: 8,
    highlights: -10,
    shadows: 6,
    colorBlender: <String, Np3ColorChannelAdj>{
      'yellow': Np3ColorChannelAdj(hue: -8, chroma: 14, brightness: 4),
      'orange': Np3ColorChannelAdj(hue: -2, chroma: 8, brightness: 4),
      'blue': Np3ColorChannelAdj(hue: -4, chroma: 10, brightness: -4),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 35, chroma: 6, brightness: 0),
    midtonesWheel: Np3ColorWheel(hueDegrees: 42, chroma: 10, brightness: 0),
    gradingBlending: 50,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.22, 0.20),
      (0.76, 0.80),
      (1.0, 1.0),
    ],
  );

  static const kodakGold = ColorFilterPreset(
    id: 'kodak_gold',
    name: 'Gold 200',
    subtitle: '阳光琥珀复古暖调',
    category: '经典胶片',
    sceneTag: '景&人',
    accentHex: 0xFFEAB308,
    recipe: _kodakGoldRecipe,
  );

  static const NikonNp3Recipe _cinestill800tRecipe = NikonNp3Recipe(
    name: '800T 夜景',
    description: 'CineStill 800T · 冷青夜色阴影 + 暖钨丝肤色与霓虹红高光分离',
    contrast: 12,
    saturation: -4,
    highlights: -10,
    shadows: 6,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: 4, chroma: 20, brightness: 4),
      'orange': Np3ColorChannelAdj(hue: -2, chroma: 8, brightness: 6),
      'cyan': Np3ColorChannelAdj(hue: -6, chroma: 16, brightness: 2),
      'blue': Np3ColorChannelAdj(hue: -10, chroma: 14, brightness: -2),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 196, chroma: 18, brightness: 0),
    midtonesWheel: Np3ColorWheel(hueDegrees: 202, chroma: 8, brightness: 0),
    highlightsWheel: Np3ColorWheel(hueDegrees: 28, chroma: 10, brightness: 0),
    gradingBlending: 56,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.20, 0.18),
      (0.78, 0.82),
      (1.0, 1.0),
    ],
  );

  static const cinestill800t = ColorFilterPreset(
    id: 'cinestill_800t',
    name: '800T 夜景',
    subtitle: '冷青暗部电影钨丝感',
    category: '经典胶片',
    sceneTag: '拍景',
    accentHex: 0xFF38BDF8,
    recipe: _cinestill800tRecipe,
  );

  static const streetMono = ColorFilterPreset(
    id: 'street_mono',
    name: '森山黑白',
    subtitle: '高反差街头单色颗粒',
    category: '经典胶片',
    accentHex: 0xFFE5E7EB,
    // Calibrated slope 1.08 centered with -10 toe so top highlights stay intact.
    colorMatrix: <double>[
      0.34, 0.64, 0.10, 0, -10,
      0.34, 0.64, 0.10, 0, -10,
      0.34, 0.64, 0.10, 0, -10,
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
    description: 'EXPEED 7 奶油暖调中灰与柔和肤色人像预设',
    contrast: 4,
    brightness: 3,
    saturation: 4,
    highlights: -12,
    shadows: 12,
    colorBlender: <String, Np3ColorChannelAdj>{
      'orange': Np3ColorChannelAdj(hue: -1, chroma: 6, brightness: 8),
      'red': Np3ColorChannelAdj(hue: 2, chroma: 6, brightness: 4),
      'yellow': Np3ColorChannelAdj(hue: -6, chroma: -8, brightness: 4),
    },
    midtonesWheel: Np3ColorWheel(hueDegrees: 34, chroma: 8, brightness: 0),
    gradingBlending: 42,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.25, 0.25),
      (0.65, 0.68),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _fujiClassicNegRecipe = NikonNp3Recipe(
    name: '富士 Classic Neg',
    description: '高反差经典负片 · 砖红青绿撞色与硬朗胶片曲线',
    contrast: 16,
    brightness: 2,
    saturation: -6,
    highlights: -10,
    shadows: -6,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: 8, chroma: 12, brightness: -4),
      'orange': Np3ColorChannelAdj(hue: 3, chroma: -6, brightness: 5),
      'green': Np3ColorChannelAdj(hue: 12, chroma: -16, brightness: -6),
      'cyan': Np3ColorChannelAdj(hue: -8, chroma: 14, brightness: 4),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 175, chroma: 14, brightness: -2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 38, chroma: 10, brightness: 0),
    gradingBlending: 56,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.18, 0.14),
      (0.52, 0.54),
      (0.85, 0.90),
      (1.0, 1.0),
    ],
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
    description: 'Sony 创意外观 IN · 柔和空气雾感与显式微抬胶片黑位',
    contrast: -12,
    brightness: 4,
    saturation: -16,
    highlights: -16,
    shadows: 18,
    blackLift: 0.032,
    shadowsWheel: Np3ColorWheel(hueDegrees: 192, chroma: 8, brightness: 2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 46, chroma: 8, brightness: 0),
    gradingBlending: 50,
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
    description: 'HNCS 纯净中性高光肩部过渡 · 真实通透肤色还原',
    contrast: -4,
    brightness: 2,
    saturation: 2,
    highlights: -12,
    shadows: 12,
    colorBlender: <String, Np3ColorChannelAdj>{
      'orange': Np3ColorChannelAdj(hue: -1, chroma: 4, brightness: 8),
      'red': Np3ColorChannelAdj(hue: 2, chroma: 4, brightness: 4),
    },
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.50, 0.52),
      (0.85, 0.89),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _canonPortraitPinkRecipe = NikonNp3Recipe(
    name: '佳能粉嫩人像',
    description: 'Canon 标志性粉嫩蜜桃肤色 · 褪黄透亮与干净高光',
    contrast: -6,
    brightness: 4,
    saturation: 2,
    highlights: -14,
    shadows: 16,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: 2, chroma: 4, brightness: 6),
      'orange': Np3ColorChannelAdj(hue: -4, chroma: -2, brightness: 12),
      'yellow': Np3ColorChannelAdj(hue: -6, chroma: -14, brightness: 8),
      'blue': Np3ColorChannelAdj(hue: -6, chroma: 8, brightness: 4),
    },
    highlightsWheel: Np3ColorWheel(hueDegrees: 12, chroma: 6, brightness: 0),
    gradingBlending: 44,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.28, 0.29),
      (0.72, 0.75),
      (1.0, 1.0),
    ],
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

  // --- Master Photographer Presets: Landscape / Street ('大师·拍景') ---

  static const NikonNp3Recipe _wkwRecipe = NikonNp3Recipe(
    name: '王家卫 · 港风霓虹',
    description: '浓郁翡翠暗部 + 暧昧暖琥珀高光 · 王家卫电影氛围',
    contrast: 18,
    brightness: -2,
    saturation: 8,
    highlights: -8,
    shadows: -4,
    colorBlender: <String, Np3ColorChannelAdj>{
      'green': Np3ColorChannelAdj(hue: -14, chroma: 14, brightness: 4),
      'yellow': Np3ColorChannelAdj(hue: -6, chroma: 16, brightness: 4),
      'red': Np3ColorChannelAdj(hue: 4, chroma: 12, brightness: -2),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 158, chroma: 22, brightness: -4),
    highlightsWheel: Np3ColorWheel(hueDegrees: 42, chroma: 18, brightness: 2),
    gradingBlending: 62,
  );

  static const NikonNp3Recipe _wesRecipe = NikonNp3Recipe(
    name: '韦斯安德森 · 童话粉彩',
    description: '对称童话配色 · 奶油暖黄与马卡龙青蓝',
    contrast: -4,
    brightness: 6,
    saturation: 6,
    highlights: -14,
    shadows: 22,
    colorBlender: <String, Np3ColorChannelAdj>{
      'yellow': Np3ColorChannelAdj(hue: -8, chroma: 12, brightness: 12),
      'cyan': Np3ColorChannelAdj(hue: -10, chroma: 14, brightness: 10),
      'red': Np3ColorChannelAdj(hue: 8, chroma: 8, brightness: 6),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 186, chroma: 10, brightness: 4),
    highlightsWheel: Np3ColorWheel(hueDegrees: 48, chroma: 14, brightness: 2),
    gradingBlending: 54,
  );

  static const NikonNp3Recipe _adamsRecipe = NikonNp3Recipe(
    name: '亚当斯 · 区域黑白',
    description: '安塞尔·亚当斯 Zone System · 橙红滤镜压暗蓝天凸显云层银盐黑白',
    contrast: 26,
    brightness: -2,
    saturation: -100,
    isMonochrome: true,
    monochromeWeights: (0.42, 0.52, 0.06),
    highlights: -8,
    shadows: -10,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.18, 0.13),
      (0.50, 0.51),
      (0.82, 0.87),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _saulLeiterRecipe = NikonNp3Recipe(
    name: '索尔莱特 · 雨夜街头',
    description: '街头色彩诗意 · 醒目朱红点缀与沉静冷青阴影',
    contrast: 12,
    brightness: -4,
    saturation: -6,
    highlights: -12,
    shadows: -6,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: -4, chroma: 24, brightness: 4),
      'orange': Np3ColorChannelAdj(hue: 4, chroma: 12, brightness: 4),
      'green': Np3ColorChannelAdj(hue: 12, chroma: -22, brightness: -8),
      'blue': Np3ColorChannelAdj(hue: -6, chroma: -10, brightness: -6),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 198, chroma: 16, brightness: -2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 36, chroma: 10, brightness: 0),
    gradingBlending: 58,
  );

  // --- Master Photographer Presets: Portrait ('大师·拍人') ---

  static const NikonNp3Recipe _hamadaRecipe = NikonNp3Recipe(
    name: '滨田英明 · 清透日系',
    description: '柔和粉青蓝空气感 + 清亮通透日系人像与风景',
    contrast: -10,
    brightness: 8,
    saturation: -4,
    highlights: -18,
    shadows: 24,
    colorBlender: <String, Np3ColorChannelAdj>{
      'cyan': Np3ColorChannelAdj(hue: -8, chroma: 14, brightness: 12),
      'blue': Np3ColorChannelAdj(hue: -12, chroma: 10, brightness: 12),
      'orange': Np3ColorChannelAdj(hue: 4, chroma: -4, brightness: 14),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 194, chroma: 12, brightness: 4),
    highlightsWheel: Np3ColorWheel(hueDegrees: 48, chroma: 8, brightness: 2),
    gradingBlending: 52,
  );

  static const NikonNp3Recipe _kawauchiRecipe = NikonNp3Recipe(
    name: '川内伦子 · 柔和光晕',
    description: '高调柔光梦境 · 微凉青粉光影与轻柔胶片黑位',
    contrast: -14,
    brightness: 8,
    saturation: -10,
    highlights: -14,
    shadows: 22,
    blackLift: 0.026,
    colorBlender: <String, Np3ColorChannelAdj>{
      'magenta': Np3ColorChannelAdj(hue: -6, chroma: 8, brightness: 8),
      'cyan': Np3ColorChannelAdj(hue: -6, chroma: 10, brightness: 10),
      'orange': Np3ColorChannelAdj(hue: -2, chroma: -6, brightness: 10),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 210, chroma: 8, brightness: 4),
    highlightsWheel: Np3ColorWheel(hueDegrees: 24, chroma: 6, brightness: 2),
    gradingBlending: 46,
  );

  static const NikonNp3Recipe _lindberghRecipe = NikonNp3Recipe(
    name: '林德伯格 · 黑白人像',
    description: '彼得·林德伯格电影银盐人像 · 暖肤提亮与富有张力的皮肤灰阶',
    contrast: 18,
    brightness: 0,
    saturation: -100,
    isMonochrome: true,
    monochromeWeights: (0.34, 0.58, 0.08),
    highlights: -8,
    shadows: 8,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.22, 0.19),
      (0.55, 0.58),
      (0.85, 0.89),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _editorialSkinRecipe = NikonNp3Recipe(
    name: '陈漫 · 杂志瓷肌',
    description: '高级时装杂志棚拍 · 透亮暖瓷肤色与冷锐暗调反差',
    contrast: 10,
    brightness: 3,
    saturation: 4,
    highlights: -12,
    shadows: 8,
    colorBlender: <String, Np3ColorChannelAdj>{
      'orange': Np3ColorChannelAdj(hue: -2, chroma: 4, brightness: 12),
      'yellow': Np3ColorChannelAdj(hue: -4, chroma: -10, brightness: 6),
      'red': Np3ColorChannelAdj(hue: 2, chroma: 8, brightness: 4),
      'cyan': Np3ColorChannelAdj(hue: -4, chroma: 8, brightness: -4),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 212, chroma: 10, brightness: -2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 26, chroma: 6, brightness: 2),
    gradingBlending: 48,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.20, 0.18),
      (0.56, 0.59),
      (0.86, 0.90),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _iwaiRecipe = NikonNp3Recipe(
    name: '岩井俊二 · 青涩日光',
    description: '青春逆光电影感 · 青蓝发丝光影与通透暖肤',
    contrast: -8,
    brightness: 7,
    saturation: -6,
    highlights: -16,
    shadows: 24,
    colorBlender: <String, Np3ColorChannelAdj>{
      'blue': Np3ColorChannelAdj(hue: -10, chroma: 12, brightness: 10),
      'green': Np3ColorChannelAdj(hue: 8, chroma: 6, brightness: 8),
      'orange': Np3ColorChannelAdj(hue: 4, chroma: 2, brightness: 12),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 190, chroma: 14, brightness: 2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 44, chroma: 10, brightness: 2),
    gradingBlending: 48,
  );

  // --- Extended Built-in Recipes (Fuji / Film / Ricoh & Leica / Cinema) ---

  static const NikonNp3Recipe _fujiPro400hRecipe = NikonNp3Recipe(
    name: '富士 Pro 400H',
    description: '通透空气感奶油青绿 · 柔美高光过曝宽容度',
    contrast: -10,
    brightness: 6,
    saturation: -6,
    highlights: -18,
    shadows: 24,
    colorBlender: <String, Np3ColorChannelAdj>{
      'green': Np3ColorChannelAdj(hue: 8, chroma: 6, brightness: 8),
      'cyan': Np3ColorChannelAdj(hue: -8, chroma: 14, brightness: 10),
      'orange': Np3ColorChannelAdj(hue: 4, chroma: -6, brightness: 8),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 172, chroma: 10, brightness: 4),
    highlightsWheel: Np3ColorWheel(hueDegrees: 54, chroma: 8, brightness: 2),
    gradingBlending: 46,
  );

  static const NikonNp3Recipe _fujiNostalgicNegRecipe = NikonNp3Recipe(
    name: '富士 Nostalgic Neg',
    description: '琥珀暖中调 + 深沉墨青阴影 · 七十年代美国新彩色胶片感',
    contrast: 8,
    brightness: 2,
    saturation: 4,
    highlights: -12,
    shadows: 8,
    colorBlender: <String, Np3ColorChannelAdj>{
      'orange': Np3ColorChannelAdj(hue: -4, chroma: 10, brightness: 4),
      'yellow': Np3ColorChannelAdj(hue: -10, chroma: 12, brightness: 2),
      'blue': Np3ColorChannelAdj(hue: -10, chroma: -8, brightness: -4),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 178, chroma: 8, brightness: -2),
    midtonesWheel: Np3ColorWheel(hueDegrees: 38, chroma: 12, brightness: 0),
    highlightsWheel: Np3ColorWheel(hueDegrees: 42, chroma: 8, brightness: 0),
    gradingBlending: 54,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.24, 0.22),
      (0.75, 0.78),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _fujiEternaRecipe = NikonNp3Recipe(
    name: '富士 Eterna 电影',
    description: '低反差电影底片曲线 · 温和抬黑与细腻青绿影调',
    contrast: -12,
    brightness: 2,
    saturation: -16,
    highlights: -18,
    shadows: 20,
    blackLift: 0.022,
    colorBlender: <String, Np3ColorChannelAdj>{
      'green': Np3ColorChannelAdj(hue: 10, chroma: -10, brightness: 2),
      'cyan': Np3ColorChannelAdj(hue: -6, chroma: 8, brightness: 0),
      'red': Np3ColorChannelAdj(hue: 4, chroma: -8, brightness: 0),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 186, chroma: 12, brightness: 0),
    highlightsWheel: Np3ColorWheel(hueDegrees: 48, chroma: 6, brightness: -2),
    gradingBlending: 50,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.25, 0.27),
      (0.75, 0.73),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _fujiAstiaRecipe = NikonNp3Recipe(
    name: '富士 ASTIA 柔和',
    description: '反转片明快微反差与纯净肤色 · 零色轮污染日常直出',
    contrast: 10,
    brightness: 3,
    saturation: 6,
    highlights: -10,
    shadows: 4,
    colorBlender: <String, Np3ColorChannelAdj>{
      'orange': Np3ColorChannelAdj(hue: -1, chroma: 6, brightness: 6),
      'red': Np3ColorChannelAdj(hue: 2, chroma: 6, brightness: 4),
      'blue': Np3ColorChannelAdj(hue: -4, chroma: 10, brightness: 4),
    },
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.22, 0.20),
      (0.78, 0.81),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _kodakEktarRecipe = NikonNp3Recipe(
    name: 'Kodak Ektar 100',
    description: '浓郁鲜明色彩与锐利微反差的风光负片之王',
    contrast: 18,
    brightness: 2,
    saturation: 20,
    highlights: -8,
    shadows: 6,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: -2, chroma: 18, brightness: 2),
      'blue': Np3ColorChannelAdj(hue: 4, chroma: 18, brightness: -4),
      'yellow': Np3ColorChannelAdj(hue: -4, chroma: 14, brightness: 4),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 210, chroma: 8, brightness: -2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 38, chroma: 10, brightness: 2),
    gradingBlending: 44,
  );

  static const NikonNp3Recipe _kodakTriXRecipe = NikonNp3Recipe(
    name: 'Kodak Tri-X 400',
    description: '经典街头纪实银盐黑白 · 硬朗扎实中灰反差',
    contrast: 22,
    brightness: -2,
    saturation: -100,
    isMonochrome: true,
    monochromeWeights: (0.30, 0.61, 0.09),
    highlights: -6,
    shadows: -8,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.20, 0.15),
      (0.50, 0.50),
      (0.80, 0.85),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _ilfordHp5Recipe = NikonNp3Recipe(
    name: 'Ilford HP5 Plus',
    description: '英伦宽容度柔和黑白 · 细腻暗部过渡适合人像与阴天',
    contrast: 10,
    brightness: 2,
    saturation: -100,
    isMonochrome: true,
    monochromeWeights: (0.25, 0.63, 0.12),
    highlights: -12,
    shadows: 12,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.22, 0.24),
      (0.76, 0.77),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _agfaVistaRecipe = NikonNp3Recipe(
    name: 'Agfa Vista 200',
    description: '微醺品红高光 + 鲜活街角红蓝胶片质感',
    contrast: 12,
    brightness: 4,
    saturation: 10,
    highlights: -8,
    shadows: 10,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: 6, chroma: 16, brightness: 4),
      'magenta': Np3ColorChannelAdj(hue: -6, chroma: 12, brightness: 4),
      'green': Np3ColorChannelAdj(hue: -8, chroma: 10, brightness: 2),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 196, chroma: 10, brightness: 0),
    highlightsWheel: Np3ColorWheel(hueDegrees: 336, chroma: 10, brightness: 2),
    gradingBlending: 48,
  );

  static const NikonNp3Recipe _ricohPositiveRecipe = NikonNp3Recipe(
    name: '理光 GR 正片',
    description: '经典 GR Positive Film · 深邃青蓝阴影与浓厚街拍色调',
    contrast: 22,
    brightness: -4,
    saturation: 8,
    highlights: -10,
    shadows: -10,
    colorBlender: <String, Np3ColorChannelAdj>{
      'blue': Np3ColorChannelAdj(hue: 6, chroma: 16, brightness: -10),
      'cyan': Np3ColorChannelAdj(hue: 4, chroma: 14, brightness: -6),
      'yellow': Np3ColorChannelAdj(hue: -6, chroma: 10, brightness: -2),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 208, chroma: 16, brightness: -4),
    highlightsWheel: Np3ColorWheel(hueDegrees: 42, chroma: 8, brightness: 0),
    gradingBlending: 56,
  );

  static const NikonNp3Recipe _ricohHiBwRecipe = NikonNp3Recipe(
    name: '理光 GR 高反差黑白',
    description: 'GR Hi-Contrast B&W · 极致黑白光影切割与硬派街拍味',
    contrast: 34,
    brightness: -4,
    saturation: -100,
    isMonochrome: true,
    monochromeWeights: (0.36, 0.54, 0.10),
    highlights: 6,
    shadows: -18,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.16, 0.10),
      (0.50, 0.50),
      (0.84, 0.91),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _leicaMClassicRecipe = NikonNp3Recipe(
    name: '徕卡 M 德味浓彩',
    description: '厚重沉稳暗部与油润高光 · 极具立体感的光学德味',
    contrast: 16,
    brightness: -2,
    saturation: 6,
    highlights: -12,
    shadows: -8,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: -4, chroma: 16, brightness: -2),
      'orange': Np3ColorChannelAdj(hue: -4, chroma: 10, brightness: 2),
      'blue': Np3ColorChannelAdj(hue: 4, chroma: 14, brightness: -8),
      'green': Np3ColorChannelAdj(hue: -6, chroma: 8, brightness: -4),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 220, chroma: 10, brightness: -4),
    highlightsWheel: Np3ColorWheel(hueDegrees: 38, chroma: 12, brightness: 0),
    gradingBlending: 52,
  );

  static const NikonNp3Recipe _leicaMonochromRecipe = NikonNp3Recipe(
    name: '徕卡 Monochrom',
    description: '无滤镜片纯净光度单色 · 通透细腻像金属雕琢般的纯黑白影调',
    contrast: 16,
    brightness: 1,
    saturation: -100,
    isMonochrome: true,
    monochromeWeights: (0.2126, 0.7152, 0.0722),
    highlights: -10,
    shadows: 6,
    toneCurvePoints: <(double, double)>[
      (0.0, 0.0),
      (0.25, 0.23),
      (0.75, 0.78),
      (1.0, 1.0),
    ],
  );

  static const NikonNp3Recipe _kyotoAutumnRecipe = NikonNp3Recipe(
    name: '京都秋枫 · 暖棕',
    description: '寺庙木棕 + 浓郁秋枫暖橙 · 沉静醇厚的复古旅拍调色',
    contrast: 10,
    brightness: 0,
    saturation: 4,
    highlights: -12,
    shadows: 10,
    colorBlender: <String, Np3ColorChannelAdj>{
      'red': Np3ColorChannelAdj(hue: 4, chroma: 18, brightness: 2),
      'orange': Np3ColorChannelAdj(hue: -4, chroma: 16, brightness: 4),
      'yellow': Np3ColorChannelAdj(hue: -10, chroma: 8, brightness: 0),
      'green': Np3ColorChannelAdj(hue: -12, chroma: -18, brightness: -4),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 32, chroma: 14, brightness: -2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 42, chroma: 16, brightness: 2),
    gradingBlending: 54,
  );

  static const NikonNp3Recipe _forestCreamRecipe = NikonNp3Recipe(
    name: '森系 · 奶油青调',
    description: '低饱和柔雾绿意与干净灰白高光 · 治愈森系氛围感',
    contrast: -8,
    brightness: 4,
    saturation: -12,
    highlights: -16,
    shadows: 20,
    colorBlender: <String, Np3ColorChannelAdj>{
      'green': Np3ColorChannelAdj(hue: 10, chroma: -10, brightness: 6),
      'yellow': Np3ColorChannelAdj(hue: 12, chroma: -14, brightness: 6),
      'cyan': Np3ColorChannelAdj(hue: -6, chroma: 12, brightness: 6),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 164, chroma: 14, brightness: 2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 50, chroma: 6, brightness: 2),
    gradingBlending: 48,
  );

  static const NikonNp3Recipe _blueHourRecipe = NikonNp3Recipe(
    name: '蓝调时刻 · 夜景',
    description: '暮光深邃冷蓝与街灯暧昧暖橙碰撞的城市夜拍预设',
    contrast: 14,
    brightness: -2,
    saturation: 6,
    highlights: -10,
    shadows: 8,
    colorBlender: <String, Np3ColorChannelAdj>{
      'blue': Np3ColorChannelAdj(hue: -6, chroma: 22, brightness: 4),
      'cyan': Np3ColorChannelAdj(hue: 6, chroma: 16, brightness: 4),
      'orange': Np3ColorChannelAdj(hue: -6, chroma: 16, brightness: 6),
    },
    shadowsWheel: Np3ColorWheel(hueDegrees: 214, chroma: 20, brightness: -2),
    highlightsWheel: Np3ColorWheel(hueDegrees: 36, chroma: 16, brightness: 2),
    gradingBlending: 60,
  );

  static const List<ColorFilterPreset> _allPresets = <ColorFilterPreset>[
    original,
    ColorFilterPreset(
      id: 'nature_by_links',
      name: 'Nature by Links',
      subtitle: '尼康云创 · Links 自然风光',
      category: '尼康云创',
      sceneTag: '拍景',
      sourceBrand: CameraBrand.nikon,
      accentHex: 0xFFFFE600,
      recipe: natureByLinksRecipe,
    ),
    ColorFilterPreset(
      id: 'master_hamada',
      name: '滨田英明 · 日系清透',
      subtitle: '清透空气感 · 风景人像通吃',
      category: '大师·拍人',
      sceneTag: '景&人',
      accentHex: 0xFF38BDF8,
      recipe: _hamadaRecipe,
    ),
    ColorFilterPreset(
      id: 'master_wkw',
      name: '王家卫 · 港风霓虹',
      subtitle: '翡翠暗部与暧昧钨丝高光',
      category: '大师·拍景',
      sceneTag: '拍景',
      accentHex: 0xFF22C55E,
      recipe: _wkwRecipe,
    ),
    ColorFilterPreset(
      id: 'fuji_classic_neg',
      name: '富士 Classic Neg',
      subtitle: '高反差经典负片 · 青红撞色',
      category: '富士胶片',
      sceneTag: '景&人',
      sourceBrand: CameraBrand.fujifilm,
      accentHex: 0xFF00A86B,
      recipe: _fujiClassicNegRecipe,
    ),
    ColorFilterPreset(
      id: 'sony_fl_film',
      name: '索尼 FL 胶片',
      subtitle: 'Sony 创意外观 FL · 冷调胶片',
      category: '索尼创意',
      sceneTag: '拍景',
      sourceBrand: CameraBrand.sony,
      accentHex: 0xFFF26522,
      recipe: _sonyFlFilmRecipe,
    ),
    hncs,
    ColorFilterPreset(
      id: 'canon_portrait_pink',
      name: '佳能粉嫩人像',
      subtitle: '白皙透亮粉嫩肤色风格',
      category: '佳能人像',
      sceneTag: '拍人',
      sourceBrand: CameraBrand.canon,
      accentHex: 0xFFE01E26,
      recipe: _canonPortraitPinkRecipe,
    ),
    ColorFilterPreset(
      id: 'master_wes',
      name: '韦斯安德森 · 粉彩',
      subtitle: '复古糖果色 · 建筑风光',
      category: '大师·拍景',
      sceneTag: '拍景',
      accentHex: 0xFFF5B731,
      recipe: _wesRecipe,
    ),
    ColorFilterPreset(
      id: 'master_adams',
      name: '亚当斯 · 区域黑白',
      subtitle: '高动态风光银盐黑白',
      category: '大师·拍景',
      sceneTag: '拍景',
      accentHex: 0xFFE2E8F0,
      recipe: _adamsRecipe,
    ),
    ColorFilterPreset(
      id: 'master_saul_leiter',
      name: '索尔莱特 · 街头色彩',
      subtitle: '雨夜朱红与冷青诗意扫街',
      category: '大师·拍景',
      sceneTag: '拍景',
      accentHex: 0xFFEF4444,
      recipe: _saulLeiterRecipe,
    ),
    ColorFilterPreset(
      id: 'master_kawauchi',
      name: '川内伦子 · 柔光',
      subtitle: '高调梦幻清浅粉青光晕',
      category: '大师·拍人',
      sceneTag: '拍人',
      accentHex: 0xFFF472B6,
      recipe: _kawauchiRecipe,
    ),
    ColorFilterPreset(
      id: 'master_lindbergh',
      name: '林德伯格 · 黑白人像',
      subtitle: '经典时装电影质感单色人像',
      category: '大师·拍人',
      sceneTag: '拍人',
      accentHex: 0xFFCBD5E1,
      recipe: _lindberghRecipe,
    ),
    ColorFilterPreset(
      id: 'master_editorial_skin',
      name: '陈漫 · 杂志瓷肌',
      subtitle: '透亮暖瓷肤色 + 锐利冷暗部',
      category: '大师·拍人',
      sceneTag: '拍人',
      accentHex: 0xFFFF6B35,
      recipe: _editorialSkinRecipe,
    ),
    ColorFilterPreset(
      id: 'master_iwai',
      name: '岩井俊二 · 青涩日光',
      subtitle: '青春逆光青蓝氛围感人像',
      category: '大师·拍人',
      sceneTag: '拍人',
      accentHex: 0xFF2DD4BF,
      recipe: _iwaiRecipe,
    ),
    ColorFilterPreset(
      id: 'links_coastal',
      name: 'Links 滨海青调',
      subtitle: '尼康云创风 · 清透青蓝空气感',
      category: '尼康云创',
      sceneTag: '拍景',
      sourceBrand: CameraBrand.nikon,
      accentHex: 0xFF2DD4BF,
      recipe: _linksCoastalRecipe,
    ),
    ColorFilterPreset(
      id: 'nikon_cloud_film',
      name: '云创·日系负片',
      subtitle: 'Nikon Cloud · 柔和高光空气感',
      category: '尼康云创',
      sceneTag: '景&人',
      sourceBrand: CameraBrand.nikon,
      accentHex: 0xFF38BDF8,
      recipe: _nikonCloudFilmRecipe,
    ),
    ColorFilterPreset(
      id: 'nikon_rich_portrait',
      name: '云创·浓郁人像',
      subtitle: 'Nikon Cloud · 奶油柔和肤色',
      category: '尼康云创',
      sceneTag: '拍人',
      sourceBrand: CameraBrand.nikon,
      accentHex: 0xFFF5B731,
      recipe: _nikonRichPortraitRecipe,
    ),
    classicChrome,
    ColorFilterPreset(
      id: 'fuji_velvia',
      name: '富士 Velvia',
      subtitle: '浓郁风光反转片配色',
      category: '富士胶片',
      sceneTag: '拍景',
      sourceBrand: CameraBrand.fujifilm,
      accentHex: 0xFF00A86B,
      recipe: _fujiVelviaRecipe,
    ),
    fujiAcros,
    ColorFilterPreset(
      id: 'sony_in_matte',
      name: '索尼 IN 拍立得',
      subtitle: 'Sony 创意外观 IN · 空气雾感',
      category: '索尼创意',
      sceneTag: '拍人',
      sourceBrand: CameraBrand.sony,
      accentHex: 0xFFF26522,
      recipe: _sonyInMatteRecipe,
    ),
    sonyVivid2,
    ColorFilterPreset(
      id: 'hasselblad_xpan',
      name: '哈苏 XPan 电影',
      subtitle: '宽画幅青蓝暗部电影感',
      category: '哈苏自然',
      sceneTag: '拍景',
      sourceBrand: CameraBrand.hasselblad,
      accentHex: 0xFFFF5A1F,
      recipe: _hasselbladXpanRecipe,
    ),
    ColorFilterPreset(
      id: 'hasselblad_portrait',
      name: '哈苏柔和人像',
      subtitle: 'HNCS 柔和通透人像过渡',
      category: '哈苏自然',
      sceneTag: '拍人',
      sourceBrand: CameraBrand.hasselblad,
      accentHex: 0xFFFF5A1F,
      recipe: _hasselbladPortraitRecipe,
    ),
    ColorFilterPreset(
      id: 'canon_eos_cyan',
      name: '佳能日系青蓝',
      subtitle: '日系清新通透蓝调风格',
      category: '佳能人像',
      sceneTag: '景&人',
      sourceBrand: CameraBrand.canon,
      accentHex: 0xFFE01E26,
      recipe: _canonEosCyanRecipe,
    ),
    portra400,
    kodakGold,
    cinestill800t,
    streetMono,
    ColorFilterPreset(
      id: 'fuji_pro400h',
      name: '富士 Pro 400H',
      subtitle: '空气感奶油青绿日常胶片',
      category: '富士胶片',
      sceneTag: '景&人',
      sourceBrand: CameraBrand.fujifilm,
      accentHex: 0xFF00A86B,
      recipe: _fujiPro400hRecipe,
    ),
    ColorFilterPreset(
      id: 'fuji_nostalgic_neg',
      name: '富士 Nostalgic',
      subtitle: '琥珀暖棕高光怀旧负片',
      category: '富士胶片',
      sceneTag: '景&人',
      sourceBrand: CameraBrand.fujifilm,
      accentHex: 0xFFF59E0B,
      recipe: _fujiNostalgicNegRecipe,
    ),
    ColorFilterPreset(
      id: 'fuji_eterna',
      name: '富士 Eterna',
      subtitle: '低反差柔和银幕青绿电影感',
      category: '富士胶片',
      sceneTag: '拍景',
      sourceBrand: CameraBrand.fujifilm,
      accentHex: 0xFF14B8A6,
      recipe: _fujiEternaRecipe,
    ),
    ColorFilterPreset(
      id: 'fuji_astia',
      name: '富士 ASTIA',
      subtitle: '温和通透肤色与明快日常调',
      category: '富士胶片',
      sceneTag: '拍人',
      sourceBrand: CameraBrand.fujifilm,
      accentHex: 0xFFFB7185,
      recipe: _fujiAstiaRecipe,
    ),
    ColorFilterPreset(
      id: 'kodak_ektar_100',
      name: 'Ektar 100',
      subtitle: '高饱和鲜明风光负片',
      category: '经典胶片',
      sceneTag: '拍景',
      accentHex: 0xFFEF4444,
      recipe: _kodakEktarRecipe,
    ),
    ColorFilterPreset(
      id: 'kodak_trix_400',
      name: 'Tri-X 400',
      subtitle: '经典新闻纪实厚重黑白',
      category: '经典胶片',
      sceneTag: '拍景',
      accentHex: 0xFF94A3B8,
      recipe: _kodakTriXRecipe,
    ),
    ColorFilterPreset(
      id: 'ilford_hp5',
      name: 'Ilford HP5',
      subtitle: '柔和宽容度灰阶人文黑白',
      category: '经典胶片',
      sceneTag: '拍人',
      accentHex: 0xFFCBD5E1,
      recipe: _ilfordHp5Recipe,
    ),
    ColorFilterPreset(
      id: 'agfa_vista_200',
      name: 'Agfa Vista 200',
      subtitle: '品红暖阳鲜活街角胶片',
      category: '经典胶片',
      sceneTag: '景&人',
      accentHex: 0xFFF43F5E,
      recipe: _agfaVistaRecipe,
    ),
    ColorFilterPreset(
      id: 'ricoh_gr_positive',
      name: '理光 GR 正片',
      subtitle: '高对比深青蓝街拍正片',
      category: '理光·徕卡',
      sceneTag: '拍景',
      accentHex: 0xFF0EA5E9,
      recipe: _ricohPositiveRecipe,
    ),
    ColorFilterPreset(
      id: 'ricoh_gr_hi_bw',
      name: 'GR 高反差黑白',
      subtitle: '硬派粗粝光影街拍单色',
      category: '理光·徕卡',
      sceneTag: '拍景',
      accentHex: 0xFF64748B,
      recipe: _ricohHiBwRecipe,
    ),
    ColorFilterPreset(
      id: 'leica_m_classic',
      name: '徕卡 M 德味',
      subtitle: '深沉暗部油润浓厚光学感',
      category: '理光·徕卡',
      sceneTag: '景&人',
      accentHex: 0xFFDC2626,
      recipe: _leicaMClassicRecipe,
    ),
    ColorFilterPreset(
      id: 'leica_monochrom',
      name: '徕卡 Monochrom',
      subtitle: '金属细腻微反差纯黑白',
      category: '理光·徕卡',
      sceneTag: '景&人',
      accentHex: 0xFFE2E8F0,
      recipe: _leicaMonochromRecipe,
    ),
    ColorFilterPreset(
      id: 'cinema_kyoto_autumn',
      name: '京都秋枫 · 暖棕',
      subtitle: '赤陶枫红与醇厚木棕调',
      category: '氛围电影',
      sceneTag: '拍景',
      accentHex: 0xFFD97706,
      recipe: _kyotoAutumnRecipe,
    ),
    ColorFilterPreset(
      id: 'cinema_forest_cream',
      name: '森系 · 奶油青',
      subtitle: '低饱和治愈森林雾绿感',
      category: '氛围电影',
      sceneTag: '景&人',
      accentHex: 0xFF10B981,
      recipe: _forestCreamRecipe,
    ),
    ColorFilterPreset(
      id: 'cinema_blue_hour',
      name: '蓝调时刻 · 夜景',
      subtitle: '暮光深蓝与城市暖灯对比',
      category: '氛围电影',
      sceneTag: '拍景',
      accentHex: 0xFF3B82F6,
      recipe: _blueHourRecipe,
    ),
  ];

  static List<ColorFilterPreset> get all => _allPresets;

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
