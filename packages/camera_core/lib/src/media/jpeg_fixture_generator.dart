import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../camera_contract.dart';

/// Pure-Dart baseline JPEG (ITU-T T.81) + APP1 EXIF + multi-brand RAW/Video fixture generator.
abstract final class JpegFixtureGenerator {
  static Uint8List generateSceneJpeg({
    required int seed,
    int width = 160,
    int height = 120,
    int targetMinBytes = 0,
    CameraExifInfo? exif,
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
      0x4A, 0x46, 0x49, 0x46, 0x00,
      0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
    ]);

    // Optional real APP1 EXIF segment
    if (exif != null) {
      final tiff = buildTiffExifBlock(exif);
      final segLen = 2 + 6 + tiff.length;
      out.add([
        0xFF,
        0xE1,
        (segLen >> 8) & 0xFF,
        segLen & 0xFF,
        0x45,
        0x78,
        0x69,
        0x66,
        0x00,
        0x00,
      ]);
      out.add(tiff);
    }

    // DQT
    const quantStep = 4;
    for (var id = 0; id < 2; id++) {
      out.add([0xFF, 0xDB, 0x00, 0x43, id]);
      for (var i = 0; i < 64; i++) {
        out.addByte(quantStep);
      }
    }

    // SOF0
    out.add([
      0xFF, 0xC0, 0x00, 0x11,
      0x08,
      (h >> 8) & 0xFF, h & 0xFF,
      (w >> 8) & 0xFF, w & 0xFF,
      0x03,
      0x01, 0x11, 0x00,
      0x02, 0x11, 0x01,
      0x03, 0x11, 0x01,
    ]);

    // DHT
    _writeDht(out, 0x00, _lumDcBits, _lumDcVals);
    _writeDht(out, 0x01, _chromDcBits, _chromDcVals);
    _writeDht(out, 0x10, _lumAcBits, _lumAcVals);
    _writeDht(out, 0x11, _chromAcBits, _chromAcVals);

