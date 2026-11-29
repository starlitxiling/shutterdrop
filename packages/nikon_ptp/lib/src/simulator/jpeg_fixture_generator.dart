import 'dart:math' as math;
import 'dart:typed_data';

/// Pure-Dart baseline JPEG (ITU-T T.81) + NEF/MP4 fixture generator.
///
/// Generates genuine, spec-compliant baseline JPEGs for virtual Nikon Z5
/// thumbnails, large previews, and sample downloads so Flutter `Image.memory`,
/// Skia, Android, iOS, and Chrome decode crisp scenic sample images with zero
/// binary assets checked into git.
abstract final class JpegFixtureGenerator {
  static Uint8List generateSceneJpeg({
    required int seed,
    int width = 160,
    int height = 120,
    int targetMinBytes = 0,
  }) {
    final w = (width + 7) & ~7;
    final h = (height + 7) & ~7;
    final blocksX = w ~/ 8;
    final blocksY = h ~/ 8;

    final out = BytesBuilder(copy: false);
    // SOI
    out.add([0xFF, 0xD8]);
    // APP0 JFIF
    out.add([
      0xFF, 0xE0, 0x00, 0x10,
      0x4A, 0x46, 0x49, 0x46, 0x00, // "JFIF\0"
      0x01, 0x01, // v1.1
      0x00, // units
      0x00, 0x01, 0x00, 0x01, // aspect 1:1
      0x00, 0x00, // no thumb
    ]);

    // DQT table 0 (luminance, q=4) and table 1 (chrominance, q=4)
    const quantStep = 4;
    for (var id = 0; id < 2; id++) {
      out.add([0xFF, 0xDB, 0x00, 0x43, id]);
      for (var i = 0; i < 64; i++) {
        out.addByte(quantStep);
      }
    }

    // SOF0 (Baseline DCT, 8-bit, 3 components 4:4:4)
    out.add([
      0xFF, 0xC0, 0x00, 0x11,
      0x08,
      (h >> 8) & 0xFF, h & 0xFF,
      (w >> 8) & 0xFF, w & 0xFF,
      0x03,
      0x01, 0x11, 0x00, // Y: 1x1, qt 0
      0x02, 0x11, 0x01, // Cb: 1x1, qt 1
      0x03, 0x11, 0x01, // Cr: 1x1, qt 1
    ]);

    // DHT: Standard Annex K tables (Lum DC, Chrom DC, Lum AC, Chrom AC)
    _writeDht(out, 0x00, _lumDcBits, _lumDcVals);
    _writeDht(out, 0x01, _chromDcBits, _chromDcVals);
    _writeDht(out, 0x10, _lumAcBits, _lumAcVals);
    _writeDht(out, 0x11, _chromAcBits, _chromAcVals);

    // SOS
    out.add([
      0xFF, 0xDA, 0x00, 0x0C,
      0x03,
      0x01, 0x00, // Y: DC 0, AC 0
      0x02, 0x11, // Cb: DC 1, AC 1
      0x03, 0x11, // Cr: DC 1, AC 1
      0x00, 0x3F, 0x00,
    ]);

    final bw = _JpegBitWriter(out);
    var prevY = 0;
    var prevCb = 0;
    var prevCr = 0;

    final palette = _scenePalette(seed);

    for (var by = 0; by < blocksY; by++) {
      final ny = by / math.max(1, blocksY - 1);
      for (var bx = 0; bx < blocksX; bx++) {
        final nx = bx / math.max(1, blocksX - 1);
        final rgb = _sampleScene(palette, nx, ny, seed);

        // Convert RGB [0..255] -> centered YCbCr [-128..127]
        final yLevel =
            (0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2]) - 128.0;
        final cbLevel =
            (-0.168736 * rgb[0] - 0.331264 * rgb[1] + 0.5 * rgb[2]);
        final crLevel =
            (0.5 * rgb[0] - 0.418688 * rgb[1] - 0.081312 * rgb[2]);

        // DC coefficient = 8 * level / quantStep
        final qY = ((yLevel * 8.0) / quantStep).round().clamp(-1023, 1023);
        final qCb = ((cbLevel * 8.0) / quantStep).round().clamp(-1023, 1023);
        final qCr = ((crLevel * 8.0) / quantStep).round().clamp(-1023, 1023);

        _encodeDc(bw, qY - prevY, isLum: true);
        prevY = qY;
        // Lum AC EOB = 1010 (len 4)
        bw.writeBits(0x0A, 4);

        _encodeDc(bw, qCb - prevCb, isLum: false);
        prevCb = qCb;
        // Chrom AC EOB = 00 (len 2)
        bw.writeBits(0x00, 2);

        _encodeDc(bw, qCr - prevCr, isLum: false);
        prevCr = qCr;
        // Chrom AC EOB = 00 (len 2)
        bw.writeBits(0x00, 2);
      }
    }

    bw.flush();

