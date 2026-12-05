import 'dart:convert';
import 'dart:typed_data';

import '../camera_contract.dart';

/// Pure-Dart binary EXIF parser for JPEG APP1 segments, TIFF-based RAWs
/// (NEF/NRW/ARW/SR2/CR2/3FR/FFF/DNG/RWL/PEF/IIQ/RW2/ORF), Canon CR3, and
/// Fujifilm RAF.
abstract final class ExifParser {
  static CameraExifInfo? parse(Uint8List bytes) {
    if (bytes.length < 12) return null;

    // 1. JPEG: locate APP1 (0xFFE1) starting with "Exif\0\0"
    if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
      var offset = 2;
      while (offset + 4 <= bytes.length) {
        if (bytes[offset] != 0xFF) break;
        while (offset + 1 < bytes.length && bytes[offset + 1] == 0xFF) {
          offset++;
        }
        if (offset + 2 > bytes.length) break;
        final marker = bytes[offset + 1];
        if (marker == 0xDA || marker == 0xD9) break; // SOS / EOI
        if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
          offset += 2;
          continue;
        }
        if (offset + 4 > bytes.length) break;
        final segLen = (bytes[offset + 2] << 8) | bytes[offset + 3];
        if (segLen < 2 || offset + 2 + segLen > bytes.length) break;
        if (marker == 0xE1 && segLen >= 16) {
          final headerStart = offset + 4;
          if (bytes[headerStart] == 0x45 && // E
              bytes[headerStart + 1] == 0x78 && // x
              bytes[headerStart + 2] == 0x69 && // i
              bytes[headerStart + 3] == 0x66 && // f
              bytes[headerStart + 4] == 0x00 &&
              bytes[headerStart + 5] == 0x00) {
            final tiffSlice = Uint8List.sublistView(
              bytes,
              headerStart + 6,
              offset + 2 + segLen,
            );
            final parsed = _parseTiff(tiffSlice, followEmbeddedJpeg: false);
            if (parsed != null) return parsed;
          }
        }
        offset += 2 + segLen;
      }
      return null;
    }

    // 2. Fujifilm .RAF ("FUJIFILMCCD-RAW "): parse EXIF from embedded JPEG
    if (_matchesAsciiAt(bytes, 0, 'FUJIFILMCCD-RAW ') && bytes.length >= 0x5C) {
      final view = ByteData.sublistView(bytes);
      final jpegOffset = view.getUint32(0x54, Endian.big);
      final jpegLength = view.getUint32(0x58, Endian.big);
      if (jpegLength > 16 &&
          jpegOffset >= 0x5C &&
          jpegOffset + jpegLength <= bytes.length &&
          bytes[jpegOffset] == 0xFF &&
          bytes[jpegOffset + 1] == 0xD8) {
        final slice = Uint8List.sublistView(
          bytes,
          jpegOffset,
          jpegOffset + jpegLength,
        );
        return parse(slice);
      }
      return null;
    }

    // 3. Canon .CR3 (ISO BMFF "ftyp"): recursively merge CMT1 + CMT2 TIFF blocks
    if (bytes.length >= 24 && _matchesAsciiAt(bytes, 4, 'ftyp')) {
      return parseCr3(bytes);
    }

    // 4. TIFF / TIFF-EP / NEF / NRW / ARW / CR2 / 3FR / FFF / DNG / RW2 / ORF / PEF / RWL / IIQ
    if (_isTiffHeader(bytes, 0)) {
      return parseTiff(bytes);
    }

    return null;
  }

  /// Merges two [CameraExifInfo] objects, preferring non-null fields from
  /// [primary] and falling back to [secondary] for missing fields.
  static CameraExifInfo? merge(
    CameraExifInfo? primary,
    CameraExifInfo? secondary,
  ) {
    if (primary == null) return secondary;
    if (secondary == null) return primary;
    return CameraExifInfo(
      make: primary.make ?? secondary.make,
      model: primary.model ?? secondary.model,
      lensModel: primary.lensModel ?? secondary.lensModel,
      focalLength: primary.focalLength ?? secondary.focalLength,
      aperture: primary.aperture ?? secondary.aperture,
      shutterSpeed: primary.shutterSpeed ?? secondary.shutterSpeed,
      iso: primary.iso ?? secondary.iso,
      dateTaken: primary.dateTaken ?? secondary.dateTaken,
    );
  }

  /// Extracts and merges EXIF metadata from Canon `.CR3` `CMT1` (IFD0) and
  /// `CMT2` (ExifIFD) TIFF blocks inside ISO BMFF container boxes.
  static CameraExifInfo? parseCr3(Uint8List bytes) {
    if (bytes.length < 24 || !_matchesAsciiAt(bytes, 4, 'ftyp')) return null;
    final view = ByteData.sublistView(bytes);
    CameraExifInfo? cmt1;
    CameraExifInfo? cmt2;

    void walkBoxes(int start, int end, int depth) {
      if (depth > 10 || start >= end) return;
      var pos = start;
      while (pos + 8 <= end) {
        final rawSize = view.getUint32(pos, Endian.big);
        final typeOffset = pos + 4;
        var headerLen = 8;
        int boxEnd;
        if (rawSize == 0) {
          boxEnd = end;
        } else if (rawSize == 1) {
          if (pos + 16 > end) break;
          final high = view.getUint32(pos + 8, Endian.big);
          final low = view.getUint32(pos + 12, Endian.big);
          if (high > 0x1FFFFF) break;
          final extSize = high * 0x100000000 + low;
          if (extSize < 16 || pos + extSize > end) break;
          headerLen = 16;
          boxEnd = pos + extSize;
        } else {
          if (rawSize < 8 || pos + rawSize > end) break;
          boxEnd = pos + rawSize;
        }

        final payloadStart = pos + headerLen;
        if (_matchesAsciiAt(bytes, typeOffset, 'CMT1')) {
          if (payloadStart < boxEnd) {
            cmt1 ??= parseTiff(Uint8List.sublistView(bytes, payloadStart, boxEnd));
          }
        } else if (_matchesAsciiAt(bytes, typeOffset, 'CMT2')) {
          if (payloadStart < boxEnd) {
            cmt2 ??= parseTiff(Uint8List.sublistView(bytes, payloadStart, boxEnd));
          }
        } else if (_matchesAsciiAt(bytes, typeOffset, 'uuid')) {
          final innerStart = payloadStart + 16;
          if (innerStart + 8 <= boxEnd) {
            if (_looksLikeIsoBox(bytes, view, innerStart, boxEnd)) {
              walkBoxes(innerStart, boxEnd, depth + 1);
            } else if (innerStart + 16 <= boxEnd &&
                _looksLikeIsoBox(bytes, view, innerStart + 8, boxEnd)) {
              walkBoxes(innerStart + 8, boxEnd, depth + 1);
            }
          }
        } else if (_isContainerBox(bytes, typeOffset)) {
          walkBoxes(payloadStart, boxEnd, depth + 1);
        }

        if (boxEnd <= pos) break;
        pos = boxEnd;
      }
    }

    walkBoxes(0, bytes.length, 0);
    if (cmt1 == null && cmt2 == null) return null;
    // Prefer CMT2 for DateTimeOriginal & exposure fields, CMT1 for Make/Model.
    return CameraExifInfo(
      make: cmt1?.make ?? cmt2?.make,
      model: cmt1?.model ?? cmt2?.model,
      lensModel: cmt2?.lensModel ?? cmt1?.lensModel,
      focalLength: cmt2?.focalLength ?? cmt1?.focalLength,
      aperture: cmt2?.aperture ?? cmt1?.aperture,
      shutterSpeed: cmt2?.shutterSpeed ?? cmt1?.shutterSpeed,
      iso: cmt2?.iso ?? cmt1?.iso,
      dateTaken: cmt2?.dateTaken ?? cmt1?.dateTaken,
    );
  }

  static bool _isContainerBox(Uint8List bytes, int typeOffset) {
    return _matchesAsciiAt(bytes, typeOffset, 'moov') ||
        _matchesAsciiAt(bytes, typeOffset, 'trak') ||
        _matchesAsciiAt(bytes, typeOffset, 'mdia') ||
        _matchesAsciiAt(bytes, typeOffset, 'minf') ||
        _matchesAsciiAt(bytes, typeOffset, 'stbl');
  }

  static bool _looksLikeIsoBox(
    Uint8List bytes,
    ByteData view,
    int offset,
    int end,
  ) {
    if (offset + 8 > end) return false;
    final rawSize = view.getUint32(offset, Endian.big);
    if (rawSize == 1) {
      if (offset + 16 > end) return false;
      final high = view.getUint32(offset + 8, Endian.big);
      final low = view.getUint32(offset + 12, Endian.big);
      if (high > 0x1FFFFF) return false;
      final extSize = high * 0x100000000 + low;
      if (extSize < 16 || offset + extSize > end) return false;
    } else if (rawSize < 8 || offset + rawSize > end) {
      return false;
    }
    for (var i = 4; i < 8; i++) {
      final b = bytes[offset + i];
      if (b < 0x20 || b > 0x7E) return false;
    }
    return true;
  }

  static bool _matchesAsciiAt(Uint8List bytes, int offset, String target) {
    if (offset < 0 || offset + target.length > bytes.length) return false;
    for (var i = 0; i < target.length; i++) {
      if (bytes[offset + i] != target.codeUnitAt(i)) return false;
    }
    return true;
  }

  static bool _isTiffHeader(Uint8List bytes, int offset) {
    if (offset + 8 > bytes.length) return false;
    final b0 = bytes[offset];
    final b1 = bytes[offset + 1];
    final b2 = bytes[offset + 2];
    final b3 = bytes[offset + 3];
    if (b0 == 0x49 && b1 == 0x49) {
      // Standard TIFF-LE (II 2A 00), Panasonic RW2 (II 55 00),
      // Olympus ORF (II RO = 49 49 52 4F, II RS = 49 49 53 52 / 49 49 52 53)
      return (b2 == 0x2A && b3 == 0x00) ||
          (b2 == 0x55 && b3 == 0x00) ||
          (b2 == 0x52 && b3 == 0x4F) ||
          (b2 == 0x53 && b3 == 0x52) ||
          (b2 == 0x52 && b3 == 0x53);
    }
    if (b0 == 0x4D && b1 == 0x4D) {
      return b2 == 0x00 && b3 == 0x2A;
    }
    return false;
  }

  static CameraExifInfo? parseTiff(Uint8List tiff) =>
      _parseTiff(tiff, followEmbeddedJpeg: true);

  static CameraExifInfo? _parseTiff(
    Uint8List tiff, {
    required bool followEmbeddedJpeg,
  }) {
    if (!_isTiffHeader(tiff, 0)) return null;
    final endian = tiff[0] == 0x49 ? Endian.little : Endian.big;
    final view = ByteData.sublistView(tiff);
    final ifd0Offset = view.getUint32(4, endian);
    if (ifd0Offset < 8 || ifd0Offset + 2 > tiff.length) return null;

    String? make;
    String? model;
    String? lensModel;
    String? focalLength;
    String? aperture;
    String? shutterSpeed;
    int? iso;
    DateTime? dateTaken;
    int? exifIfdOffset;
    int? jpgFromRawOffset;
    int? jpgFromRawLength;
    final visited = <int>{};

    void readIfd(int offset) {
      if (offset < 8 || offset + 2 > tiff.length || !visited.add(offset)) return;
      final count = view.getUint16(offset, endian);
      var pos = offset + 2;
      for (var i = 0; i < count && pos + 12 <= tiff.length; i++, pos += 12) {
        final tag = view.getUint16(pos, endian);
        final type = view.getUint16(pos + 2, endian);
        final valCount = view.getUint32(pos + 4, endian);
        final valueOffsetField = pos + 8;

        switch (tag) {
          case 0x002E: // Panasonic RW2 JpgFromRaw embedded JPEG
            if (valCount > 16) {
              jpgFromRawOffset ??= view.getUint32(valueOffsetField, endian);
              jpgFromRawLength ??= valCount;
            }
          case 0x010F: // Make
            make ??= _readAscii(tiff, view, endian, valCount, valueOffsetField);
          case 0x0110: // Model
            model ??= _readAscii(tiff, view, endian, valCount, valueOffsetField);
          case 0x0132: // DateTime
            final dt = _readAscii(tiff, view, endian, valCount, valueOffsetField);
            dateTaken ??= _parseExifDateTime(dt);
          case 0x8769: // ExifIFD pointer
            if (type == 4 && valCount >= 1) {
              exifIfdOffset = view.getUint32(valueOffsetField, endian);
            }
          case 0x829A: // ExposureTime (RATIONAL)
            final frac = _readRational(tiff, view, endian, type, valueOffsetField);
            if (frac != null && frac.$2 != 0) {
              shutterSpeed ??= _formatShutter(frac.$1, frac.$2);
            }
          case 0x829D: // FNumber (RATIONAL)
            final frac = _readRational(tiff, view, endian, type, valueOffsetField);
            if (frac != null && frac.$2 != 0) {
              final val = frac.$1 / frac.$2;
              aperture ??=
                  val == val.roundToDouble() ? 'f/${val.toInt()}' : 'f/${val.toStringAsFixed(1)}';
            }
          case 0x8827: // ISOSpeedRatings (SHORT/LONG)
            if (type == 3 && valCount >= 1) {
              if (valCount <= 2) {
                iso ??= view.getUint16(valueOffsetField, endian);
              } else {
                final isoOff = view.getUint32(valueOffsetField, endian);
                if (isoOff >= 8 && isoOff + 2 <= tiff.length) {
                  iso ??= view.getUint16(isoOff, endian);
                }
              }
            } else if (type == 4 && valCount == 1) {
              iso ??= view.getUint32(valueOffsetField, endian);
            }
          case 0x9003: // DateTimeOriginal
            final dt = _readAscii(tiff, view, endian, valCount, valueOffsetField);
            dateTaken = _parseExifDateTime(dt) ?? dateTaken;
          case 0x920A: // FocalLength (RATIONAL)
            final frac = _readRational(tiff, view, endian, type, valueOffsetField);
            if (frac != null && frac.$2 != 0) {
              final mm = frac.$1 / frac.$2;
              focalLength ??=
                  mm == mm.roundToDouble() ? '${mm.toInt()}mm' : '${mm.toStringAsFixed(1)}mm';
            }
          case 0xA434: // LensModel
            lensModel ??= _readAscii(tiff, view, endian, valCount, valueOffsetField);
        }
      }
    }

    readIfd(ifd0Offset);
    if (exifIfdOffset != null) {
      readIfd(exifIfdOffset!);
    }

    CameraExifInfo? tiffInfo;
    if (make != null ||
        model != null ||
        lensModel != null ||
        focalLength != null ||
        aperture != null ||
        shutterSpeed != null ||
        iso != null ||
        dateTaken != null) {
      tiffInfo = CameraExifInfo(
        make: make,
        model: model,
        lensModel: lensModel,
        focalLength: focalLength,
        aperture: aperture,
        shutterSpeed: shutterSpeed,
        iso: iso,
        dateTaken: dateTaken,
      );
    }

    // Panasonic RW2: merge EXIF from embedded JpgFromRaw (tag 0x002E) if present.
    if (followEmbeddedJpeg &&
        jpgFromRawOffset != null &&
        jpgFromRawLength != null &&
        jpgFromRawOffset! > 0 &&
        jpgFromRawOffset! + jpgFromRawLength! <= tiff.length &&
        tiff[jpgFromRawOffset!] == 0xFF &&
        tiff[jpgFromRawOffset! + 1] == 0xD8) {
      final embeddedJpeg = Uint8List.sublistView(
        tiff,
        jpgFromRawOffset!,
        jpgFromRawOffset! + jpgFromRawLength!,
      );
      final embeddedExif = parse(embeddedJpeg);
      return merge(tiffInfo, embeddedExif);
    }

    return tiffInfo;
  }

  static String? _readAscii(
    Uint8List tiff,
    ByteData view,
    Endian endian,
    int count,
    int valueOffsetField,
  ) {
    if (count == 0) return null;
    final start = count <= 4 ? valueOffsetField : view.getUint32(valueOffsetField, endian);
    if (start < 0 || start + count > tiff.length) return null;
    final raw = tiff.sublist(start, start + count);
    final nulIdx = raw.indexOf(0);
    final clean = nulIdx >= 0 ? raw.sublist(0, nulIdx) : raw;
    final str = utf8.decode(clean, allowMalformed: true).trim();
    return str.isEmpty ? null : str;
  }

  static (int, int)? _readRational(
    Uint8List tiff,
    ByteData view,
    Endian endian,
    int type,
    int valueOffsetField,
  ) {
    if (type != 5 && type != 10) return null;
    final offset = view.getUint32(valueOffsetField, endian);
    if (offset < 8 || offset + 8 > tiff.length) return null;
    if (type == 5) {
      return (view.getUint32(offset, endian), view.getUint32(offset + 4, endian));
    }
    return (view.getInt32(offset, endian), view.getInt32(offset + 4, endian));
  }

  static String _formatShutter(int num, int den) {
    if (num <= 0 || den <= 0) return '';
    final val = num / den;
    if (val >= 1.0) {
      return val == val.roundToDouble()
          ? '${val.toInt()}s'
          : '${val.toStringAsFixed(1)}s';
    }
    final inv = (den / num).round();
    return '1/${inv}s';
  }

  static DateTime? _parseExifDateTime(String? raw) {
    if (raw == null) return null;
    final match = RegExp(
      r'^(\d{4}):(\d{2}):(\d{2})\s+(\d{2}):(\d{2}):(\d{2})',
    ).firstMatch(raw.trim());
    if (match == null) return null;
    return DateTime(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
    );
  }
}