    // SOS
    out.add([
      0xFF, 0xDA, 0x00, 0x0C,
      0x03,
      0x01, 0x00,
      0x02, 0x11,
      0x03, 0x11,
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

        final yLevel =
            (0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2]) - 128.0;
        final cbLevel =
            (-0.168736 * rgb[0] - 0.331264 * rgb[1] + 0.5 * rgb[2]);
        final crLevel =
            (0.5 * rgb[0] - 0.418688 * rgb[1] - 0.081312 * rgb[2]);

        final qY = ((yLevel * 8.0) / quantStep).round().clamp(-1023, 1023);
        final qCb = ((cbLevel * 8.0) / quantStep).round().clamp(-1023, 1023);
        final qCr = ((crLevel * 8.0) / quantStep).round().clamp(-1023, 1023);

        _encodeDc(bw, qY - prevY, isLum: true);
        prevY = qY;
        bw.writeBits(0x0A, 4);

        _encodeDc(bw, qCb - prevCb, isLum: false);
        prevCb = qCb;
        bw.writeBits(0x00, 2);

        _encodeDc(bw, qCr - prevCr, isLum: false);
        prevCr = qCr;
        bw.writeBits(0x00, 2);
      }
    }

    bw.flush();

    if (targetMinBytes > out.length + 2) {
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

  /// Generates a TIFF-LE EXIF block compatible with JPEG APP1 and TIFF-EP RAWs.
  static Uint8List buildTiffExifBlock(
    CameraExifInfo exif, {
    int? previewOffset,
    int? previewLength,
  }) {
    final make = exif.make ?? 'ShutterDrop';
    final model = exif.model ?? 'Camera';
    final lens = exif.lensModel ?? '50mm f/1.4';
    final dt = exif.dateTaken ?? DateTime(2026, 11, 30, 14, 30, 0);
    String two(int n) => n.toString().padLeft(2, '0');
    final dtStr =
        '${dt.year.toString().padLeft(4, '0')}:${two(dt.month)}:${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';

    final focalMm = _parseNumber(exif.focalLength, fallback: 50.0);
    final fNum = _parseNumber(exif.aperture?.replaceFirst('f/', ''), fallback: 2.0);
    final shutterFrac = _parseShutter(exif.shutterSpeed);
    final isoVal = exif.iso ?? 100;

    // Layout:
    // 0..7   TIFF Header (II 42, ifd0=8)
    // IFD0 entries + next(4) + ExifIFD entries + next(4) + data heap
    final ifd0Entries = <_IfdSpec>[
      _IfdSpec.ascii(0x010F, make),
      _IfdSpec.ascii(0x0110, model),
      _IfdSpec.ascii(0x0132, dtStr),
      if (previewOffset != null) _IfdSpec.long(0x0201, previewOffset),
      if (previewLength != null) _IfdSpec.long(0x0202, previewLength),
      _IfdSpec.long(0x8769, 0), // patched with ExifIFD offset
    ];

    final exifEntries = <_IfdSpec>[
      _IfdSpec.rational(0x829A, shutterFrac.$1, shutterFrac.$2),
      _IfdSpec.rational(0x829D, (fNum * 10).round(), 10),
      _IfdSpec.short(0x8827, isoVal),
      _IfdSpec.ascii(0x9003, dtStr),
      _IfdSpec.rational(0x920A, (focalMm * 10).round(), 10),
      _IfdSpec.ascii(0xA434, lens),
    ];

    final ifd0Size = 2 + ifd0Entries.length * 12 + 4;
    final exifIfdOffset = 8 + ifd0Size;
    final exifIfdSize = 2 + exifEntries.length * 12 + 4;
    var heapCursor = exifIfdOffset + exifIfdSize;

    // Patch ExifIFD pointer
    ifd0Entries.last = _IfdSpec.long(0x8769, exifIfdOffset);

    // Precompute heap size
    final heap = BytesBuilder(copy: false);
    for (final spec in [...ifd0Entries, ...exifEntries]) {
      if (spec.extraBytes != null) {
        spec.resolvedOffset = heapCursor;
        heap.add(spec.extraBytes!);
        heapCursor += spec.extraBytes!.length;
      }
    }

    final total = Uint8List(heapCursor);
    final view = ByteData.sublistView(total);
    // TIFF LE header
    total[0] = 0x49;
    total[1] = 0x49;
    view.setUint16(2, 42, Endian.little);
    view.setUint32(4, 8, Endian.little);

    void writeIfd(int offset, List<_IfdSpec> specs) {
      view.setUint16(offset, specs.length, Endian.little);
      var p = offset + 2;
      for (final s in specs) {
        view.setUint16(p, s.tag, Endian.little);
        view.setUint16(p + 2, s.type, Endian.little);
        view.setUint32(p + 4, s.count, Endian.little);
        if (s.extraBytes != null) {
          view.setUint32(p + 8, s.resolvedOffset, Endian.little);
        } else if (s.inlineBytes != null) {
          for (var i = 0; i < 4; i++) {
            total[p + 8 + i] = i < s.inlineBytes!.length ? s.inlineBytes![i] : 0;
          }
        } else if (s.type == 3) {
          view.setUint16(p + 8, s.scalar, Endian.little);
        } else {
          view.setUint32(p + 8, s.scalar, Endian.little);
        }
        p += 12;
      }
      view.setUint32(p, 0, Endian.little);
    }

    writeIfd(8, ifd0Entries);
    writeIfd(exifIfdOffset, exifEntries);
    final heapBytes = heap.takeBytes();
    total.setRange(exifIfdOffset + exifIfdSize, total.length, heapBytes);
    return total;
  }

  /// Generates TIFF-LE RAW container (`.3FR`, `.FFF`, `.ARW`, `.NEF`, `.CR2`) with
  /// real EXIF IFD + embedded baseline JPEG preview.
  static Uint8List generateTiffRawFixture({
    required int seed,
    required int totalBytes,
    CameraExifInfo? exif,
  }) {
    final preview = generateSceneJpeg(
      seed: seed,
      width: 320,
      height: 240,
      exif: exif,
    );
    final meta = exif ?? const CameraExifInfo(make: 'Camera', model: 'RAW');
    // First pass to know header length
    final probeHeader = buildTiffExifBlock(
      meta,
      previewOffset: 512,
      previewLength: preview.length,
    );
    final previewStart = math.max(512, probeHeader.length + 16);
    final header = buildTiffExifBlock(
      meta,
      previewOffset: previewStart,
      previewLength: preview.length,
    );
    final size = math.max(totalBytes, previewStart + preview.length + 64);
    final out = Uint8List(size);
    out.setRange(0, header.length, header);
    out.setRange(previewStart, previewStart + preview.length, preview);

    var state = (seed * 0x9E3779B1) & 0xFFFFFFFF;
    for (var i = previewStart + preview.length; i < size; i++) {
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      out[i] = (state >> 16) & 0xFF;
    }
    return out;
  }

  /// Generates Canon `.CR3` ISO BMFF fixture with `ftyp crx ` + `PRVW` preview box.
  static Uint8List generateCr3Fixture({
    required int seed,
    required int totalBytes,
    CameraExifInfo? exif,
  }) {
    final preview = generateSceneJpeg(
      seed: seed,
      width: 320,
      height: 240,
      exif: exif,
    );
    const ftypLen = 24;
    final prvwBoxLen = 8 + 8 + preview.length;
    final minSize = ftypLen + prvwBoxLen + 32;
    final size = math.max(totalBytes, minSize);
    final out = Uint8List(size);
    final view = ByteData.sublistView(out);

    // ftyp box: size=24, 'ftyp', 'crx '
    view.setUint32(0, ftypLen, Endian.big);
    out.setRange(4, 12, ascii('ftypcrx '));
    view.setUint32(12, 0, Endian.big);
    out.setRange(16, 24, ascii('crx isom'));

    // PRVW box starting at 24
    view.setUint32(ftypLen, prvwBoxLen, Endian.big);
    out.setRange(ftypLen + 4, ftypLen + 8, ascii('PRVW'));
    view.setUint32(ftypLen + 12, preview.length, Endian.big);
    out.setRange(ftypLen + 16, ftypLen + 16 + preview.length, preview);

    var state = (seed * 0x9E3779B1) & 0xFFFFFFFF;
    for (var i = ftypLen + prvwBoxLen; i < size; i++) {
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      out[i] = (state >> 16) & 0xFF;
    }
    return out;
  }

  /// Generates Fujifilm `.RAF` fixture with `FUJIFILMCCD-RAW ` header & JPEG offset/len.
  static Uint8List generateRafFixture({
    required int seed,
    required int totalBytes,
    CameraExifInfo? exif,
  }) {
    final preview = generateSceneJpeg(
      seed: seed,
      width: 320,
      height: 240,
      exif: exif,
    );
    const previewStart = 160;
    final size = math.max(totalBytes, previewStart + preview.length + 64);
    final out = Uint8List(size);
    final view = ByteData.sublistView(out);

    out.setRange(0, 16, ascii('FUJIFILMCCD-RAW '));
    out.setRange(16, 20, ascii('0201'));
    out.setRange(28, 36, ascii('X-T5    '));
    view.setUint32(0x54, previewStart, Endian.big);
    view.setUint32(0x58, preview.length, Endian.big);
    out.setRange(previewStart, previewStart + preview.length, preview);

    var state = (seed * 0x9E3779B1) & 0xFFFFFFFF;
    for (var i = previewStart + preview.length; i < size; i++) {
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      out[i] = (state >> 16) & 0xFF;
    }
    return out;
  }

  static Uint8List generateNefFixture({
    required int seed,
    required int totalBytes,
    CameraExifInfo? exif,
  }) =>
      generateTiffRawFixture(seed: seed, totalBytes: totalBytes, exif: exif);

  static Uint8List generateVideoFixture({
    required int seed,
    required int totalBytes,
  }) {
    final size = math.max(totalBytes, 64);
    final out = Uint8List(size);
    out[3] = 20;
    out.setRange(4, 12, [0x66, 0x74, 0x79, 0x70, 0x71, 0x74, 0x20, 0x20]);
    var state = (seed * 0x85EBCA6B) & 0xFFFFFFFF;
    for (var i = 20; i < size; i++) {
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      out[i] = (state >> 24) & 0xFF;
    }
    return out;
  }

  static List<int> ascii(String s) => utf8.encode(s);

  static double _parseNumber(String? text, {required double fallback}) {
    if (text == null || text.isEmpty) return fallback;
    final m = RegExp(r'([0-9]+(?:\.[0-9]+)?)').firstMatch(text);
    if (m == null) return fallback;
    return double.tryParse(m.group(1)!) ?? fallback;
  }

  static (int, int) _parseShutter(String? text) {
    if (text == null || text.isEmpty) return (1, 500);
    final cleaned = text.trim().toLowerCase().replaceAll('s', '');
    if (cleaned.contains('/')) {
      final parts = cleaned.split('/');
      final num = int.tryParse(parts[0].trim()) ?? 1;
      final den = int.tryParse(parts[1].trim()) ?? 500;
      return (num, math.max(1, den));
    }
    final sec = double.tryParse(cleaned);
    if (sec != null && sec > 0) {
      return ((sec * 10).round(), 10);
    }
    return (1, 500);
  }

  static List<int> _sampleScene(
    _ScenePalette p,
    double nx,
    double ny,
    int seed,
  ) {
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

      final ridge = 0.5 + 0.5 * math.sin(nx * 14 + ny * 9 + seed);
      r = (r * (0.88 + 0.12 * ridge)).clamp(0, 255);
      g = (g * (0.88 + 0.12 * ridge)).clamp(0, 255);
      b = (b * (0.88 + 0.12 * ridge)).clamp(0, 255);
    }

    return [
      r.round().clamp(0, 255),
      g.round().clamp(0, 255),
      b.round().clamp(0, 255),
    ];
  }

  static double _lerp(num a, num b, double t) => a + (b - a) * t;

  static _ScenePalette _scenePalette(int seed) {
    const palettes = [
      _ScenePalette(
        skyTop: [24, 38, 86],
        skyBottom: [242, 132, 68],
        accent: [255, 232, 150],
        groundTop: [54, 48, 72],
        groundBottom: [18, 24, 42],
      ),
      _ScenePalette(
        skyTop: [19, 54, 96],
        skyBottom: [148, 198, 232],
        accent: [255, 246, 214],
        groundTop: [82, 102, 122],
        groundBottom: [28, 36, 48],
      ),
      _ScenePalette(
        skyTop: [14, 16, 40],
        skyBottom: [110, 32, 118],
        accent: [52, 232, 235],
        groundTop: [36, 24, 58],
        groundBottom: [12, 12, 20],
      ),
      _ScenePalette(
        skyTop: [56, 92, 126],
        skyBottom: [224, 184, 124],
        accent: [255, 224, 130],
        groundTop: [176, 86, 36],
        groundBottom: [58, 28, 18],
      ),
      _ScenePalette(
        skyTop: [22, 82, 128],
        skyBottom: [168, 224, 236],
        accent: [255, 250, 220],
        groundTop: [24, 128, 126],
        groundBottom: [12, 48, 64],
      ),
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

  static const List<int> _lumDcBits = [
    0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0,
  ];
  static const List<int> _lumDcVals = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
  static const List<int> _lumDcCodes = [
    0x00, 0x02, 0x03, 0x04, 0x05, 0x06, 0x0E, 0x1E, 0x3E, 0x7E, 0xFE, 0x1FE,
  ];
  static const List<int> _lumDcCodeLens = [2, 3, 3, 3, 3, 3, 4, 5, 6, 7, 8, 9];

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

  static const List<int> _lumAcBits = [
    0, 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ];
  static const List<int> _lumAcVals = [0x01, 0x02, 0x03, 0x00];

  static const List<int> _chromAcBits = [
    0, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ];
  static const List<int> _chromAcVals = [0x00, 0x01, 0x02];
}

class _IfdSpec {
  _IfdSpec._({
    required this.tag,
    required this.type,
    required this.count,
    this.scalar = 0,
    this.inlineBytes,
    this.extraBytes,
  });

  final int tag;
  final int type;
  final int count;
  final int scalar;
  final Uint8List? inlineBytes;
  final Uint8List? extraBytes;
  int resolvedOffset = 0;

  factory _IfdSpec.short(int tag, int val) =>
      _IfdSpec._(tag: tag, type: 3, count: 1, scalar: val & 0xFFFF);

  factory _IfdSpec.long(int tag, int val) =>
      _IfdSpec._(tag: tag, type: 4, count: 1, scalar: val);

  factory _IfdSpec.ascii(int tag, String text) {
    final encoded = Uint8List.fromList([...utf8.encode(text), 0]);
    if (encoded.length <= 4) {
      return _IfdSpec._(
        tag: tag,
        type: 2,
        count: encoded.length,
        inlineBytes: encoded,
      );
    }
    return _IfdSpec._(
      tag: tag,
      type: 2,
      count: encoded.length,
      extraBytes: encoded,
    );
  }

  factory _IfdSpec.rational(int tag, int num, int den) {
    final buf = Uint8List(8);
    final v = ByteData.sublistView(buf);
    v.setUint32(0, num, Endian.little);
    v.setUint32(4, den == 0 ? 1 : den, Endian.little);
    return _IfdSpec._(tag: tag, type: 5, count: 1, extraBytes: buf);
  }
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
      out.addByte(0x00);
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