    if (targetMinBytes > out.length + 2) {
      // Pad cleanly with a valid COM marker before EOI if exact size floor requested.
      var remaining = targetMinBytes - (out.length + 2);
      while (remaining > 4) {
        final chunkLen = math.min(remaining - 2, 65533);
        out.add([0xFF, 0xFE, (chunkLen >> 8) & 0xFF, chunkLen & 0xFF]);
        final payloadLen = chunkLen - 2;
        out.add(Uint8List(payloadLen));
        remaining -= chunkLen + 2;
      }
    }

    // EOI
    out.add([0xFF, 0xD9]);
    return out.takeBytes();
  }

  /// Generates a realistic deterministic NEF-like container (TIFF-EP header +
  /// embedded full JPEG preview + deterministic RAW sensor payload).
  static Uint8List generateNefFixture({
    required int seed,
    required int totalBytes,
  }) {
    final preview = generateSceneJpeg(seed: seed, width: 320, height: 240);
    final size = math.max(totalBytes, preview.length + 64);
    final out = Uint8List(size);
    // TIFF-LE magic ("II", 42, IFD offset 8)
    out[0] = 0x49;
    out[1] = 0x49;
    out[2] = 0x2A;
    out[3] = 0x00;
    out[4] = 0x08;
    // Copy embedded preview starting at offset 64
    out.setRange(64, 64 + preview.length, preview);
    // Fill remainder deterministically so SHA-256 verification is meaningful.
    var state = (seed * 0x9E3779B1) & 0xFFFFFFFF;
    for (var i = 64 + preview.length; i < size; i++) {
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      out[i] = (state >> 16) & 0xFF;
    }
    return out;
  }

  /// Generates a deterministic QuickTime MOV/MP4 fixture of exact byte length.
  static Uint8List generateVideoFixture({
    required int seed,
    required int totalBytes,
  }) {
    final size = math.max(totalBytes, 64);
    final out = Uint8List(size);
    // ISO BMFF ftyp header: size=20, 'ftyp', 'qt  '
    out[3] = 20;
    out.setRange(4, 12, [0x66, 0x74, 0x79, 0x70, 0x71, 0x74, 0x20, 0x20]);
    var state = (seed * 0x85EBCA6B) & 0xFFFFFFFF;
    for (var i = 20; i < size; i++) {
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      out[i] = (state >> 24) & 0xFF;
    }
    return out;
  }

  static List<int> _sampleScene(
    _ScenePalette p,
    double nx,
    double ny,
    int seed,
  ) {
    // Horizon curve + glowing sun/highlight + foreground silhouette/water reflection
    final horizon = 0.56 + 0.05 * math.sin(nx * math.pi * 2 + seed);
    double r;
    double g;
    double b;

    if (ny < horizon) {
      final t = (ny / horizon).clamp(0.0, 1.0);
      r = _lerp(p.skyTop[0], p.skyBottom[0], t);
      g = _lerp(p.skyTop[1], p.skyBottom[1], t);
      b = _lerp(p.skyTop[2], p.skyBottom[2], t);

      final sunX = 0.28 + ((seed % 5) * 0.11);
      final sunY = 0.24 + ((seed % 3) * 0.06);
      final dist = math.sqrt(
        math.pow(nx - sunX, 2) + math.pow((ny - sunY) * 0.75, 2),
      );
      if (dist < 0.22) {
        final glow = math.pow(1.0 - dist / 0.22, 2).toDouble();
        r = _lerp(r, p.accent[0].toDouble(), glow);
        g = _lerp(g, p.accent[1].toDouble(), glow);
        b = _lerp(b, p.accent[2].toDouble(), glow);
      }
    } else {
      final t = ((ny - horizon) / (1.0 - horizon)).clamp(0.0, 1.0);
      r = _lerp(p.groundTop[0], p.groundBottom[0], t);
      g = _lerp(p.groundTop[1], p.groundBottom[1], t);
      b = _lerp(p.groundTop[2], p.groundBottom[2], t);

      // Subtle ridge / water ripple texture
      final ridge = 0.5 + 0.5 * math.sin(nx * 14 + ny * 9 + seed);
      r = (r * (0.88 + 0.12 * ridge)).clamp(0, 255);
      g = (g * (0.88 + 0.12 * ridge)).clamp(0, 255);
      b = (b * (0.88 + 0.12 * ridge)).clamp(0, 255);
    }

    return [r.round().clamp(0, 255), g.round().clamp(0, 255), b.round().clamp(0, 255)];
  }

  static double _lerp(num a, num b, double t) => a + (b - a) * t;

  static _ScenePalette _scenePalette(int seed) {
    const palettes = [
      // 0: Golden Sunset Lake
      _ScenePalette(
        skyTop: [24, 38, 86],
        skyBottom: [242, 132, 68],
        accent: [255, 232, 150],
        groundTop: [54, 48, 72],
        groundBottom: [18, 24, 42],
      ),
      // 1: Alpine Dawn
      _ScenePalette(
        skyTop: [19, 54, 96],
        skyBottom: [148, 198, 232],
        accent: [255, 246, 214],
        groundTop: [82, 102, 122],
        groundBottom: [28, 36, 48],
      ),
      // 2: Cyberpunk Neon Street
      _ScenePalette(
        skyTop: [14, 16, 40],
        skyBottom: [110, 32, 118],
        accent: [52, 232, 235],
        groundTop: [36, 24, 58],
        groundBottom: [12, 12, 20],
      ),
      // 3: Autumn Forest Amber
      _ScenePalette(
        skyTop: [56, 92, 126],
        skyBottom: [224, 184, 124],
        accent: [255, 224, 130],
        groundTop: [176, 86, 36],
        groundBottom: [58, 28, 18],
      ),
      // 4: Emerald Coast
      _ScenePalette(
        skyTop: [22, 82, 128],
        skyBottom: [168, 224, 236],
        accent: [255, 250, 220],
        groundTop: [24, 128, 126],
        groundBottom: [12, 48, 64],
      ),
      // 5: Studio Copper Portrait Backdrop
      _ScenePalette(
        skyTop: [34, 28, 30],
        skyBottom: [132, 84, 52],
        accent: [245, 183, 49],
        groundTop: [72, 48, 38],
        groundBottom: [22, 18, 20],
      ),
    ];
    return palettes[seed.abs() % palettes.length];
  }

  static void _writeDht(
    BytesBuilder out,
    int tableInfo,
    List<int> bits,
    List<int> vals,
  ) {
    final len = 2 + 1 + 16 + vals.length;
    out.add([0xFF, 0xC4, (len >> 8) & 0xFF, len & 0xFF, tableInfo]);
    out.add(bits);
    out.add(vals);
  }

  static void _encodeDc(_JpegBitWriter bw, int diff, {required bool isLum}) {
    final absVal = diff.abs();
    var category = 0;
    var tmp = absVal;
    while (tmp > 0) {
      category++;
      tmp >>= 1;
    }

    if (isLum) {
      bw.writeBits(_lumDcCodes[category], _lumDcCodeLens[category]);
    } else {
      bw.writeBits(_chromDcCodes[category], _chromDcCodeLens[category]);
    }

    if (category > 0) {
      final bits = diff >= 0 ? diff : ((1 << category) - 1 + diff);
      bw.writeBits(bits, category);
    }
  }

  // Standard ITU-T T.81 Annex K.3 Luminance DC
  static const List<int> _lumDcBits = [
    0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0,
  ];
  static const List<int> _lumDcVals = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
  static const List<int> _lumDcCodes = [
    0x00, 0x02, 0x03, 0x04, 0x05, 0x06, 0x0E, 0x1E, 0x3E, 0x7E, 0xFE, 0x1FE,
  ];
  static const List<int> _lumDcCodeLens = [2, 3, 3, 3, 3, 3, 4, 5, 6, 7, 8, 9];

  // Standard ITU-T T.81 Annex K.4 Chrominance DC
  static const List<int> _chromDcBits = [
    0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0,
  ];
  static const List<int> _chromDcVals = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
  static const List<int> _chromDcCodes = [
    0x00, 0x01, 0x02, 0x06, 0x0E, 0x1E, 0x3E, 0x7E, 0xFE, 0x1FE, 0x3FE, 0x7FE,
  ];
  static const List<int> _chromDcCodeLens = [
    2, 2, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11,
  ];

  // Minimal valid AC tables containing EOB (0x00) at canonical code positions
  static const List<int> _lumAcBits = [
    0, 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ];
  // Codes: len2 -> 0x01(00), 0x02(01); len3 -> 0x03(100); len4 -> 0x00(1010)
  static const List<int> _lumAcVals = [0x01, 0x02, 0x03, 0x00];

  static const List<int> _chromAcBits = [
    0, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ];
  // Codes: len2 -> 0x00(00), 0x01(01); len3 -> 0x02(100)
  static const List<int> _chromAcVals = [0x00, 0x01, 0x02];
}

