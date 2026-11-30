import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Pure-Dart ISO/IEC 18004 QR Code matrix generator (Byte mode, ECC Level M,
/// Versions 1–10 supporting up to 213 UTF-8 bytes with zero external packages).
class QrCodeMatrix {
  QrCodeMatrix._({
    required this.version,
    required this.size,
    required this.modules,
  });

  final int version;
  final int size;

  /// Row-major `size * size` module flags (`1` = dark, `0` = light).
  final Uint8List modules;

  bool isDark(int x, int y) => modules[y * size + x] == 1;

  /// Encodes [text] into a compliant ISO 18004 QR matrix (ECC Level M).
  static QrCodeMatrix encode(String text) {
    final utf8Bytes = utf8.encode(text);
    final version = _pickVersionForBytes(utf8Bytes.length);
    final spec = _versionSpecs[version]!;
    final size = version * 4 + 17;

    final dataBits = _encodeDataCodewords(utf8Bytes, version, spec.totalDataCodewords);
    final interleaved = _appendEccAndInterleave(dataBits, spec);

    final grid = Uint8List(size * size);
    final reserved = Uint8List(size * size);

    _placeFinderPatterns(grid, reserved, size);
    _placeAlignmentPatterns(grid, reserved, size, version);
    _placeTimingPatterns(grid, reserved, size);
    _placeDarkModule(grid, reserved, version);
    _reserveFormatInfoAreas(reserved, size);
    if (version >= 7) {
      _placeVersionInfo(grid, reserved, size, version);
    }

    _placeDataBits(grid, reserved, size, interleaved);

    var bestMask = 0;
    var bestPenalty = 1 << 30;
    late Uint8List bestGrid;

    for (var mask = 0; mask < 8; mask++) {
      final candidate = Uint8List.fromList(grid);
      _applyMask(candidate, reserved, size, mask);
      _placeFormatInfo(candidate, size, mask);
      final penalty = _evaluatePenalty(candidate, size);
      if (penalty < bestPenalty) {
        bestPenalty = penalty;
        bestMask = mask;
        bestGrid = candidate;
      }
    }

    // Re-ensure format info matches winning mask (already written onto bestGrid).
    assert(bestMask >= 0 && bestMask < 8);
    return QrCodeMatrix._(version: version, size: size, modules: bestGrid);
  }

  /// Formats a standard OS camera-scannable Wi-Fi auto-join payload.
  static String buildWifiPayload({
    required String ssid,
    String password = '',
    String authType = 'WPA',
    bool hidden = false,
  }) {
    final escapedSsid = _escapeWifiField(ssid);
    if (password.isEmpty || authType.toLowerCase() == 'nopass') {
      return hidden
          ? 'WIFI:T:nopass;S:$escapedSsid;H:true;;'
          : 'WIFI:T:nopass;S:$escapedSsid;;';
    }
    final escapedPass = _escapeWifiField(password);
    return hidden
        ? 'WIFI:T:$authType;S:$escapedSsid;P:$escapedPass;H:true;;'
        : 'WIFI:T:$authType;S:$escapedSsid;P:$escapedPass;;';
  }

  static String _escapeWifiField(String input) {
    return input
        .replaceAll(r'\', r'\\')
        .replaceAll(';', r'\;')
        .replaceAll(',', r'\,')
        .replaceAll(':', r'\:');
  }

  static int _pickVersionForBytes(int byteLen) {
    for (var v = 1; v <= 10; v++) {
      final spec = _versionSpecs[v]!;
      final countBits = v <= 9 ? 8 : 16;
      final totalDataBits = spec.totalDataCodewords * 8;
      if (4 + countBits + byteLen * 8 <= totalDataBits) {
        return v;
      }
    }
    throw ArgumentError(
      'QR payload too long ($byteLen bytes); max supported is 213 UTF-8 bytes.',
    );
  }

  static Uint8List _encodeDataCodewords(
    List<int> bytes,
    int version,
    int totalDataCodewords,
  ) {
    final totalBits = totalDataCodewords * 8;
    final bits = <int>[];

    void pushBits(int value, int bitCount) {
      for (var i = bitCount - 1; i >= 0; i--) {
        bits.add((value >> i) & 1);
      }
    }

    // Byte mode indicator (0100) + character count indicator.
    pushBits(0x4, 4);
    pushBits(bytes.length, version <= 9 ? 8 : 16);
    for (final b in bytes) {
      pushBits(b, 8);
    }

    // Terminator (up to 4 zero bits).
    final terminatorLen = math.min(4, totalBits - bits.length);
    for (var i = 0; i < terminatorLen; i++) {
      bits.add(0);
    }

    // Pad to byte boundary.
    while (bits.length % 8 != 0) {
      bits.add(0);
    }

    final codewords = Uint8List(totalDataCodewords);
    final dataBytesCount = bits.length ~/ 8;
    for (var i = 0; i < dataBytesCount; i++) {
      var val = 0;
      for (var b = 0; b < 8; b++) {
        val = (val << 1) | bits[i * 8 + b];
      }
      codewords[i] = val;
    }

    // Pad codewords alternating 0xEC, 0x11.
    var toggle = true;
    for (var i = dataBytesCount; i < totalDataCodewords; i++) {
      codewords[i] = toggle ? 0xEC : 0x11;
      toggle = !toggle;
    }
    return codewords;
  }

  static List<int> _appendEccAndInterleave(
    Uint8List dataCodewords,
    _QrVersionSpec spec,
  ) {
    final dataBlocks = <Uint8List>[];
    final ecBlocks = <Uint8List>[];

    var offset = 0;
    for (var i = 0; i < spec.group1Blocks; i++) {
      final block = dataCodewords.sublist(offset, offset + spec.group1Data);
      offset += spec.group1Data;
      dataBlocks.add(block);
      ecBlocks.add(_rsComputeEcc(block, spec.ecPerBlock));
    }
    for (var i = 0; i < spec.group2Blocks; i++) {
      final block = dataCodewords.sublist(offset, offset + spec.group2Data);
      offset += spec.group2Data;
      dataBlocks.add(block);
      ecBlocks.add(_rsComputeEcc(block, spec.ecPerBlock));
    }

    final streamBytes = <int>[];
    final maxDataLen = math.max(spec.group1Data, spec.group2Data);
    for (var i = 0; i < maxDataLen; i++) {
      for (final b in dataBlocks) {
        if (i < b.length) {
          streamBytes.add(b[i]);
        }
      }
    }
    for (var i = 0; i < spec.ecPerBlock; i++) {
      for (final ec in ecBlocks) {
        streamBytes.add(ec[i]);
      }
    }

    final bits = <int>[];
    for (final byte in streamBytes) {
      for (var i = 7; i >= 0; i--) {
        bits.add((byte >> i) & 1);
      }
    }
    return bits;
  }

  static void _placeFinderPatterns(
    Uint8List grid,
    Uint8List reserved,
    int size,
  ) {
    final origins = <(int, int)>[
      (0, 0),
      (size - 7, 0),
      (0, size - 7),
    ];
    for (final (ox, oy) in origins) {
      for (var dy = -1; dy <= 7; dy++) {
        for (var dx = -1; dx <= 7; dx++) {
          final x = ox + dx;
          final y = oy + dy;
          if (x < 0 || y < 0 || x >= size || y >= size) continue;
          final inOuter = dx >= 0 && dx <= 6 && dy >= 0 && dy <= 6;
          var dark = false;
          if (inOuter) {
            final border = dx == 0 || dx == 6 || dy == 0 || dy == 6;
            final center = dx >= 2 && dx <= 4 && dy >= 2 && dy <= 4;
            dark = border || center;
          }
          grid[y * size + x] = dark ? 1 : 0;
          reserved[y * size + x] = 1;
        }
      }
    }
  }

  static void _placeAlignmentPatterns(
    Uint8List grid,
    Uint8List reserved,
    int size,
    int version,
  ) {
    final coords = _alignmentCoords[version]!;
    if (coords.isEmpty) return;

    for (final cy in coords) {
      for (final cx in coords) {
        if (reserved[cy * size + cx] == 1) continue;
        for (var dy = -2; dy <= 2; dy++) {
          for (var dx = -2; dx <= 2; dx++) {
            final x = cx + dx;
            final y = cy + dy;
            final dark = dx.abs() == 2 || dy.abs() == 2 || (dx == 0 && dy == 0);
            grid[y * size + x] = dark ? 1 : 0;
            reserved[y * size + x] = 1;
          }
        }
      }
    }
  }

  static void _placeTimingPatterns(
    Uint8List grid,
    Uint8List reserved,
    int size,
  ) {
    for (var i = 8; i < size - 8; i++) {
      final bit = i.isEven ? 1 : 0;
      if (reserved[6 * size + i] == 0) {
        grid[6 * size + i] = bit;
        reserved[6 * size + i] = 1;
      }
      if (reserved[i * size + 6] == 0) {
        grid[i * size + 6] = bit;
        reserved[i * size + 6] = 1;
      }
    }
  }

  static void _placeDarkModule(
    Uint8List grid,
    Uint8List reserved,
    int version,
  ) {
    final size = version * 4 + 17;
    final y = 4 * version + 9;
    grid[y * size + 8] = 1;
    reserved[y * size + 8] = 1;
  }

  static void _reserveFormatInfoAreas(Uint8List reserved, int size) {
    for (var i = 0; i <= 8; i++) {
      if (i != 6) {
        reserved[8 * size + i] = 1;
        reserved[i * size + 8] = 1;
      }
    }
    for (var i = 0; i < 8; i++) {
      reserved[8 * size + (size - 1 - i)] = 1;
      if (i < 7) {
        reserved[(size - 1 - i) * size + 8] = 1;
      }
    }
  }

  static void _placeVersionInfo(
    Uint8List grid,
    Uint8List reserved,
    int size,
    int version,
  ) {
    final bits = _bchEncodeVersionInfo(version);
    for (var i = 0; i < 18; i++) {
      final dark = ((bits >> i) & 1) == 1 ? 1 : 0;
      final a = size - 11 + (i % 3);
      final b = i ~/ 3;
      grid[b * size + a] = dark;
      reserved[b * size + a] = 1;
      grid[a * size + b] = dark;
      reserved[a * size + b] = 1;
    }
  }

  static void _placeDataBits(
    Uint8List grid,
    Uint8List reserved,
    int size,
    List<int> bits,
  ) {
    var bitIdx = 0;
    var upward = true;
    var rightCol = size - 1;

    while (rightCol > 0) {
      if (rightCol == 6) {
        rightCol--;
      }
      for (var step = 0; step < size; step++) {
        final y = upward ? (size - 1 - step) : step;
        for (var dx = 0; dx < 2; dx++) {
          final x = rightCol - dx;
          final idx = y * size + x;
          if (reserved[idx] == 1) continue;
          grid[idx] = bitIdx < bits.length ? bits[bitIdx++] : 0;
        }
      }
      upward = !upward;
      rightCol -= 2;
    }
  }

  static void _applyMask(
    Uint8List grid,
    Uint8List reserved,
    int size,
    int maskId,
  ) {
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final idx = y * size + x;
        if (reserved[idx] == 1) continue;
        final invert = switch (maskId) {
          0 => (y + x) % 2 == 0,
          1 => y % 2 == 0,
          2 => x % 3 == 0,
          3 => (y + x) % 3 == 0,
          4 => ((y ~/ 2) + (x ~/ 3)) % 2 == 0,
          5 => ((y * x) % 2) + ((y * x) % 3) == 0,
          6 => (((y * x) % 2) + ((y * x) % 3)) % 2 == 0,
          _ => (((y + x) % 2) + ((y * x) % 3)) % 2 == 0,
        };
        if (invert) {
          grid[idx] ^= 1;
        }
      }
    }
  }

  static void _placeFormatInfo(Uint8List grid, int size, int maskId) {
    // ECC Level M = 00 -> 5 data bits = maskId (0..7).
    final formatBits = _bchEncodeFormatInfo(eccBits: 0, maskId: maskId);

    // Copy 1: top-left around finder (MSB bit 14 -> LSB bit 0).
    const xs1 = [0, 1, 2, 3, 4, 5, 7, 8, 8, 8, 8, 8, 8, 8, 8];
    const ys1 = [8, 8, 8, 8, 8, 8, 8, 8, 7, 5, 4, 3, 2, 1, 0];
    for (var i = 0; i < 15; i++) {
      final dark = ((formatBits >> (14 - i)) & 1) == 1 ? 1 : 0;
      grid[ys1[i] * size + xs1[i]] = dark;
    }

    // Copy 2: bottom-left (bits 14..8) and top-right (bits 7..0).
    for (var i = 0; i < 7; i++) {
      final dark = ((formatBits >> (14 - i)) & 1) == 1 ? 1 : 0;
      grid[(size - 1 - i) * size + 8] = dark;
    }
    for (var i = 7; i < 15; i++) {
      final dark = ((formatBits >> (14 - i)) & 1) == 1 ? 1 : 0;
      grid[8 * size + (size - 15 + i)] = dark;
    }
  }

  static int _bchEncodeFormatInfo({required int eccBits, required int maskId}) {
    final data = (eccBits << 3) | (maskId & 0x7);
    var rem = data << 10;
    const poly = 0x537;
    for (var i = 14; i >= 10; i--) {
      if ((rem & (1 << i)) != 0) {
        rem ^= poly << (i - 10);
      }
    }
    return ((data << 10) | rem) ^ 0x5412;
  }

  static int _bchEncodeVersionInfo(int version) {
    var rem = version << 12;
    const poly = 0x1F25;
    for (var i = 17; i >= 12; i--) {
      if ((rem & (1 << i)) != 0) {
        rem ^= poly << (i - 12);
      }
    }
    return (version << 12) | rem;
  }

  static int _evaluatePenalty(Uint8List grid, int size) {
    var penalty = 0;

    // Rule 1: 5+ consecutive modules in row or column.
    for (var y = 0; y < size; y++) {
      var run = 1;
      for (var x = 1; x < size; x++) {
        if (grid[y * size + x] == grid[y * size + x - 1]) {
          run++;
        } else {
          if (run >= 5) penalty += 3 + (run - 5);
          run = 1;
        }
      }
      if (run >= 5) penalty += 3 + (run - 5);
    }
    for (var x = 0; x < size; x++) {
      var run = 1;
      for (var y = 1; y < size; y++) {
        if (grid[y * size + x] == grid[(y - 1) * size + x]) {
          run++;
        } else {
          if (run >= 5) penalty += 3 + (run - 5);
          run = 1;
        }
      }
      if (run >= 5) penalty += 3 + (run - 5);
    }

    // Rule 2: 2x2 blocks of same color.
    for (var y = 0; y < size - 1; y++) {
      for (var x = 0; x < size - 1; x++) {
        final v = grid[y * size + x];
        if (v == grid[y * size + x + 1] &&
            v == grid[(y + 1) * size + x] &&
            v == grid[(y + 1) * size + x + 1]) {
          penalty += 3;
        }
      }
    }

    // Rule 3: 1:1:3:1:1 finder-like ratios with 4 light modules on one side.
    for (var y = 0; y < size; y++) {
      for (var x = 0; x <= size - 11; x++) {
        if (_matchesFinderPenalty(
          List<int>.generate(11, (i) => grid[y * size + x + i]),
        )) {
          penalty += 40;
        }
      }
    }
    for (var x = 0; x < size; x++) {
      for (var y = 0; y <= size - 11; y++) {
        if (_matchesFinderPenalty(
          List<int>.generate(11, (i) => grid[(y + i) * size + x]),
        )) {
          penalty += 40;
        }
      }
    }

    // Rule 4: dark module ratio deviation from 50%.
    var darkCount = 0;
    for (final m in grid) {
      if (m == 1) darkCount++;
    }
    final pct = (darkCount * 100) ~/ grid.length;
    final prev5 = (pct ~/ 5) * 5;
    final next5 = prev5 + 5;
    penalty += math.min((prev5 - 50).abs() ~/ 5, (next5 - 50).abs() ~/ 5) * 10;

    return penalty;
  }

  static bool _matchesFinderPenalty(List<int> s) {
    const a = [1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0];
    const b = [0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1];
    var matchA = true;
    var matchB = true;
    for (var i = 0; i < 11; i++) {
      if (s[i] != a[i]) matchA = false;
      if (s[i] != b[i]) matchB = false;
    }
    return matchA || matchB;
  }

  // --- GF(256) arithmetic & Reed-Solomon ECC ---

  static final List<int> _gfExp = _buildGfExp();
  static final List<int> _gfLog = _buildGfLog(_gfExp);

  static List<int> _buildGfExp() {
    final exp = List<int>.filled(512, 0);
    var x = 1;
    for (var i = 0; i < 255; i++) {
      exp[i] = x;
      x <<= 1;
      if ((x & 0x100) != 0) {
        x ^= 0x11D;
      }
    }
    for (var i = 255; i < 512; i++) {
      exp[i] = exp[i - 255];
    }
    return exp;
  }

  static List<int> _buildGfLog(List<int> exp) {
    final log = List<int>.filled(256, 0);
    for (var i = 0; i < 255; i++) {
      log[exp[i]] = i;
    }
    return log;
  }

  static int _gfMul(int a, int b) {
    if (a == 0 || b == 0) return 0;
    return _gfExp[_gfLog[a] + _gfLog[b]];
  }

  static List<int> _rsGeneratorPoly(int degree) {
    var poly = <int>[1];
    for (var i = 0; i < degree; i++) {
      final root = _gfExp[i];
      final next = List<int>.filled(poly.length + 1, 0);
      for (var j = 0; j < poly.length; j++) {
        next[j] ^= poly[j];
        next[j + 1] ^= _gfMul(poly[j], root);
      }
      poly = next;
    }
    return poly;
  }

  static Uint8List _rsComputeEcc(Uint8List data, int ecLen) {
    final gen = _rsGeneratorPoly(ecLen);
    final rem = Uint8List(ecLen);
    for (final byte in data) {
      final factor = byte ^ rem[0];
      for (var j = 0; j < ecLen - 1; j++) {
        rem[j] = rem[j + 1] ^ _gfMul(gen[j + 1], factor);
      }
      rem[ecLen - 1] = _gfMul(gen[ecLen], factor);
    }
    return rem;
  }

  static const Map<int, _QrVersionSpec> _versionSpecs = {
    1: _QrVersionSpec(totalDataCodewords: 16, ecPerBlock: 10, group1Blocks: 1, group1Data: 16),
    2: _QrVersionSpec(totalDataCodewords: 28, ecPerBlock: 16, group1Blocks: 1, group1Data: 28),
    3: _QrVersionSpec(totalDataCodewords: 44, ecPerBlock: 26, group1Blocks: 1, group1Data: 44),
    4: _QrVersionSpec(totalDataCodewords: 64, ecPerBlock: 18, group1Blocks: 2, group1Data: 32),
    5: _QrVersionSpec(totalDataCodewords: 86, ecPerBlock: 24, group1Blocks: 2, group1Data: 43),
    6: _QrVersionSpec(totalDataCodewords: 108, ecPerBlock: 16, group1Blocks: 4, group1Data: 27),
    7: _QrVersionSpec(totalDataCodewords: 124, ecPerBlock: 18, group1Blocks: 4, group1Data: 31),
    8: _QrVersionSpec(totalDataCodewords: 154, ecPerBlock: 22, group1Blocks: 2, group1Data: 38, group2Blocks: 2, group2Data: 39),
    9: _QrVersionSpec(totalDataCodewords: 182, ecPerBlock: 22, group1Blocks: 3, group1Data: 36, group2Blocks: 2, group2Data: 37),
    10: _QrVersionSpec(totalDataCodewords: 216, ecPerBlock: 26, group1Blocks: 4, group1Data: 43, group2Blocks: 1, group2Data: 44),
  };

  static const Map<int, List<int>> _alignmentCoords = {
    1: <int>[],
    2: <int>[6, 18],
    3: <int>[6, 22],
    4: <int>[6, 26],
    5: <int>[6, 30],
    6: <int>[6, 34],
    7: <int>[6, 22, 38],
    8: <int>[6, 24, 42],
    9: <int>[6, 26, 46],
    10: <int>[6, 28, 50],
  };
}

class _QrVersionSpec {
  const _QrVersionSpec({
    required this.totalDataCodewords,
    required this.ecPerBlock,
    required this.group1Blocks,
    required this.group1Data,
    this.group2Blocks = 0,
    this.group2Data = 0,
  });

  final int totalDataCodewords;
  final int ecPerBlock;
  final int group1Blocks;
  final int group1Data;
  final int group2Blocks;
  final int group2Data;
}
