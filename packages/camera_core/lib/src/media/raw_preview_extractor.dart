import 'dart:typed_data';

import '../camera_contract.dart';
import 'exif_parser.dart';

class ExtractedPreview {
  const ExtractedPreview({
    required this.jpegBytes,
    required this.sourceLabel,
    this.exif,
  });

  final Uint8List jpegBytes;
  final String sourceLabel;
  final CameraExifInfo? exif;
}

/// Pure-Dart extractor that pulls an embedded JPEG preview + EXIF metadata out
/// of `.3FR`, `.FFF`, `.ARW`, `.NEF`, `.CR3`, `.CR2`, `.RAF`, or plain `.JPG`
/// files without needing libraw or full RAW decoding.
abstract final class RawPreviewExtractor {
  static ExtractedPreview? extract(
    Uint8List bytes, {
    String? filename,
  }) {
    if (bytes.length < 16) return null;

    // 1. Already a JPEG stream (e.g. camera preview endpoint or .JPG file)
    if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
      final exif = ExifParser.parse(bytes);
      return ExtractedPreview(
        jpegBytes: bytes,
        sourceLabel: 'JPEG',
        exif: exif,
      );
    }

    // 2. Fujifilm .RAF ("FUJIFILMCCD-RAW ")
    if (_startsWithAscii(bytes, 'FUJIFILMCCD-RAW ') && bytes.length >= 0x5C) {
      final view = ByteData.sublistView(bytes);
      final jpegOffset = view.getUint32(0x54, Endian.big);
      final jpegLength = view.getUint32(0x58, Endian.big);
      if (jpegLength > 16 &&
          jpegOffset >= 0x5C &&
          jpegOffset + jpegLength <= bytes.length) {
        final slice = Uint8List.sublistView(
          bytes,
          jpegOffset,
          jpegOffset + jpegLength,
        );
        if (slice[0] == 0xFF && slice[1] == 0xD8) {
          return ExtractedPreview(
            jpegBytes: Uint8List.fromList(slice),
            sourceLabel: 'RAF 内嵌 JPEG 预览',
            exif: ExifParser.parse(slice),
          );
        }
      }
    }

    // 3. Canon .CR3 (ISO BMFF "ftyp" + "PRVW" / embedded JPEG)
    if (bytes.length >= 24 && _matchesAsciiAt(bytes, 4, 'ftyp')) {
      final cr3Jpeg = _extractCr3PreviewBox(bytes);
      if (cr3Jpeg != null) {
        return ExtractedPreview(
          jpegBytes: cr3Jpeg,
          sourceLabel: 'CR3 PRVW 内嵌预览',
          exif: ExifParser.parse(cr3Jpeg),
        );
      }
    }

    // 4. TIFF-based RAW (.3FR, .FFF, .ARW, .NEF, .CR2)
    final tiffExif = ExifParser.parseTiff(bytes);
    final tiffSlice = _extractTiffPreview(bytes);
    if (tiffSlice != null) {
      return ExtractedPreview(
        jpegBytes: tiffSlice,
        sourceLabel: '${_formatTag(filename)} 内嵌 JPEG 预览',
        exif: ExifParser.parse(tiffSlice) ?? tiffExif,
      );
    }

    // 5. Fallback scan for the largest valid JPEG SOI..EOI slice
    final scanned = _scanLargestJpeg(bytes);
    if (scanned != null) {
      return ExtractedPreview(
        jpegBytes: scanned,
        sourceLabel: '${_formatTag(filename)} 内嵌预览',
        exif: ExifParser.parse(scanned) ?? tiffExif,
      );
    }

    return null;
  }

  static Uint8List? _extractCr3PreviewBox(Uint8List bytes) {
    final view = ByteData.sublistView(bytes);
    var pos = 0;
    while (pos + 8 <= bytes.length) {
      final boxLen = view.getUint32(pos, Endian.big);
      if (boxLen < 8 || pos + boxLen > bytes.length) break;
      if (_matchesAsciiAt(bytes, pos + 4, 'PRVW')) {
        final inner = Uint8List.sublistView(bytes, pos + 8, pos + boxLen);
        final found = _scanLargestJpeg(inner);
        if (found != null) return found;
      }
      pos += boxLen;
    }
    return _scanLargestJpeg(bytes);
  }

  static Uint8List? _extractTiffPreview(Uint8List bytes) {
    if (bytes.length < 8) return null;
    final isLe = bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A;
    final isBe = bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[3] == 0x2A;
    if (!isLe && !isBe) return null;

    final endian = isLe ? Endian.little : Endian.big;
    final view = ByteData.sublistView(bytes);
    final ifd0Offset = view.getUint32(4, endian);
    if (ifd0Offset < 8 || ifd0Offset + 2 > bytes.length) return null;

    final count = view.getUint16(ifd0Offset, endian);
    var previewOffset = 0;
    var previewLength = 0;
    var pos = ifd0Offset + 2;
    for (var i = 0; i < count && pos + 12 <= bytes.length; i++, pos += 12) {
      final tag = view.getUint16(pos, endian);
      if (tag == 0x0201) {
        previewOffset = view.getUint32(pos + 8, endian);
      } else if (tag == 0x0202) {
        previewLength = view.getUint32(pos + 8, endian);
      }
    }
    if (previewOffset > 0 &&
        previewLength > 16 &&
        previewOffset + previewLength <= bytes.length &&
        bytes[previewOffset] == 0xFF &&
        bytes[previewOffset + 1] == 0xD8) {
      return Uint8List.fromList(
        Uint8List.sublistView(bytes, previewOffset, previewOffset + previewLength),
      );
    }
    return null;
  }

  static Uint8List? _scanLargestJpeg(Uint8List bytes) {
    Uint8List? best;
    for (var i = 0; i < bytes.length - 4; i++) {
      if (bytes[i] == 0xFF &&
          bytes[i + 1] == 0xD8 &&
          bytes[i + 2] == 0xFF &&
          (bytes[i + 3] == 0xE0 ||
              bytes[i + 3] == 0xE1 ||
              bytes[i + 3] == 0xDB)) {
        for (var j = i + 4; j < bytes.length - 1; j++) {
          if (bytes[j] == 0xFF && bytes[j + 1] == 0xD9) {
            final candidate = Uint8List.sublistView(bytes, i, j + 2);
            if (best == null || candidate.length > best.length) {
              best = Uint8List.fromList(candidate);
            }
            i = j + 1;
            break;
          }
        }
      }
    }
    return best;
  }

  static String _formatTag(String? filename) {
    if (filename == null) return 'RAW';
    final dot = filename.lastIndexOf('.');
    if (dot >= 0 && dot < filename.length - 1) {
      return filename.substring(dot + 1).toUpperCase();
    }
    return 'RAW';
  }

  static bool _startsWithAscii(Uint8List bytes, String target) =>
      _matchesAsciiAt(bytes, 0, target);

  static bool _matchesAsciiAt(Uint8List bytes, int offset, String target) {
    if (offset + target.length > bytes.length) return false;
    for (var i = 0; i < target.length; i++) {
      if (bytes[offset + i] != target.codeUnitAt(i)) return false;
    }
    return true;
  }
}