class _ScenePalette {
  const _ScenePalette({
    required this.skyTop,
    required this.skyBottom,
    required this.accent,
    required this.groundTop,
    required this.groundBottom,
  });

  final List<int> skyTop;
  final List<int> skyBottom;
  final List<int> accent;
  final List<int> groundTop;
  final List<int> groundBottom;
}

class _JpegBitWriter {
  _JpegBitWriter(this.out);
  final BytesBuilder out;
  int _bitBuffer = 0;
  int _bitCount = 0;

  void writeBits(int value, int length) {
    for (var i = length - 1; i >= 0; i--) {
      _bitBuffer = (_bitBuffer << 1) | ((value >> i) & 1);
      _bitCount++;
      if (_bitCount == 8) {
        _emitByte(_bitBuffer);
        _bitBuffer = 0;
        _bitCount = 0;
      }
    }
  }

  void _emitByte(int b) {
    out.addByte(b & 0xFF);
    if ((b & 0xFF) == 0xFF) {
      out.addByte(0x00); // JPEG byte-stuffing
    }
  }

  void flush() {
    if (_bitCount > 0) {
      _bitBuffer = (_bitBuffer << (8 - _bitCount)) | ((1 << (8 - _bitCount)) - 1);
      _emitByte(_bitBuffer);
      _bitBuffer = 0;
      _bitCount = 0;
    }
  }
}
