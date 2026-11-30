import 'dart:convert';
import 'dart:typed_data';

import '../camera_contract.dart';

/// Pure-Dart binary EXIF parser for JPEG APP1 segments and TIFF-based RAWs.
abstract final class ExifParser {
  static CameraExifInfo? parse(Uint8List bytes) {
    if (bytes.length < 12) return null;

    // 1. JPEG: locate APP1 (0xFFE1) starting with "Exif\0\0"
    if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
      var offset = 2;
      while (offset + 4 <= bytes.length) {
        if (bytes[offset] != 0xFF) break;
        final marker = bytes[offset + 1];
        if (marker == 0xDA || marker == 0xD9) break; // SOS / EOI
        if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
          offset += 2;
          continue;
        }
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
            final parsed = parseTiff(tiffSlice);
            if (parsed != null) return parsed;
          }
        }
        offset += 2 + segLen;
      }
      return null;
    }

    // 2. TIFF / TIFF-EP / 3FR / ARW / NEF / CR2
    if (_isTiffHeader(bytes, 0)) {
      return parseTiff(bytes);
    }

    return null;
  }

  static bool _isTiffHeader(Uint8List bytes, int offset) {
    if (offset + 8 > bytes.length) return false;
    final b0 = bytes[offset];
    final b1 = bytes[offset + 1];
    if (b0 == 0x49 && b1 == 0x49) {
      return bytes[offset + 2] == 0x2A && bytes[offset + 3] == 0x00;
    }
    if (b0 == 0x4D && b1 == 0x4D) {
      return bytes[offset + 2] == 0x00 && bytes[offset + 3] == 0x2A;
    }
    return false;
  }

  static CameraExifInfo? parseTiff(Uint8List tiff) {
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

    void readIfd(int offset) {
      if (offset < 8 || offset + 2 > tiff.length) return;
      final count = view.getUint16(offset, endian);
      var pos = offset + 2;
      for (var i = 0; i < count && pos + 12 <= tiff.length; i++, pos += 12) {
        final tag = view.getUint16(pos, endian);
        final type = view.getUint16(pos + 2, endian);
        final valCount = view.getUint32(pos + 4, endian);
        final valueOffsetField = pos + 8;

        switch (tag) {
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
          case 0x8827: // ISOSpeedRatings (SHORT)
            if (type == 3 && valCount >= 1) {
              iso ??= view.getUint16(valueOffsetField, endian);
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

    if (make == null &&
        model == null &&
        lensModel == null &&
        focalLength == null &&
        aperture == null &&
        shutterSpeed == null &&
        iso == null) {
      return null;
    }

    return CameraExifInfo(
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
